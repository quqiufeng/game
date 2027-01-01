-- tools/turn360.lua —— 一张「正面图」→ 360° 转身展示图（gif + mp4）
--
--   角色展示用：给已经生成好的正面立绘/照片，出一条原地转一圈的 360° 视频（design.md §12.15.19）
--
--   luajit tools/turn360.lua <正面图.png|jpg> --name knight [--out out/turn360_knight]
--        [--style cartoon|photo] [--bg gray|auto|dark|green|r,g,b] [--duration 8]
--        [--aspect 1:1] [--gif-width 400] [--fps 12] [--dry]
--        [--from-mp4 <已有 mp4>]   # 跳过 prep/upload/video，只重出 gif（改 gif 参数/复现，不花钱）
--
-- 链路（五步，一条命令）：
--   1 prep    贴到纯色方图（人物居中占 70%；有 alpha 直接用，没有就 rembg 抠；--bg gray 默认，auto=自动挑离角色最远的底色）
--   2 upload  传到 catbox 拿公网 URL（apimart 的 video --image 只认 http/https，base64 会 400）
--   3 video   apimart /videos/generations（seedance-2.0-fast，图生视频：--image 才锁得住形象）
--   4 gif     ffmpeg 抽帧成 gif；再探键色做 chromakey 出**透明底** gif（视频本身没有 alpha）
--   5 打印   一行 JSON：TURN360 {"ok":true,"name":…,"gif":…,"mp4":…,"credits":…}
--
-- 退出码：0 成功 / 1 视频/上传失败 / 2 用法或读不到图。
-- 成本：seedance-2.0-fast 按秒计费（4s=3.424 credits≈¥2.29，8s=6.848≈¥4.57）。

local ROOT = io.popen("pwd"):read("*l")
package.path = ROOT .. "/sim/game/?.lua;" .. ROOT .. "/tools/?.lua;" .. package.path
local json = require("json")

local function fail(step, msg, code)
  print("TURN360 " .. json.encode({ ok = false, step = step, error = tostring(msg) }))
  os.exit(code or 1)
end

local function sh(cmd)
  local p = io.popen(cmd .. " 2>&1")
  local s = p:read("*a") or ""
  p:close()
  return s
end

local function abspath(p)
  if p:sub(1, 1) == "/" then return p end
  return ROOT .. "/" .. p
end

-- ---------- 参数 ----------
local o = { out = nil, name = nil, style = "", bg = "gray", duration = 8, aspect = "1:1",
  gif_width = 400, fps = 12, dry = false, model = "seedance-2.0-fast" }
local argv = { ... }
local i = 1
while i <= #argv do
  local a = argv[i]
  if a == "--help" or a == "-h" then
    local f = io.open(ROOT .. "/tools/turn360.lua", "r")
    for line in f:lines() do
      if line:sub(1, 2) ~= "--" then break end
      print(line:sub(4))
    end
    f:close()
    return
  elseif a == "--name" then o.name = argv[i + 1]; i = i + 2
  elseif a == "--out" then o.out = argv[i + 1]; i = i + 2
  elseif a == "--style" then o.style = argv[i + 1]; i = i + 2
  elseif a == "--bg" then o.bg = argv[i + 1]; i = i + 2
  elseif a == "--duration" then o.duration = tonumber(argv[i + 1]); i = i + 2
  elseif a == "--aspect" then o.aspect = argv[i + 1]; i = i + 2
  elseif a == "--gif-width" then o.gif_width = tonumber(argv[i + 1]); i = i + 2
  elseif a == "--fps" then o.fps = tonumber(argv[i + 1]); i = i + 2
  elseif a == "--model" then o.model = argv[i + 1]; i = i + 2
  elseif a == "--from-mp4" then o.from_mp4 = argv[i + 1]; i = i + 2
  elseif a == "--dry" then o.dry = true; i = i + 1
  elseif a:sub(1, 1) == "-" then fail("usage", "未知参数 " .. a, 2)
  else o.src = a; i = i + 1 end
end
if not o.src then fail("usage", "需要一个正面图路径（luajit tools/turn360.lua <img> --name X）", 2) end
o.src = abspath(o.src)
if not io.open(o.src, "rb") then fail("usage", "读不到图: " .. o.src, 2) end
if not o.name then
  o.name = o.src:match("([^/]+)%.[%w]+$") or "turn"
end
if not o.out then o.out = ROOT .. "/out/turn360_" .. o.name end
o.out = abspath(o.out)
os.execute(string.format("mkdir -p %q", o.out))

local mp4, credits, sq, url, keyhex
local py = "/data/venv/bin/python"   -- 必须在分支外声明：gif 段也要用它（分支内的 local 出了 else 就没了）

-- ---------- 0) --from-mp4：跳过 1~3 步，直接从已有 mp4 出 gif ----------
if o.from_mp4 then
  mp4 = abspath(o.from_mp4)
  if not io.open(mp4, "rb") then fail("usage", "读不到 mp4: " .. mp4, 2) end
  credits = 0
  sq = o.out .. "/sq.png"; url = ""
  print("REUSE " .. mp4)
else
-- ---------- 1) prep：贴到纯色方图 ----------
-- 为什么要做：视频模型吃方形整图；透明 PNG 直接喂会得到一片糊；纯色中性底最稳，且
-- 自动挑「离角色颜色最远」的底色 → 银白骑士不选白底、黑发不选黑底。
local prep_py = [[
import sys, os
from PIL import Image
import numpy as np
src, out, bgopt = sys.argv[1], sys.argv[2], sys.argv[3]
im = Image.open(src).convert("RGBA")
# 没有 alpha（照片/不透明图）→ rembg 抠一次
al = np.asarray(im)[:, :, 3]
if (al < 128).mean() < 0.02:
    from rembg import remove
    im = remove(Image.open(src).convert("RGB"))
    al = np.asarray(im)[:, :, 3]
ys, xs = np.where(al > 128)
if len(xs) == 0:
    print("EMPTY"); sys.exit(3)
im = im.crop((xs.min(), ys.min(), xs.max() + 1, ys.max() + 1))

def pick_bg(im):
    rgb = np.asarray(im.convert("RGB")).astype(int)
    a = np.asarray(im)[:, :, 3]
    fg = rgb[a > 128]
    if len(fg) == 0:
        return (210, 210, 215)
    fg = fg[:: max(1, len(fg) // 20000)]
    cands = [(210, 210, 215), (0, 255, 0), (255, 0, 255), (45, 48, 58), (255, 255, 255)]
    best, bd = cands[0], -1
    for c in cands:
        d = np.abs(fg - np.array(c)).sum(axis=1)
        score = float(np.percentile(d, 5))
        if score > bd:
            bd, best = score, c
    return best

if bgopt == "auto":
    bg = pick_bg(im)
elif bgopt == "gray":
    bg = (210, 210, 215)
elif bgopt == "dark":
    bg = (45, 48, 58)
elif bgopt == "green":
    bg = (0, 255, 0)
else:
    bg = tuple(int(v) for v in bgopt.split(","))

S = 1024
k = min(S * 0.70 / im.width, S * 0.70 / im.height)
im = im.resize((max(1, round(im.width * k)), max(1, round(im.height * k))), Image.LANCZOS)
canvas = Image.new("RGBA", (S, S), bg + (255,))
canvas.alpha_composite(im, ((S - im.width) // 2, (S - im.height) // 2))
canvas.convert("RGB").save(out)
print("PREP %d,%d,%d %dx%d" % (bg[0], bg[1], bg[2], S, S))
]]
local prep_py_path = o.out .. "/_prep.py"
do
  local f = io.open(prep_py_path, "wb"); f:write(prep_py); f:close()
end
sq = sq or (o.out .. "/sq.png")
local out1 = sh(string.format("%s %q %q %q %q", py, prep_py_path, o.src, sq, o.bg))
local prep_ok = out1:find("PREP") and io.open(sq, "rb")
if not prep_ok then fail("prep", out1:sub(-300), 3) end
io.write(out1:match("PREP[^\n]*") or ""); io.write("\n")

-- ---------- 2) upload ----------
local up_cache = o.out .. "/url.txt"
do
  local f = io.open(up_cache, "r")
  if f then url = (f:read("*a") or ""):match("https://%S+"); f:close() end
end
if not url then
  url = sh(string.format("curl -s -m 60 -F reqtype=fileupload -F fileToUpload=@%q https://catbox.moe/user/api.php", sq))
    :match("https://%S+")
  if not url then fail("upload", "catbox 上传失败（没拿到 URL）：" .. tostring(url), 3) end
  local f = io.open(up_cache, "w"); f:write(url .. "\n"); f:close()
end
print("URL " .. url)

if o.dry then
  print("TURN360 " .. json.encode({ ok = true, step = "dry", name = o.name, sq = sq, url = url, out = o.out }))
  os.exit(0)
end

-- ---------- 3) video（图生视频：--image 才锁得住形象） ----------
local style_words = ({ cartoon = " 2D cartoon illustration style, flat colors, thick dark outline, crisp pixels,",
  photo = " Photorealistic, natural lighting, realistic textures," })[o.style] or ""
local prompt = "The character in the reference image stands still in the center of a plain flat background."
  .. " The character slowly rotates its whole body a full 360 degrees in place: starting from the front view,"
  .. " pivoting smoothly to the right side, then the back, then the left side, and returning to the front view."
  .. " The feet stay in the same spot; arms, head, hair and clothing rotate together at the same constant speed."
  .. " Static camera, no zoom, same character size and position, the background stays flat and even,"
  .. style_words .. " keep the exact same character design, proportions, colors and style as the reference image."
if o.style == "" then
  prompt = prompt:gsub(" keep the exact", " keep the exact")
end
local okm, api = pcall(require, "apimart")
if not okm then fail("video", "require apimart 失败: " .. tostring(api), 3) end
local r, err = api.video_generate({
  model = o.model, prompt = prompt, image_urls = { url },
  duration = o.duration, aspect_ratio = o.aspect, out = o.out, prefix = o.name,
})
if not r then fail("video", err, 1) end
mp4 = r.files and r.files[1]
local td = (r.task and r.task.data) or {}
credits = td.credits_cost or td.cost or 0
end  -- if o.from_mp4 / else

-- ---------- 4) gif（带色底 + 透明底两版） ----------
-- 视频模型出的 mp4 是**不透明**的（没有 alpha 通道），背景就是我 prep 贴上去的那块纯色。
-- 想要「无背景」的展示 gif 得自己做 chromakey：取首帧四角的中位色当键色，ffmpeg chromakey 抠掉。
local gif = o.out .. "/" .. o.name .. "_turn360.gif"
local frames_dir = o.out .. "/gif_frames"
os.execute(string.format("rm -rf %q && mkdir -p %q", frames_dir, frames_dir))
sh(string.format("ffmpeg -v error -y -i %q -vf \"fps=%d,scale=%d:-1\" %q",
  mp4, o.fps, o.gif_width, frames_dir .. "/g%03d.png"))
sh(string.format("ffmpeg -v error -y -framerate %d -i %q -vf \"split[a][b];[a]palettegen=max_colors=200[p];[b][p]paletteuse\" %q",
  o.fps, frames_dir .. "/g%03d.png", gif))

-- 4b) 透明底：探键色 → chromakey → RGBA 帧 → 透明 gif
local key_py = [==[
import sys, numpy as np
from PIL import Image
a = np.asarray(Image.open(sys.argv[1]).convert("RGB")).astype(int)
h, w, _ = a.shape
c = np.array([a[0, 0], a[0, w - 1], a[h - 1, 0], a[h - 1, w - 1]])
m = np.median(c, axis=0).round().astype(int)
print("KEY=%02X%02X%02X" % tuple(m))
]==]
local key_py_path = o.out .. "/_key.py"
do local f = io.open(key_py_path, "wb"); f:write(key_py); f:close() end
keyhex = sh(string.format("%s %q %q", py, key_py_path, frames_dir .. "/g001.png")):match("KEY=(%x%x%x%x%x%x)")
local alpha_dir = o.out .. "/alpha_frames"
local alpha_gif = o.out .. "/" .. o.name .. "_turn360_alpha.gif"
os.execute(string.format("rm -rf %q && mkdir -p %q", alpha_dir, alpha_dir))
if keyhex then
  sh(string.format("ffmpeg -v error -y -i %q -vf \"fps=%d,scale=%d:-1,chromakey=0x%s:0.13:0.06,format=rgba\" -pix_fmt rgba %q",
    mp4, o.fps, o.gif_width, keyhex, alpha_dir .. "/a%03d.png"))
  local mk_py = [==[
import sys, glob
from PIL import Image
fs = sorted(glob.glob(sys.argv[1] + "/a*.png"))
ims = []
for f in fs:
    im = Image.open(f).convert("RGBA")
    al = im.getchannel("A").point(lambda v: 255 if v > 110 else 0)
    im.putalpha(al)
    ims.append(im.convert("P", palette=Image.ADAPTIVE, colors=200))
ims[0].save(sys.argv[2], save_all=True, append_images=ims[1:], duration=int(1000 / int(sys.argv[3])),
            loop=0, transparency=0, disposal=2)
print("ALPHAGIF", len(ims))
]==]
  local mk_py_path = o.out .. "/_alphagif.py"
  do local f = io.open(mk_py_path, "wb"); f:write(mk_py); f:close() end
  sh(string.format("%s %q %q %q %d", py, mk_py_path, alpha_dir, alpha_gif, o.fps))
end

print("TURN360 " .. json.encode({
  ok = true, name = o.name, src = o.src, sq = sq, url = url,
  mp4 = mp4, gif = gif, alpha_gif = alpha_gif, key = keyhex, credits = credits, out = o.out,
}))

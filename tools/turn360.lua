-- tools/turn360.lua —— 一张「正面图」→ 360° 转身展示图（gif + mp4）
--
--   角色展示用：给已经生成好的正面立绘/照片，出一条原地转一圈的 360° 视频（design.md §12.15.19）
--
--   luajit tools/turn360.lua <正面图.png|jpg> --name knight [--out out/turn360_knight]
--        [--style cartoon|photo] [--bg gray|auto|dark|green|r,g,b] [--duration 8]
--        [--aspect 1:1] [--gif-width 400] [--fps 12] [--dry]
--        [--model seedance-1-0-pro-fast] [--vres 480p|720p|1080p]
--            省钱档是默认：seedance-1-0-pro-fast + 480p（8s≈0.70 credits≈¥0.47，实测门禁 PASS）
--            要好画质：--model seedance-2.0-fast --vres 720p（8s≈6.85 credits≈¥4.57，贵 10 倍）
--        [--from-mp4 <已有 mp4>]   # 跳过 prep/upload/video，只重出 gif（改 gif 参数/复现，不花钱）
--        [--frames 24] [--cell 280x356] [--install godot/assets/<名>360] [--no-sprites]
--        [--motion turn360|walk|walk_front|walk_back|run|attack|idle]   # 动作模板：转身 / 侧走 / 朝镜头走 / 背镜头走 / 跑 / 挥击 / 待机
--             walk|run 挑帧走「一个循环」（自动找最像的首尾对），其余走「活动段」
--
-- 链路（五步，一条命令）：
--   1 prep    贴到纯色方图（人物居中占 70%；有 alpha 直接用，没有就 rembg 抠；--bg gray 默认，auto=自动挑离角色最远的底色）
--   2 upload  拿公网 URL（apimart 的 video --image 只认 http/https，base64 会 400）：
--             优先 world/refs/sq_<sha8>.png 的 raw.githubusercontent 直链（永不过期），envs.sh 兜底
--   3 video   apimart /videos/generations（seedance-2.0-fast，图生视频：--image 才锁得住形象）
--   4 gif     ffmpeg 抽帧成 gif；再探键色做 chromakey 出**透明底** gif（视频本身没有 alpha）
--   5 sprites 转身视频 → 24 帧精灵表：探键色抠底 → 帧差剖面取转动段等距挑 N 帧
--             → union bbox 定 cell → tools/vid2sprite.lua（切帧 + 素材门禁）→ 可选 install 入库
--             （--no-sprites 关；--from-mp4 时也照跑，全本地零成本）
--   6 打印   一行 JSON：TURN360 {"ok":true,"name":…,"gif":…,"mp4":…,"sprites":{…},"credits":…}
--
-- 退出码：0 成功 / 1 视频/上传失败 / 2 用法或读不到图。
-- 成本：默认档 seedance-1-0-pro-fast 480p ≈0.088 credits/秒（8s≈0.70 credits≈¥0.47）；
--       seedance-2.0-fast 720P ≈0.856 credits/秒（8s≈6.85 credits≈¥4.57）。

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
  gif_width = 400, fps = 12, dry = false, model = "seedance-1-0-pro-fast", vres = "480p",
  sprite_frames = 24, cell = nil, install = nil, no_sprites = false, motion = "turn360",
  kind = "sprite" }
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
  elseif a == "--vres" then o.vres = argv[i + 1]; i = i + 2
  elseif a == "--motion" then o.motion = argv[i + 1]; i = i + 2
  elseif a == "--prompt-extra" then o.prompt_extra = argv[i + 1]; i = i + 2
  elseif a == "--from-mp4" then o.from_mp4 = argv[i + 1]; i = i + 2
  elseif a == "--frames" then o.sprite_frames = tonumber(argv[i + 1]); i = i + 2
  elseif a == "--cell" then o.cell = argv[i + 1]; i = i + 2
  elseif a == "--install" then o.install = argv[i + 1]; i = i + 2
  elseif a == "--no-sprites" then o.no_sprites = true; i = i + 1
  elseif a == "--dry" then o.dry = true; i = i + 1
  elseif a:sub(1, 1) == "-" then fail("usage", "未知参数 " .. a, 2)
  else o.src = a; i = i + 1 end
end
local IS_FX = o.motion:sub(1, 3) == "fx_"
if IS_FX then o.kind = "fx" end
if not IS_FX then
  if not o.src then fail("usage", "需要一个正面图路径（luajit tools/turn360.lua <img> --name X）", 2) end
  o.src = abspath(o.src)
  if not io.open(o.src, "rb") then fail("usage", "读不到图: " .. o.src, 2) end
else
  o.src = ""
end
if not o.name then
  o.name = o.src:match("([^/]+)%.[%w]+$") or "turn"
end
if not o.out then o.out = ROOT .. "/out/turn360_" .. o.name end
o.out = abspath(o.out)
os.execute(string.format("mkdir -p %q", o.out))

-- 动作模板（--motion）：同一条链路，只换提示词 + 挑帧模式（loop=自动找一个完整循环）
--   turn360 转身（默认） / walk 走路循环 / run 跑步循环 / attack 一次挥击 / idle 待机呼吸
local MOTIONS = {
  turn360 = { loop = false, text =
    "The character in the reference image stands still in the center of a plain flat background."
    .. " The character slowly rotates its whole body a full 360 degrees in place: starting from the front view,"
    .. " pivoting smoothly to the right side, then the back, then the left side, and returning to the front view."
    .. " The feet stay in the same spot; arms, head, hair and clothing rotate together at the same constant speed." },
  walk = { loop = true, text =
    "The character in the reference image turns to face the right side of the frame and walks in place:"
    .. " a smooth looping walk cycle, legs stepping alternately, arms swinging naturally,"
    .. " body bobbing slightly, and the last frame matches the first frame so the cycle loops seamlessly."
    .. " The character stays in the center of the frame at the same size." },
  -- 四向走路的另外两向：同一条图生视频管线（同一张参考图/同一模型/同一 cell）→ 形象与尺寸天然统一。
  -- 左右只出一向（walk），另一向由引擎 flip_h 镜像。
  walk_front = { loop = true, text =
    "The character in the reference image faces the camera directly and walks in place toward the viewer:"
    .. " a smooth looping walk cycle seen from the FRONT view, both shoulders and the chest symmetric,"
    .. " face and the helmet front visible straight on, legs stepping alternately (one leg forward, then the other),"
    .. " arms swinging naturally at the sides, body bobbing slightly,"
    .. " and the last frame matches the first frame so the cycle loops seamlessly."
    .. " The character stays in the center of the frame at the same size, never turns around." },
  walk_back = { loop = true, text =
    "The character in the reference image faces away from the camera and walks in place away from the viewer:"
    .. " a smooth looping walk cycle seen from the BACK view, we see the back of the helmet and the hair hanging down the back,"
    .. " the back of the outfit symmetric, arms swinging at the sides, both legs alternating in a walk seen from behind,"
    .. " body bobbing slightly, and the last frame matches the first frame so the cycle loops seamlessly."
    .. " The character stays in the center of the frame at the same size, never turns around." },
  run = { loop = true, text =
    "The character in the reference image turns to face the right side of the frame and runs in place:"
    .. " a fast looping run cycle, legs driving forward and back, arms pumping, body leaning slightly,"
    .. " and the last frame matches the first frame so the cycle loops seamlessly."
    .. " The character stays in the center of the frame at the same size." },
  attack = { loop = false, text =
    "The character in the reference image faces the right side of the frame and performs one sword swing:"
    .. " winding up, slashing forward in a wide arc, then returning to its standing guard pose."
    .. " One single attack, no walking, the feet stay in the same spot." },
  fx_explosion = { loop = false, fx = true, bg = "black", text =
    "A bright orange and yellow explosion bursts at the center of the frame:"
    .. " a sudden flash, then an expanding fireball with flying sparks, embers and a plume of dark smoke,"
    .. " peaking quickly and fading away to the empty background."
    .. " On a pure solid black background: the effect is the only light in the frame."
    .. " No characters, no text, no UI, centered effect." },
  fx_fireworks = { loop = false, fx = true, bg = "black", text =
    "A colorful firework bursts at the center of the frame:"
    .. " a single rocket streak then a big round starburst of bright sparks in red, gold, cyan and purple,"
    .. " trailing embers falling and fading away to the empty background."
    .. " On a pure solid black background: the effect is the only light in the frame."
    .. " No characters, no text, no UI, centered effect." },
  idle = { loop = true, text =
    "The character in the reference image stands in place facing the right side of the frame and idles:"
    .. " a subtle breathing loop, chest and shoulders rising and falling slightly, a small sway,"
    .. " and the last frame matches the first frame so the loop is seamless. No walking." },
}
local mo = MOTIONS[o.motion]
if not mo then fail("usage", "未知 --motion " .. tostring(o.motion) .. "（turn360|walk|walk_front|walk_back|run|attack|idle）", 2) end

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
if src == "FX":
    bg = (0, 0, 0) if bgopt in ("black", "auto") else ((255, 255, 255) if bgopt == "white" else ((0, 255, 0) if bgopt == "green" else (210, 210, 215)))
    Image.new("RGB", (1024, 1024), bg).save(out)
    print("PREP %d,%d,%d 1024x1024" % bg)
    sys.exit(0)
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
if IS_FX and o.bg == "gray" then o.bg = mo.bg or "black" end
local out1 = sh(string.format("%s %q %q %q %q", py, prep_py_path, IS_FX and "FX" or o.src, sq, o.bg))
local prep_ok = out1:find("PREP") and io.open(sq, "rb")
if not prep_ok then fail("prep", out1:sub(-300), 3) end
io.write(out1:match("PREP[^\n]*") or ""); io.write("\n")

-- ---------- 2) upload ----------
-- 图床只为一件事：把 sq.png 变成 apimart 能拉的 http 直链（video --image 只认 http/https，base64 会 400）。
-- 顺序：
--   ① 仓库里已有的 world/refs/sq_<sha8>.png → raw.githubusercontent.com 直链
--      （内容寻址、永不过期、零上传；代价 = 图得 commit+push 进仓库）
--   ② envs.sh 兜底（一行直链，但响应带 x-expires → 会过期，只适合临时）
--   注：catbox / litterbox（2027-01-02 已挂，空回包）、0x0.st（关停上传）、
--       tmpfiles（/dl/ 直链 302 回 HTML → apimart 报 Unsupported media format）都别再指望。
local up_cache = o.out .. "/url.txt"
do
  local f = io.open(up_cache, "r")
  if f then url = (f:read("*a") or ""):match("https://%S+"); f:close() end
end
if not url then
  -- ① 内容寻址的仓库内参考图 → raw 直链（先确认 HEAD 里真有这个文件 + raw 真的 200）
  local ok_sha, sha_mod = pcall(require, "sha256")
  local ref_rel
  if ok_sha then
    local fh = io.open(sq, "rb")
    if fh then
      local bytes = fh:read("*a"); fh:close()
      ref_rel = "world/refs/sq_" .. sha_mod.sha256(bytes):sub(1, 8) .. ".png"
    end
  end
  if ref_rel and sh("git cat-file -e HEAD:" .. ref_rel .. " 2>/dev/null && echo YES"):find("YES") then
    local remote = (sh("git remote get-url origin"):gsub("%s+$", ""))
    -- 注意别写 `local o, r = A or B`：or 只保留第一个返回值（r 会是 nil）
    local owner, repo = remote:match("github%.com[:/]([^/]+)/([^/]+)%.git$")
    if not owner then owner, repo = remote:match("github%.com[:/]([^/]+)/([^/]+)$") end
    local branch = (sh("git rev-parse --abbrev-ref HEAD"):gsub("%s+$", ""))
    if owner and repo and branch ~= "" then
      local cand = string.format("https://raw.githubusercontent.com/%s/%s/%s/%s",
        owner, repo, branch, ref_rel)
      local hdr = sh(string.format("curl -sI -m 20 %q", cand))
      if hdr:find("HTTP/[%d%.]+ 200") and (hdr:lower():find("content%-type: image/")) then
        url = cand
        print("UPLOAD raw " .. ref_rel)
      end
    end
  end
  if not url then
    -- ② envs.sh 兜底：`curl -F file=@x.png https://envs.sh` → 一行直链
    url = sh(string.format("curl -s -m 60 -F file=@%q https://envs.sh", sq)):match("https://%S+")
    if url then print("UPLOAD envs.sh") end
  end
  if not url then
    fail("upload", "拿不到公网 URL：world/refs/sq_<sha8>.png 没进仓库（raw 需 commit+push），envs.sh 也没回直链", 3)
  end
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
local prompt
if IS_FX then
  prompt = mo.text
    .. " Static camera, no zoom, the effect stays centered, the background stays flat and even,"
    .. style_words .. " clean 2D game VFX sprite sheet look."
else
  prompt = mo.text
    .. " Static camera, no zoom, same character size and position, the background stays flat and even,"
    .. style_words .. " keep the exact same character design, proportions, colors and style as the reference image."
end
if o.prompt_extra and o.prompt_extra ~= "" then prompt = prompt .. " " .. o.prompt_extra end
local okm, api = pcall(require, "apimart")
if not okm then fail("video", "require apimart 失败: " .. tostring(api), 3) end
local r, err = api.video_generate({
  model = o.model, prompt = prompt, image_urls = { url },
  duration = o.duration, aspect_ratio = o.aspect, resolution = o.vres,
  out = o.out, prefix = o.name,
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

-- 4b) 透明底：探键色 → **软键**（不是 ffmpeg chromakey）→ 透明 gif
-- 为什么不用 chromakey：灰底（--bg gray，默认）时角色银甲和底色只差一点点，
-- chromakey 的 similarity 会把**角色本身**也扣掉（实测 480P 那版透明 gif 只剩几点碎渣）。
-- 改用和 sprites 同一套软键：alpha = clamp((|rgb-key|_1 - 60)/110, 0, 1)，任何底色都稳。
-- 抠底用**漫水填充**（不是全局软键）：从图像四边出发，把「与键色足够近 && 和边界连通」的像素判成背景。
-- 为什么必须这样：软键按色差给 alpha，银甲（灰白）和灰底只差一点 → 盔甲本体被扣成半透明（实测头盔 47% 像素
-- alpha<128，在深色底上看得见背景透出来）。漫水填充只看「连不连通」：盔甲被描边包住、不与边界连通 → 全不透明。
local KEYHELP = [[
def key_alpha(rgb, key, tol=42.0):
    d = np.abs(rgb - key).sum(axis=2)
    near = d < tol
    h, w = near.shape
    seed = np.zeros((h, w), bool)
    seed[0, :] = seed[-1, :] = True
    seed[:, 0] = seed[:, -1] = True
    seed &= near
    try:
        from scipy.ndimage import binary_propagation
        bg = binary_propagation(seed, mask=near)
    except Exception:
        bg = seed.copy()
        while True:
            nb = bg.copy()
            nb[1:, :] |= bg[:-1, :]
            nb[:-1, :] |= bg[1:, :]
            nb[:, 1:] |= bg[:, :-1]
            nb[:, :-1] |= bg[:, 1:]
            nb &= near
            if (nb == bg).all():
                break
            bg = nb
    a = np.where(bg, 0.0, 1.0)
    edge = (~bg) & (d < tol * 1.6)
    a = np.where(edge, np.clip((d - tol) / (tol * 0.6), 0, 1), a)
    return (a * 255).astype(np.uint8)

def defringe(rgb, al, iters=6):
    # 白边/灰边：semi-transparent 像素的 RGB 里混着键色（浅灰底）→ 边缘发白发亮。
    # 用最近「实心」像素的颜色替换它们（颜色外扩），alpha 保持不变。
    out = rgb.copy()
    known = al >= 250
    for _ in range(iters):
        if known.all():
            break
        nb = np.zeros_like(out)
        cnt = np.zeros(al.shape, np.float32)
        for dy, dx in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            k = np.roll(known, (dy, dx), (0, 1))
            c = np.roll(out, (dy, dx), (0, 1))
            nb += c * k[..., None]
            cnt += k
        upd = (~known) & (cnt > 0)
        if not upd.any():
            break
        out[upd] = nb[upd] / cnt[upd][:, None]
        known = known | upd
    return out
]]
local key_py = [==[
import sys, glob, numpy as np
from PIL import Image
fs = sorted(glob.glob(sys.argv[1] + "/g*.png"))
a0 = np.asarray(Image.open(fs[0]).convert("RGB")).astype(np.float32)
h, w, _ = a0.shape
corners = np.array([a0[0, 0], a0[0, w - 1], a0[h - 1, 0], a0[h - 1, w - 1]])
key = np.median(corners, axis=0)
keyhex = "%02X%02X%02X" % tuple(key.round().astype(int))
print("KEY=" + keyhex)
__KEYHELP__
ims = []
for f in fs:
    a = np.asarray(Image.open(f).convert("RGB")).astype(np.float32)
    al = key_alpha(a, key) / 255.0
    rgba = np.dstack([a.astype(np.uint8), (al * 255).astype(np.uint8)])
    im = Image.fromarray(rgba, "RGBA")
    im.putalpha(im.getchannel("A").point(lambda v: 255 if v > 110 else 0))
    ims.append(im.convert("P", palette=Image.ADAPTIVE, colors=200))
ims[0].save(sys.argv[2], save_all=True, append_images=ims[1:], duration=int(1000 / int(sys.argv[3])),
            loop=0, transparency=0, disposal=2)
print("ALPHAGIF %d" % len(ims))
]==]
local alphagif_py = o.out .. "/_alphagif.py"
do local f = io.open(alphagif_py, "wb"); f:write((key_py:gsub("__KEYHELP__", function() return KEYHELP end))); f:close() end
local alpha_gif = o.out .. "/" .. o.name .. "_turn360_alpha.gif"
local aout = sh(string.format("%s %q %q %q %d", py, alphagif_py, frames_dir, alpha_gif, o.fps))
keyhex = aout:match("KEY=(%x%x%x%x%x%x)")

-- ---------- 5) sprites：转身视频 → N 帧精灵表（vid2sprite + 素材门禁 + 可选入库） ----------
-- 为什么要在 turn360 里做：视频模型出的是**带纯色底的不透明 mp4**，直接喂 vid2sprite 会因为
-- 「不是绿幕」而不抠像（keyed=false，画面带底）。所以这里先按探到的键色抠成 RGBA 帧，
-- 再挑帧（帧差剖面取转动段等距 N 帧 —— 连续 97 帧太密，素材门禁的 motion>=0.5 会红）、
-- 用 union bbox 定 cell，最后调 tools/vid2sprite.lua 一把出帧+门禁+入库。
local sprites
if not o.no_sprites then
  local pick_py = [==[
import sys, os, glob, json, subprocess
import numpy as np
from PIL import Image
__KEYHELP__
mp4, out, nfr, cellopt, fps, mode = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], int(sys.argv[5]), sys.argv[6]
tmp = os.path.join(out, "_full")
os.makedirs(tmp, exist_ok=True)
subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", mp4, "-vf", "fps=%d" % fps,
                os.path.join(tmp, "f%03d.png")], check=True)
fs = sorted(glob.glob(os.path.join(tmp, "f*.png")))
a0 = np.asarray(Image.open(fs[0]).convert("RGB")).astype(np.float32)
h, w, _ = a0.shape
corners = np.array([a0[0, 0], a0[0, w - 1], a0[h - 1, 0], a0[h - 1, w - 1]])
key = np.median(corners, axis=0)
frames = []
for f in fs:
    a = np.asarray(Image.open(f).convert("RGB")).astype(np.float32)
    al = key_alpha(a, key)
    frames.append(np.dstack([defringe(a, al).astype(np.uint8), al]))
gray = [np.asarray(Image.fromarray(fr[:, :, :3]).convert("L").resize((64, 64))).astype(float) for fr in frames]
diffs = [float(np.abs(gray[i + 1] - gray[i]).mean()) for i in range(len(gray) - 1)]
thr = max(float(np.percentile(diffs, 60)) * 0.5, 0.5) if diffs else 0.5
act = [i for i, x in enumerate(diffs) if x >= thr]
if mode == "loop":
    # 循环动作（走/跑/待机）：找「最像的一对首尾帧」当循环边界（跨度 >= nfr 帧）
    g = np.stack(gray)
    n = len(gray)
    best = (1e9, 0, n - 1)
    for i0 in range(n):
        for j0 in range(i0 + max(4, nfr), n):
            dd = float(np.abs(g[i0] - g[j0]).mean())
            if dd < best[0]:
                best = (dd, i0, j0)
    _, si, sj = best
    seg = (si, sj)
    span = max(1, sj - si)
    picks = sorted(set(si + round(k * span / nfr) for k in range(nfr)))
else:
    seg = (act[0], act[-1] + 1) if act else (0, len(frames) - 1)
    picks = sorted(set(round(seg[0] + i * (seg[1] - seg[0]) / max(1, nfr - 1)) for i in range(nfr)))
ys, xs = [], []
for k in picks:
    m = frames[k][:, :, 3] > 128
    if m.any():
        yy, xx = np.where(m)
        ys += [int(yy.min()), int(yy.max())]; xs += [int(xx.min()), int(xx.max())]
bx0, by0, bx1, by1 = min(xs), min(ys), max(xs), max(ys)
bw, bh = bx1 - bx0 + 1, by1 - by0 + 1
if cellopt:
    cw, ch = [int(v) for v in cellopt.lower().split("x")]
else:
    cw = max(32, int(round(bw * 0.5 / 2)) * 2); ch = max(32, int(round(bh * 0.5 / 2)) * 2)
pdir = os.path.join(out, "pick")
os.makedirs(pdir, exist_ok=True)
for i, k in enumerate(picks):
    Image.fromarray(frames[k]).save(os.path.join(pdir, "p%03d.png" % i))
print("PICK " + json.dumps({"n": len(picks), "segment": list(seg), "cell": "%dx%d" % (cw, ch),
      "bbox": [bw, bh], "key": "%02X%02X%02X" % tuple(key.round().astype(int)), "dir": pdir}))
]==]
  local pick_py_path = o.out .. "/_pick.py"
  do local f = io.open(pick_py_path, "wb"); f:write((pick_py:gsub("__KEYHELP__", function() return KEYHELP end))); f:close() end
  local pout = sh(string.format("%s %q %q %q %d %q %d %s", py, pick_py_path, mp4, o.out,
    o.sprite_frames, o.cell or "", o.fps, mo.loop and "loop" or "turn"))
  local pline = pout:match("PICK ([^\n]+)")
  if not pline then
    sprites = { ok = false, step = "pick", error = pout:sub(-300) }
  else
    local pinfo = json.decode(pline)
    local cell = pinfo.cell
    local cw = tonumber(cell:match("^(%d+)")) or 280
    local ch = tonumber(cell:match("x(%d+)$")) or 356
    local cols = math.ceil(math.sqrt(pinfo.n * ch / cw))
    local rows = math.ceil(pinfo.n / cols)
    local sdir = o.out .. "/asset_" .. o.name
    local cmd = string.format(
      "luajit tools/vid2sprite.lua %q --out %q --name %q --frames %d --cell %s --cols %d --rows %d --seg-thresh 0.0 --kind %s",
      pinfo.dir, sdir, o.name, pinfo.n, cell, cols, rows, o.kind)
    if o.install then
      cmd = cmd .. string.format(" --install %q", abspath(o.install))
    end
    local vout = sh(cmd)
    local vline = vout:match("VID2SPRITE ([^\n]+)")
    if not vline then
      sprites = { ok = false, step = "vid2sprite", error = vout:sub(-300) }
    else
      local v = json.decode(vline)
      v.key = pinfo.key; v.segment = pinfo.segment; v.bbox = pinfo.bbox; v.cmd = cmd
      sprites = v
    end
  end
end

print("TURN360 " .. json.encode({
  ok = (not sprites) or sprites.ok == true, name = o.name, src = o.src, sq = sq, url = url,
  mp4 = mp4, gif = gif, alpha_gif = alpha_gif, key = keyhex, credits = credits, out = o.out,
  model = o.model, vres = o.vres, motion = o.motion, kind = o.kind,
  sprites = sprites,
}))

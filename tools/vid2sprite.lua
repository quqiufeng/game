-- tools/vid2sprite.lua —— 路线②：AI 视频 → 精灵表（LuaJIT 入口，纯数值活在 native/vidsprite.c）
--
--   luajit tools/vid2sprite.lua <video.mp4|frames_dir> --out out/asset_<name> [--name N]
--        [--frames 16] [--cell 96x96] [--cols 4] [--rows 4] [--min-diff 0.6]
--        [--seg-thresh 1.0] [--pad 8] [--install godot/assets/<名>16]
--
-- 一条命令 = ffmpeg 抽全帧 → C 内核（抠绿幕 / 脚底对齐 / 缩 cell / 帧差剖面找动作段
-- / 挑 N 帧 / 写帧 PNG+sheet.png+manifest.json）→ 素材门禁 → 可选入库。
-- 输出一行 JSON：VID2SPRITE {"ok":true,"dir":…,"frames":16,"segment":[a,b],"picks":[…],
--   "min_adj_diff":…,"keyed":true,"gate":"SLICE CHECK PASS …"}；失败带 "step"/"error"。
-- 退出码：0 全绿 / 1 门禁红 / 2 用法错 / 3 处理失败（没帧/读不了）。
--
-- 为什么不是「fps=8 固定采样」：固定采样会抽到动作首尾的静止站姿帧，素材门禁的
-- motion >= 0.5 直接红。必须按帧差剖面找动作段再挑帧（design.md §12.15.10）。

local ROOT = io.popen("pwd"):read("*l")
package.path = ROOT .. "/sim/game/?.lua;" .. ROOT .. "/godot/?.lua;" .. package.path
local json = require("json")

local function quote(s) return string.format("%q", s) end

local function fail(step, msg, code)
  print("VID2SPRITE " .. json.encode({ ok = false, step = step, error = tostring(msg) }))
  os.exit(code or 3)
end

local function abspath(p)
  if p:sub(1, 1) == "/" then return p end
  return ROOT .. "/" .. p
end

-- ---------- 参数 ----------
local o = { frames = 16, cell = "96x96", cols = 4, rows = 4,
  min_diff = 0.6, seg_thresh = 1.0, pad = 8, kind = "sprite" }
local argv = { ... }
local i = 1
while i <= #argv do
  local a = argv[i]
  if a:sub(1, 1) == "-" and a:sub(1, 2) == "--" then
    local k = a:sub(3):gsub("%-", "_")
    if k == "help" then print(io.open(ROOT .. "/tools/vid2sprite.lua"):read("*a"):match("^%-%-(.-)\n%-%-")); os.exit(0) end
    local v = argv[i + 1]
    if not v then fail("usage", "参数 --" .. k .. " 缺值", 2) end
    i = i + 2
    if k == "frames" or k == "cols" or k == "rows" or k == "pad" then
      o[k] = tonumber(v) or fail("usage", "--" .. k .. " 要数字", 2)
    elseif k == "min_diff" or k == "seg_thresh" then
      o[k] = tonumber(v) or fail("usage", "--" .. k .. " 要数字", 2)
    else
      o[k] = v
    end
  else
    o.src = a
    i = i + 1
  end
end
if not o.src then fail("usage", "需要一个视频文件（或帧目录）参数", 2) end
if not o.out then fail("usage", "需要 --out DIR（如 out/asset_knight_block）", 2) end
if not o.name then
  o.name = o.out:gsub("/+$", ""):match("[^/]+$"):gsub("^asset_", "")
end
o.out = abspath(o.out)
if o.install then o.install = abspath(o.install) end

local cw, ch = o.cell:lower():match("^(%d+)x(%d+)$")
cw, ch = tonumber(cw), tonumber(ch)
if not cw or not ch or not o.cell:lower():match("^%d+x%d+$") then
  fail("usage", "--cell 要写成 96x96", 2)
end

local fs = o.src:sub(1, 1) == "/" and o.src or (ROOT .. "/" .. o.src)
local probe = io.open(fs, "rb")
if not probe then fail("usage", "找不到输入：" .. o.src, 2) end
local is_dir = probe:read(0) == nil and (os.execute("test -d " .. quote(fs)) == true or os.execute("test -d " .. quote(fs)) == 0)
probe:close()

os.execute("mkdir -p " .. quote(o.out))
-- 先清掉旧的 <name>_k.png（保持目录干净，门禁按 manifest.frame_count 数帧）
os.execute(string.format("rm -f %s/%s_*.png", quote(o.out), o.name))

-- ---------- 1) 抽全帧 ----------
local frames_dir = fs
local nf = 0
if not is_dir then
  frames_dir = o.out .. "/all"
  os.execute("rm -rf " .. quote(frames_dir) .. " && mkdir -p " .. quote(frames_dir))
  local rc = os.execute(string.format(
    "ffmpeg -y -v error -i %s %s 2>&1", quote(fs), quote(frames_dir .. "/a%04d.png")))
  if rc ~= true and rc ~= 0 then fail("frames", "ffmpeg 抽帧失败（rc=" .. tostring(rc) .. "）", 3) end
  local p = io.popen("ls -1 " .. quote(frames_dir) .. "/a*.png 2>/dev/null | wc -l")
  nf = tonumber(p:read("*a") or "0") or 0
  p:close()
  if nf < 4 then fail("frames", "帧数太少（" .. nf .. "）", 3) end
end

-- ---------- 2) C 内核 ----------
local nat = require("ffi_native")
if not nat.available then fail("native", "load 不了 native/libgame_native.so: " .. tostring(nat.err) .. "（./native/build.sh）", 3) end
local r, rc = nat.vid2sprite(frames_dir, o.out, o.name, o.frames, cw, ch, o.cols, o.rows,
  o.min_diff, o.seg_thresh, o.pad)
if not r then
  local why = ({ [1] = "读不了帧 PNG", [2] = "全部帧都是空的（绿幕抠没了？）",
    [3] = "动作段帧数 < 需要帧数", [4] = "写文件失败", [5] = "C 内核不可用" })[rc] or ("rc=" .. tostring(rc))
  fail("native", why, 3)
end

-- ---------- 2.5) kind=fx：把 kind 写进 manifest（asset_check 据此豁免脚底对齐/逐帧不透明） ----------
-- C 内核写的 manifest 是单行 JSON：在开头 `{` 后插一个字段即可（别重写成 js，字段顺序无关）。
if o.kind == "fx" then
  local mpath = o.out .. "/manifest.json"
  local mf = io.open(mpath, "rb")
  if mf then
    local body = mf:read("*a") or ""
    mf:close()
    if not body:find('"kind"', 1, true) then
      local wf = io.open(mpath, "wb")
      if wf then
        local patched = body:gsub("^{", '{"kind":"fx",', 1)
        wf:write(patched)
        wf:close()
      end
    end
  end
end

-- ---------- 3) meta.json（溯源：来源 / 段落 / 挑帧 / 抠幕参数） ----------
local meta = {
  name = o.name, kind = o.kind, created_at = os.time(), source = fs, do_key = r.keyed,
  fps_frames = r.nframes, segment = { r.seg_a, r.seg_b }, picks = r.picks,
  min_adj_diff = r.min_adj_diff, cell = o.cell,
  key = r.keyed and "alpha=clip((40-(G-max(R,B)))/40,0,1); G=min(G,max(R,B)+20)" or "none",
}
local mf = io.open(o.out .. "/meta.json", "wb")
if mf then mf:write(json.encode(meta)); mf:close() end

-- ---------- 4) 素材门禁 + 可选入库 ----------
local function run(cmd)
  local p = io.popen(cmd .. " 2>&1")
  local s = p:read("*a") or ""
  local ok = p:close()
  return s, ok
end

local gout, gok = run(string.format("luajit tests/slice.lua --check %s", quote(o.out)))
gout = gout:gsub("%s+$", "")
local last = gout:match("[^\n]*$") or ""
local gate_ok = last:find("SLICE CHECK PASS", 1, true) ~= nil

local picks_hi, picks_lo = {}, {}
for k, v in ipairs(r.picks) do picks_hi[k] = v end

local res = {
  ok = gate_ok, dir = o.out, frames = #r.picks, cell = o.cell,
  segment = { r.seg_a, r.seg_b }, picks = picks_hi,
  min_adj_diff = r.min_adj_diff, keyed = r.keyed,
  gate = last,
}
if not gate_ok then
  res.step = "check"
  print("VID2SPRITE " .. json.encode(res))
  os.exit(1)
end

if o.install then
  local iout, iok = run(string.format("luajit tests/asset.lua install %s --dest %s",
    quote(o.out), quote(o.install)))
  local line = iout:match("ASSET %b{}") or iout:gsub("%s+$", "")
  local lg = line:match('"gate":"(.-)"')
  res.install = { ok = iok == true or iok == 0, gate = lg, dest = o.install }
  res.ok = (iok == true or iok == 0)
  if not res.ok then res.step = "install" end
end
print("VID2SPRITE " .. json.encode(res))
os.exit(res.ok and 0 or 1)

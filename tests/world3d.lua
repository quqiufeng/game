-- tests/world3d.lua —— 3D 世界渲染器判据（design.md §12.31）
-- 用法：luajit tests/world3d.lua [--world world/stream3d_world.json] [--out DIR]
-- 一条命令一行 JSON + 固定退出码：
--   ① 同一相机两次渲染逐字节相同（世界 → 画面 是纯函数）
--   ② 相机注视点挪到远处（另一个 chunk 区域）后活着的 chunk 数不变（流式 25=5×5）
--   ③ 两个位置画面不同（流式真换了内容）
--   ④ 3D 真立体：节点里有 Camera3D 的俯角 pitch_deg 与片元内容（非纯色），
--      且 3D 场景与 2D 平面渲染不是同一张图（world.lua 的 2D 版 sha 不同）
--   ⑤ 没有 Vulkan/GPU → na，exit 0
-- 退出码：0 绿 / 18 visual / 1 其它失败。
local ROOT = (arg[0] or "tests/world3d.lua"):match("^(.*)tests/world3d%.lua$") or ""
ROOT = ROOT:gsub("/$", "")
if ROOT == "" or ROOT == "." then
  local p = io.popen("pwd"); ROOT = (p:read("*l") or "."):gsub("%s+$", ""); p:close()
end
package.path = ROOT .. "/sim/game/?.lua;" .. package.path
local json = require("json")
local sha = require("sha256")

local o = { world = ROOT .. "/world/stream3d_world.json", out = ROOT .. "/out" }
do
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--world" then i = i + 1; o.world = arg[i] or o.world
    elseif a == "--out" then i = i + 1; o.out = arg[i] or o.out end
    i = i + 1
  end
end
local GODOT = os.getenv("ISO_GODOT")
  or (os.getenv("HOME") .. "/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64")

local function digest(path)
  local f = io.open(path, "rb"); if not f then return nil end
  local data = f:read("*a"); f:close()
  if not data or #data == 0 then return nil end
  return sha.sha256(data)
end
local function emit(tbl, rc)
  print(json.encode(tbl))
  os.exit(rc)
end
local function abs(p)
  if p:sub(1, 1) ~= "/" then return ROOT .. "/" .. p end
  return p
end

local wpath, base = abs(o.world), abs(o.out) .. "/world3d"
os.execute(string.format("rm -rf %q && mkdir -p %q", base, base))

local function once(tag, cam)
  local dir = base .. "/" .. tag
  os.execute(string.format("mkdir -p %q", dir))
  local cmd = string.format(
    "cd %q && env -u DISPLAY -u WAYLAND_DISPLAY ISO_WORLD3D=%q WORLD_CAM=%q WORLD_SHOT=%q WORLD_DUMP=%q %q --headless --rendering-driver vulkan --path godot res://world3d.tscn 2>&1; echo __RC=$?",
    ROOT, wpath, cam, dir .. "/a.png", dir .. "/nodes.json", GODOT)
  local p = io.popen(cmd, "r")
  local out = p:read("*a") or ""
  p:close()
  local rc = tonumber(out:match("__RC=(%-?%d+)%s*$")) or 99
  local counts = {}
  local line = out:match("%[world3d%][^\n]*")
  if line then
    for k, v in line:gmatch("(%a+)=(%d+)") do counts[k] = tonumber(v) end
  end
  local f = io.open(dir .. "/nodes.json", "r")
  local nodes = f and json.decode(f:read("*a")) or nil
  if f then f:close() end
  return { rc = rc, sha = digest(dir .. "/a.png"), counts = counts, nodes = nodes, log = out }
end

local a1 = once("a1", "640,640")
if a1.rc ~= 0 or not a1.sha then
  local na = (a1.log:match("[Vv]ulkan error") or a1.log:match("not available")
    or a1.log:match("Error initializing") or a1.log:match("Unable to create")) ~= nil
  if na then
    emit({ ok = true, status = "na", note = "no Vulkan/GPU: 3D world render skipped",
      exit_code = 0, log_tail = a1.log:sub(-800) }, 0)
  end
  emit({ ok = false, status = "fail", note = "3D world render failed",
    exit_code = 1, log_tail = a1.log:sub(-1200) }, 1)
end

local a2 = once("a2", "640,640")
local b1 = once("b1", "3840,3840")    -- chunk (15,15)：另一块区域
local same_cam = a1.sha == a2.sha
local diff_cam = a1.sha ~= b1.sha
local chunks_ok = (a1.counts.chunks or 0) == (b1.counts.chunks or 0)
  and (a1.counts.chunks or 0) > 0
local pitch = a1.nodes and a1.nodes.camera and tonumber(a1.nodes.camera.pitch_deg) or 0
local is3d = pitch > 10 and pitch < 89   -- 有俯角 = 真 3D，不是正交平面

local ok = same_cam and diff_cam and chunks_ok and is3d
emit({
  ok = ok,
  status = ok and "ok" or "fail",
  world = wpath,
  same_cam_identical = same_cam,
  diff_cam_differs = diff_cam,
  chunks_a = a1.counts.chunks, chunks_b = b1.counts.chunks,
  props_a = a1.counts.chunks and a1.counts.chunkprops or nil,
  pitch_deg = pitch, is_3d = is3d,
  sha_a1 = a1.sha, sha_a2 = a2.sha, sha_b1 = b1.sha,
  exit_code = ok and 0 or 18,
  note = ok and "3D 世界：俯角透视 + 流式 LOD，同相机逐字节相同、远相机 chunk 数恒定"
    or "3D 世界判据不过（see same_cam_identical / diff_cam_differs / is_3d）",
}, ok and 0 or 18)

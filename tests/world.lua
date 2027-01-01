-- tests/world.lua —— 「世界模型 → 直接渲染」判据（design.md §12.29）
-- 用法：luajit tests/world.lua [--world world/demo_world.json] [--out DIR] [--json]
-- 一条命令：world.json → offscreen Vulkan（无 DISPLAY / 无窗口）跑真引擎 → png。
-- 判据：
--   ① 出图成功（png 存在且非空）且 [world] 行打印了建好的节点计数（bg/grid/sprites/dots/lights/hud）
--   ② 同一份 world.json 跑两次，两张 png 逐字节相同（md5/sha256 相等）→ 渲染是世界的函数
--   ③ 没有 Vulkan/GPU（offscreen 走不通）→ 记 na，exit 0（不假装绿，也不误报红）
-- 退出码沿用 §8.2 字典：0 绿 / 18 visual（两次画面不同）。
local ROOT = (arg[0] or "tests/world.lua"):match("^(.*)tests/world%.lua$") or ""
ROOT = ROOT:gsub("/$", "")
if ROOT == "" or ROOT == "." then
  local p = io.popen("pwd"); ROOT = (p:read("*l") or "."):gsub("%s+$", ""); p:close()
end
package.path = ROOT .. "/sim/game/?.lua;" .. package.path
local json = require("json")
local sha = require("sha256")

local o = { world = ROOT .. "/world/demo_world.json", out = ROOT .. "/out", json = true }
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

local function run(cmd, timeout)
  local p = io.popen(cmd .. " 2>&1; echo __RC=$?", "r")
  local out = p:read("*a") or ""
  p:close()
  local rc = tonumber(out:match("__RC=(%-?%d+)%s*$")) or 99
  return rc, out
end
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

-- world 路径必须是绝对路径（引擎在 godot/ 里跑，cwd 不同）
local wpath = o.world
if wpath:sub(1, 1) ~= "/" then wpath = ROOT .. "/" .. wpath end
-- 引擎 --path godot 会把 cwd 切进 godot/，所以 --out 也必须是绝对路径
if o.out:sub(1, 1) ~= "/" then o.out = ROOT .. "/" .. o.out end
local BASE = o.out .. "/world"
os.execute(string.format("rm -rf %q && mkdir -p %q/a %q/b", BASE, BASE, BASE))

-- A / B 两次都走 offscreen Vulkan（--headless + 显式 --rendering-driver vulkan，patch 0006）
local function once(sub)
  local dir = BASE .. "/" .. sub
  local cmd = string.format(
    "cd %q && env -u DISPLAY -u WAYLAND_DISPLAY ISO_WORLD=%q WORLD_SHOT=%q WORLD_DUMP=%q %q --headless --rendering-driver vulkan --path godot res://world.tscn",
    ROOT, wpath, dir .. "/a.png", dir .. "/nodes.json", GODOT)
  return run(cmd)
end

local rcA, logA = once("a")
local pngA = BASE .. "/a/a.png"
local shaA = digest(pngA)

-- 没有 Vulkan/GPU：offscreen 起不来 → na（不假装绿）
if rcA ~= 0 or not shaA then
  local na = (logA:match("[Vv]ulkan error") or logA:match("not available")
    or logA:match("Error initializing") or logA:match("Unable to create")) ~= nil
  if na then
    emit({ ok = true, status = "na", note = "no Vulkan/GPU: offscreen world render skipped",
      exit_code = 0, log_tail = logA:sub(-800) }, 0)
  end
  emit({ ok = false, status = "fail", note = "world render failed (offscreen Vulkan)",
    exit_code = 1, log_tail = logA:sub(-1200) }, 1)
end

local rcB, _ = once("b")
local pngB = BASE .. "/b/a.png"
local shaB = digest(pngB)

-- 节点计数从 [world] 行读（渲染器自己报的：建了哪些节点）
local line = logA:match("%[world%][^\n]*")
local counts = {}
if line then
  for k, v in line:gmatch("(%a+)=(%d+)") do counts[k] = tonumber(v) end
end
local f = io.open(BASE .. "/a/nodes.json", "r")
local nodes = f and json.decode(f:read("*a")) or nil
if f then f:close() end

local same = shaA ~= nil and shaA == shaB
local ok = same and rcB == 0 and (counts.sprites or 0) > 0
emit({
  ok = ok,
  status = ok and "ok" or "fail",
  world = wpath,
  sha_a = shaA, sha_b = shaB,
  identical = same,
  counts = counts,
  camera = nodes and nodes.camera or nil,
  exit_code = ok and 0 or 18,
  note = ok and "同一份世界模型两次渲染逐字节相同（世界 → 画面 是纯函数）"
    or "两次渲染不同（或渲染失败）→ 画面不是世界模型的纯函数",
}, ok and 0 or 18)

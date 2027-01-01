-- tests/offscreen.lua —— offscreen Vulkan（--headless 真出帧）判据（design.md §12.28）
-- 用法：luajit tests/offscreen.lua [--json] [--out DIR]
-- 两条路同脚本各出一张 png：
--   A) --headless --rendering-driver vulkan（无 surface / 无 swapchain / 无 DISPLAY）
--   B) 有显示驱动（无 DISPLAY 时自动 xvfb，patches/0003）
-- 判据：两张 png 逐字节相同（md5 相等）。不同 → exit 18（visual）。
-- 没有 Vulkan（或没有 GPU）时 A 走不通 → 记 na，exit 0（不许假装绿，也不许误报红）。
-- 退出码沿用 §8.2 字典。
local ROOT = (arg[0] or "tests/offscreen.lua"):match("^(.*)tests/offscreen%.lua$") or ""
ROOT = ROOT:gsub("/$", "")
if ROOT == "" or ROOT == "." then
  local p = io.popen("pwd"); ROOT = (p:read("*l") or "."):gsub("%s+$", ""); p:close()
end
package.path = ROOT .. "/sim/game/?.lua;" .. package.path
local json = require("json")
local sha = require("sha256")

local o = { script = "right:20", out = ROOT .. "/out", json = true }
do
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--script" then i = i + 1; o.script = arg[i] or o.script
    elseif a == "--out" then i = i + 1; o.out = arg[i] or o.out end
    i = i + 1
  end
end
local GODOT = os.getenv("ISO_GODOT") or (os.getenv("HOME") .. "/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64")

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
  if not data then return nil end
  return sha.sha256(data)
end
local function emit(tbl, rc)
  print(json.encode(tbl))
  os.exit(rc)
end

local BASE = o.out .. "/offscreen"
os.execute(string.format("rm -rf %q && mkdir -p %q/a %q/b", BASE, BASE, BASE))

-- A) offscreen Vulkan：显式 --rendering-driver vulkan + 无 DISPLAY
local rcA, logA = run(string.format(
  "cd %q && env -u DISPLAY -u WAYLAND_DISPLAY %q --headless --rendering-driver vulkan --path godot --agent-op shot --agent-script %q --agent-out %q",
  ROOT, GODOT, o.script, BASE .. "/a"))
-- B) 有显示路径（无 DISPLAY 时引擎自己 re-exec 进 xvfb）
local rcB, logB = run(string.format(
  "cd %q && %q --path godot --agent-op shot --agent-script %q --agent-out %q",
  ROOT, GODOT, o.script, BASE .. "/b"))

local a, b = BASE .. "/a/a.png", BASE .. "/b/a.png"
local ma, mb = digest(a), digest(b)
local got_vulkan = logA:find("Vulkan ", 1, true) ~= nil

if not got_vulkan then
  emit({ ok = true, status = "na", exit_code = 0, note = "offscreen Vulkan 不可用（无 GPU / 无 Vulkan）→ na", rcA = rcA, rcB = rcB }, 0)
end
if rcA ~= 0 or not ma then
  emit({ ok = false, failed_gate = "log", exit_code = 16, rcA = rcA, tail = logA:sub(-400) }, 16)
end
if rcB ~= 0 or not mb then
  emit({ ok = false, failed_gate = "log", exit_code = 16, rcB = rcB, tail = logB:sub(-400) }, 16)
end
local ok = (ma == mb)
emit({
  ok = ok,
  failed_gate = (not ok) and "visual" or nil,
  exit_code = ok and 0 or 18,
  status = ok and "ok" or "fail",
  offscreen_sha = ma, display_sha = mb,
  shot_a = a, shot_b = b,
  note = ok and "offscreen Vulkan 与显示驱动逐字节相同" or "两条路出图不同 → visual",
}, ok and 0 or 18)

-- L2 Godot 渲染层入口：luajit tests/play.lua <script> [outdir] [name]
--   先跑 L0 生成 trace/plan，再跑 Godot 投影落 state/shot。
--   注意：Godot 会把 cwd 切到 --path（godot/），所以 TRACE/PLAN/OUT 一律传绝对路径。
local ROOT = (arg[0]:match("^(.*)tests/play%.lua$") or ""):gsub("/$", "")
if ROOT == "" then ROOT = "." end
local script = arg[1] or error("usage: luajit tests/play.lua <script> [outdir] [name]")
local outdir = arg[2] or "out/play"
local GODOT = os.getenv("ISO_GODOT") or (os.getenv("HOME") .. "/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64")

local function sh(cmd)
  local rc = os.execute(cmd)
  return rc
end

-- 目录落地 + 绝对路径
local p = io.popen(string.format("mkdir -p %q && cd %q && pwd", outdir, outdir))
local OUT = (p:read("*l") or outdir):gsub("%s+$", "")
p:close()

local rc0 = sh(string.format(
  "cd %q && luajit sim/run.lua --script %q --trace-out %q --plan-out %q --out %q",
  ROOT, script, OUT .. "/trace.jsonl", OUT .. "/plan.json", OUT))

local rc = sh(string.format(
  "cd %q && TRACE=%q PLAN=%q OUT=%q %q --path %q --fixed-fps 60 > %q 2>&1",
  ROOT, OUT .. "/trace.jsonl", OUT .. "/plan.json", OUT, GODOT, ROOT .. "/godot", OUT .. "/log.txt"))

-- 回显日志尾（play 的验收看这个）
local f = io.open(OUT .. "/log.txt", "r")
if f then
  local lines = {}
  for line in f:lines() do lines[#lines + 1] = line end
  f:close()
  for i = math.max(1, #lines - 4), #lines do print(lines[i]) end
end
os.exit((rc0 == 0 and rc == 0) and 0 or 1)

-- M6：逐帧录像 + 缩略图网格：luajit tests/movie.lua <script> [outdir] [nthumbs]
local ROOT = (arg[0]:match("^(.*)tests/movie%.lua$") or ""):gsub("/$", "")
if ROOT == "" then ROOT = "." end
local script = arg[1] or error("usage: luajit tests/movie.lua <script> [outdir] [nthumbs]")
local outdir = arg[2] or "out/movie"
local nth = arg[3] or "12"
local GODOT = os.getenv("ISO_GODOT") or (os.getenv("HOME") .. "/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64")

local p = io.popen(string.format("mkdir -p %q && cd %q && pwd", outdir, outdir))
local OUT = (p:read("*l") or outdir):gsub("%s+$", "")
p:close()

os.execute(string.format("rm -f %q", OUT .. "/frame*.png"))
os.execute(string.format(
  "cd %q && luajit sim/run.lua --script %q --trace-out %q --plan-out %q --out %q",
  ROOT, script, OUT .. "/trace.jsonl", OUT .. "/plan.json", OUT))
os.execute(string.format(
  "cd %q && TRACE=%q PLAN=%q OUT=%q %q --path %q --fixed-fps 60 --write-movie %q > %q 2>&1",
  ROOT, OUT .. "/trace.jsonl", OUT .. "/plan.json", OUT, GODOT, ROOT .. "/godot", OUT .. "/frame.png", OUT .. "/log.txt"))

local p2 = io.popen(string.format(
  "cd %q && %q --headless --path %q --script res://tests/thumbs.lua -- %q %q 2>&1",
  ROOT, GODOT, ROOT .. "/godot", OUT, nth))
local out = p2:read("*a") or ""
p2:close()
for line in out:gmatch("[^\n]+") do
  if line:find("THUMBS", 1, true) then print(line) end
end
if not out:find("THUMBS OK", 1, true) then
  print("movie 失败: " .. out:sub(-400))
  os.exit(1)
end
os.exit(0)

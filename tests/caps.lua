-- 能力探针入口（LuaJIT 直调，不用 sh 包装）：跑 godot/tests/caps.lua，把结果汇总成 JSON。
--   luajit tests/caps.lua [--json] [--only 名字子串] [--out DIR]
-- 退出码：0 全部 ok（na 不算失败） / 1 有 fail / 2 用法错误。
-- 需要 DISPLAY（真 Vulkan 视口）：caps.lua 要真取像素，--headless 跑不了。
-- 结果里 na=true 的是「本机缺设备/驱动」而不是引擎不支持（tts 要 speech-dispatcher、midi 要接设备）。
local ROOT = io.popen("pwd"):read("*l")
local GODOT = os.getenv("ISO_GODOT") or (os.getenv("HOME") .. "/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64")

local json_mode, only, outdir = false, nil, nil
local i = 1
while i <= #arg do
  local a = arg[i]
  if a == "--json" then json_mode = true
  elseif a == "--only" then i = i + 1; only = arg[i]
  elseif a == "--out" then i = i + 1; outdir = arg[i]
  else
    io.stderr:write("caps.lua: 未知参数 " .. tostring(a) .. "\n")
    os.exit(2)
  end
  i = i + 1
end

local cmd = string.format(
  "CAPS_ONLY=%s %q --path %q --script res://tests/caps.lua%s 2>&1",
  only or "", GODOT, ROOT .. "/godot", outdir and (" -- " .. string.format("%q", outdir)) or "")
local p = io.popen(cmd, "r")
local out = p:read("*a") or ""
p:close()

local caps_line = out:match("CAPS (%{.*%})\n")
if not caps_line then
  io.stderr:write("caps: godot 没吐出 CAPS 行\n" .. out:sub(-2000) .. "\n")
  os.exit(1)
end

if json_mode then
  print(caps_line)
else
  for line in out:gmatch("[^\n]+") do
    local tag, name, detail = line:match("^(OK  |FAIL|NA  ) (%S+)%s+(.*)$")
    if tag then
      io.write(string.format("%s %-34s %s\n", tag, name, detail))
    end
  end
  local pass, fail, na, total = caps_line:match('"pass":(%d+)'), caps_line:match('"fail":(%d+)'),
    caps_line:match('"na":(%d+)'), caps_line:match('"total":(%d+)')
  io.write(string.format("CAPS pass=%s fail=%s na=%s total=%s\n", pass, fail, na, total))
end

-- godot caps.lua 自己按 fail==0 给退出码；这里再兜一层（--only 时可能没有结果行）
if tonumber(caps_line:match('"fail":(%d+)') or "0") > 0 then os.exit(1) end
os.exit(0)

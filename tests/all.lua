-- tests/all.lua —— 一条命令跑完整个回归链 → 一行 JSON + 固定退出码（2027-01-01）
-- 用法：luajit tests/all.lua [--fast] [--json] [--script "<词表>"] [--name demo2]
--   --fast   只跑毫秒级那几条（lint / lint --selftest / portable / snapshot），不起引擎
-- 为什么：§8 的规矩是「一条命令 → 一行 JSON + 固定退出码」，但回归散在 5 个脚本里，
-- 无人值守时总得记着按顺序敲哪几条。这条把它们串成一次调用，失败时一眼看出**哪一环**。
--
-- 退出码沿用 §8.2 字典，不自创：
--   lint / portable / snapshot 红 → 11（replay：确定性/可移植性破了）
--   selftest 红                  → 17（api：判别器自己坏了，门禁不可信）
--   gate 红                      → gate 自己给的 exit_code（10..18 / 124）
--   全绿                         → 0
package.path = (arg[0]:gsub("[^/]*$", "")) .. "../sim/game/?.lua;" .. package.path
local ROOT = (arg[0]:match("^(.*)tests/all%.lua$") or ""):gsub("/$", "")
if ROOT == "" then ROOT = "." end

local opt = { fast = false, json = false, script = nil, name = "demo2" }
do
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--fast" then opt.fast = true
    elseif a == "--json" then opt.json = true
    elseif a == "--script" then i = i + 1; opt.script = arg[i]
    elseif a == "--name" then i = i + 1; opt.name = arg[i] end
    i = i + 1
  end
end
local SCRIPT = opt.script or "right:60;pick;wait:60;ult;whirl;wait:120;pick;ult;wait:120"

-- 真正拿到退出码：在命令后面追加 "; echo __RC=$?"
local function run_rc(cmd)
  local t0 = os.clock()
  local p = io.popen(cmd .. " 2>&1; echo __RC=$?", "r")
  local out = p:read("*a") or ""
  p:close()
  local rc = tonumber(out:match("__RC=(%-?%d+)%s*$")) or 99
  out = out:gsub("__RC=%-?%d+%s*$", "")
  return rc, out, os.clock() - t0
end

local stages = {}
local failed, failed_rc = nil, 0
local function stage(name, cmd, rc_if_fail, tail_lines)
  if failed then
    stages[#stages + 1] = { name = name, status = "skipped" }
    return
  end
  local rc, out = run_rc(cmd)
  local ok = (rc == 0)
  local tail = {}
  if not ok then
    local n = tail_lines or 4
    local lines = {}
    for line in out:gmatch("[^\n]+") do lines[#lines + 1] = line end
    for i = math.max(1, #lines - n + 1), #lines do tail[#tail + 1] = lines[i] end
  end
  stages[#stages + 1] = {
    name = name, status = ok and "ok" or "fail", rc = rc,
    tail = (not ok) and table.concat(tail, " | ") or nil,
  }
  if not ok then
    failed = name
    failed_rc = rc_if_fail or rc
  end
end

stage("lint", "cd " .. string.format("%q", ROOT) .. " && luajit tests/lint.lua", 11)
stage("lint_selftest", "cd " .. string.format("%q", ROOT) .. " && luajit tests/lint.lua --selftest", 17)
stage("portable", "cd " .. string.format("%q", ROOT) .. " && luajit tests/portable.lua", 11)
stage("snapshot", "cd " .. string.format("%q", ROOT) .. " && luajit tests/snapshot.lua", 11)
if not opt.fast then
  stage("selftest", "cd " .. string.format("%q", ROOT) .. " && luajit tests/selftest.lua", 17)
  stage("offscreen", "cd " .. string.format("%q", ROOT) .. " && luajit tests/offscreen.lua", 18)
  stage("world", "cd " .. string.format("%q", ROOT) .. " && luajit tests/world.lua", 18)
  stage("worldstream", "cd " .. string.format("%q", ROOT) .. " && luajit tests/worldstream.lua", 18)
  stage("world3d", "cd " .. string.format("%q", ROOT) .. " && luajit tests/world3d.lua", 18)
  stage("gate", string.format("cd %q && luajit tests/gate.lua --script %q --name %q",
    ROOT, SCRIPT, opt.name), nil)
end

local ok = (failed == nil)
local parts = {}
for _, s in ipairs(stages) do
  if s.status == "skipped" then parts[#parts + 1] = s.name .. ":skipped"
  elseif s.status == "ok" then parts[#parts + 1] = s.name .. ":ok"
  else parts[#parts + 1] = s.name .. ":FAIL(rc=" .. tostring(s.rc) .. ")" end
end
local res = {
  ok = ok,
  failed_stage = failed,
  exit_code = ok and 0 or failed_rc,
  mode = opt.fast and "fast" or "full",
  stages = stages,
  summary = table.concat(parts, " "),
}
-- 打印一行 JSON（gate/selftest 自己的输出不往 stdout 喷，只进 stages.tail）
local json = require("json")
print(json.encode(res))
os.exit(res.exit_code)

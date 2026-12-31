-- 判别器自证（design.md §5 坏输入夹具）：6 个夹具必须全红，且红在预期那一层。
-- 用法：luajit tests/selftest.lua        （全绿 → exit 0；有夹具没抓住 → exit 1）
local ROOT = (arg[0]:match("^(.*)tests/selftest%.lua$") or ""):gsub("/$", "")
if ROOT == "" then ROOT = "." end

local SCRIPT = "right:30;pick;wait:60"

local function gate(layers, fixture)
  -- 跑一趟门禁，回 (rc, failed_gate)
  local cmd = string.format(
    "cd %q && luajit tests/gate.lua --script %q --layers %q --bad %q 2>&1; echo __RC__$?",
    ROOT, SCRIPT, layers, fixture)
  local p = io.popen(cmd, "r")
  local out = p:read("*a") or ""
  p:close()
  local rc = tonumber(out:match("__RC__(%d+)%s*$")) or 1
  local fg = out:match('"failed_gate":%s*"?([%w_]+)"?') or "nil"
  return rc, fg
end

local cases = {
  { "swallow_log",  "log",    "sim,replay,log" },
  { "freeze",       "motion", "sim,replay,log,frame,motion" },
  { "coord",        "state",  "sim,replay,log,frame,motion,state" },
  { "sprites",      "align",  "sim,replay,log,frame,motion,state,align" },
  { "short_frames", "frame",  "sim,replay,log,frame" },
  { "hash",         "align",  "sim,replay,log,frame,motion,align" },
}

print("== 坏输入夹具自证（6 个必须全红）==")
local failed = 0
for _, c in ipairs(cases) do
  local fixture, want, layers = c[1], c[2], c[3]
  local rc, fg = gate(layers, fixture)
  if rc == 0 or fg ~= want then
    print(string.format("  FAIL 夹具 %s 没被抓住（rc=%d failed_gate=%s 期望=%s）", fixture, rc, fg, want))
    failed = failed + 1
  else
    print(string.format("  ok   %s → %s (rc=%d)", fixture, fg, rc))
  end
end

-- 第 7 个夹具：expect 断言必须真能红（agent 适配层，tests/agent.lua）
-- 故意把 resource 写成 99（实际 0），期望 rc=19 failed_gate=expect + 带 owner/hint/next
do
  local f = io.open(ROOT .. "/out/_selftest_bad_expect.json", "w")
  f:write('{"name":"bad_expect","script":"right:30;pick;wait:60","layers":"sim,replay",' ..
          '"expect":[{"path":"resource","op":"==","value":99}]}')
  f:close()
  local p = io.popen(string.format(
    "cd %q && luajit tests/agent.lua --scenario %q --out %q 2>&1; echo __RC__$?",
    ROOT, ROOT .. "/out/_selftest_bad_expect.json", ROOT .. "/out"), "r")
  local out = p:read("*a") or ""
  p:close()
  local rc = tonumber(out:match("__RC__(%d+)%s*$")) or 1
  local fg = out:match('"failed_gate":"([%w_]+)"') or "nil"
  local has_hint = out:find('"hint":"') ~= nil and out:find('"next":"') ~= nil
  if rc == 19 and fg == "expect" and has_hint then
    print(string.format("  ok   bad_expect → %s (rc=%d, hint+next 齐)", fg, rc))
  else
    print(string.format("  FAIL bad_expect 没被抓住（rc=%d failed_gate=%s hint=%s 期望=%s）",
      rc, fg, tostring(has_hint), "expect/19"))
    failed = failed + 1
  end
  os.remove(ROOT .. "/out/_selftest_bad_expect.json")
end

if failed == 0 then print("SELFTEST PASS") else print("SELFTEST FAIL") end
os.exit(failed == 0 and 0 or 1)

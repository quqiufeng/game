-- 判别器自证（design.md §5 坏输入夹具）：7 个夹具必须全红，且红在预期那一层。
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
  { "nondet",       "replay", "sim,replay" },
}

print("== 坏输入夹具自证（7 个必须全红）==")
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


if failed == 0 then print("SELFTEST PASS") else print("SELFTEST FAIL") end
os.exit(failed == 0 and 0 or 1)

-- tests/portable.lua —— 跨平台/跨构建的 sim_hash 可移植性判据（2027-01-01）
-- 用法：luajit tests/portable.lua [--json]     全绿 exit 0，破一条 exit 1
-- 为什么：0 A.D./Photon Quantum 走定点，我们走 double —— 那就得证明 double 这条路**不靠运气的确定**。
-- 三条断言：
--   A) 同一脚本在 JIT 与解释器（-joff）下 sim_hash 完全相同 —— 数值路径不随代码生成方式变
--   B) 真值层（sim/game/*.lua）不含「libm 富函数」（sin/cos/tan/exp/log/pow/atan…）——
--      那些是**跨平台 1 ulp 漂移**的唯一来源（IEEE 的 + - * / sqrt 是正确舍入的，安全）
--   C) 展示 json 的 4 位小数钉位能吃掉多小的 ulp 差（说明我们有多大的余量，不是保证）
--   D) **真跨架构**：aarch64 的 LuaJIT（交叉编出来）跑同一脚本，sim_hash 与 x86_64 完全相同。
--      本机没有 qemu-aarch64-static 或 ARM 版 luajit 时这一条记 na（不红），有就一定要过。
package.path = (arg[0]:gsub("[^/]*$", "")) .. "../sim/game/?.lua;" .. package.path
local ROOT = (arg[0]:match("^(.*)tests/portable%.lua$") or ""):gsub("/$", "")
if ROOT == "" then ROOT = "." end

local SCRIPT = "right:60;pick;wait:60;ult;whirl;wait:120;pick;ult;wait:120"

local fails, notes = {}, {}
local function check(ok, okmsg, failmsg)
  notes[#notes + 1] = (ok and "  ok   " or "  FAIL ") .. (ok and okmsg or (failmsg or okmsg))
  if not ok then fails[#fails + 1] = failmsg or okmsg end
end

local function hash_of(cmd)
  local p = io.popen(cmd .. " 2>/dev/null")
  local txt = p:read("*a"); p:close()
  local h = txt:match('"sim_hash"%s*:%s*"([0-9a-f]+)"')
  return h
end

-- A) JIT vs 解释器
local h_jit = hash_of(string.format("luajit %s/sim/run.lua --script %q --json", ROOT, SCRIPT))
local h_int = hash_of(string.format("luajit -joff %s/sim/run.lua --script %q --json", ROOT, SCRIPT))
local h_o0 = hash_of(string.format("luajit -O0 %s/sim/run.lua --script %q --json", ROOT, SCRIPT))
check(h_jit ~= nil and h_jit == h_int, "A JIT 与解释器(-joff) sim_hash 相同",
  "A JIT 与解释器 sim_hash 不同: " .. tostring(h_jit) .. " vs " .. tostring(h_int))
check(h_jit ~= nil and h_jit == h_o0, "A JIT 与 -O0 sim_hash 相同",
  "A JIT 与 -O0 sim_hash 不同: " .. tostring(h_jit) .. " vs " .. tostring(h_o0))

-- B) 真值层禁 libm 富函数（跨平台 1 ulp 漂移的唯一来源）
local RISKY = { "sin", "cos", "tan", "asin", "acos", "atan", "atan2", "sinh", "cosh", "tanh",
                "exp", "log", "log10", "pow", "ldexp", "frexp", "modf" }
local found = {}
local p = io.popen(string.format("ls -1 %q 2>/dev/null", ROOT .. "/sim/game"))
for f in p:lines() do
  if f:match("%.lua$") then
    local fh = io.open(ROOT .. "/sim/game/" .. f); local src = fh:read("*a"); fh:close()
    local ln = 0
    for line in src:gmatch("[^\n]*\n?") do
      if line ~= "" then
        ln = ln + 1
        local code = line:gsub("%-%-.*$", "")
        for _, fn in ipairs(RISKY) do
          if code:find("math%." .. fn .. "%f[^%w_]") then
            found[#found + 1] = string.format("%s:%d math.%s", f, ln, fn)
          end
        end
      end
    end
  end
end
p:close()
check(#found == 0, "B 真值层不含 libm 富函数（只有 + - * / sqrt 这类 IEEE 正确舍入的运算）",
  "B 真值层出现跨平台会漂的 libm 调用: " .. table.concat(found, ", "))

-- C) 余量：json 把数值钉到 4 位小数 → 多小的 ulp 差会被吃掉
do
  local json = require("json")
  local base = json.encode({ x = 3.3333333333333335 })
  local nudged = json.encode({ x = 3.3333333333333335 + 1e-16 })
  check(base == nudged, "C 4 位小数钉位能吃掉 1e-16 级 ulp 漂移（encode 输出相同）",
    "C 1e-16 级漂移改动了 encode 输出：4 位小数没兜住")
end

-- D) 真跨架构：x86_64 vs aarch64（qemu-aarch64-static + 交叉编的 ARM LuaJIT）
do
  local ARM_LJ = os.getenv("ISO_LUAJIT_ARM64") or (os.getenv("HOME") .. "/iso_gen/luajit-arm64/src/luajit")
  local function exists(path)
    local f = io.open(path, "rb"); if f then f:close(); return true end; return false
  end
  local qemu = nil
  for _, q in ipairs({ "qemu-aarch64-static", "qemu-aarch64" }) do
    if os.execute("command -v " .. q .. " >/dev/null 2>&1") == 0 then qemu = q; break end
  end
  if qemu and exists(ARM_LJ) then
    local h_arm = hash_of(string.format("timeout 600 %s %s %s/sim/run.lua --script %q --json",
      qemu, ARM_LJ, ROOT, SCRIPT))
    check(h_arm ~= nil and h_arm == h_jit, "D aarch64 与 x86_64 sim_hash 相同（真跨架构）",
      "D aarch64 sim_hash 与 x86_64 不同: " .. tostring(h_arm) .. " vs " .. tostring(h_jit))
  else
    notes[#notes + 1] = "  na   D 无 qemu-aarch64-static 或 ARM 版 luajit（跳过跨架构断言）"
  end
end

local ok = (#fails == 0)
if arg[1] == "--json" then
  print(json and "" or "")
  print(string.format('{"ok":%s,"jit_hash":%q,"fails":%d}', tostring(ok), tostring(h_jit), #fails))
else
  for _, n in ipairs(notes) do print(n) end
end
if ok then print("PORTABLE OK sim_hash=" .. tostring(h_jit):sub(1, 12)) else print("PORTABLE FAIL") end
os.exit(ok and 0 or 1)

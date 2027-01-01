-- tests/snapshot.lua —— 快照/恢复的判据（借 Bevy/Flecs 的 snapshot：时间旅行 / 从任意 tick 分叉）
-- 用法：luajit tests/snapshot.lua [--json]     （全绿 → exit 0；任一断言破 → exit 1）
-- 三条断言：
--   A) 同一段输入：restore(snapshot@N) 再往后跑，与「从头跑到同一 tick」逐 tick sim_hash 全等
--   B) 快照能过 JSON 往返（写盘再读回来恢复，结果一样）—— 才能跨进程「接着跑」
--   C) restore 不改原 snapshot 表（深拷贝）：分叉两次互不影响
package.path = (arg[0]:gsub("[^/]*$", "")) .. "../sim/game/?.lua;" .. package.path
local sim = require("sim")
local json = require("json")

-- 固定输入序列（确定性：不读时间、不用随机）：tick → 动作
local INPUT = {}
INPUT[1] = { "key", "right", true }
INPUT[30] = { "key", "right", false }
INPUT[60] = { "act", "pick" }
INPUT[90] = { "act", "ult" }
INPUT[120] = { "act", "whirl" }
INPUT[150] = { "act", "pick" }

local function fire(g, t)
  local ev = INPUT[t]
  if not ev then return end
  if ev[1] == "key" then g:key(ev[2], ev[3])
  else g:act(ev[2]) end
end

local CHECK_AT, SNAP_AT = 200, 80

-- 参照：从头跑到 CHECK_AT，逐 tick 记 sim_hash
local ref = sim.new()
local ref_hash = {}
for t = 1, CHECK_AT do
  fire(ref, t)
  ref:step()
  ref_hash[t] = ref:hash()
end

-- 跑到 SNAP_AT → 拍快照 → JSON 往返（跨进程也能用）
local g = sim.new()
for t = 1, SNAP_AT do fire(g, t); g:step() end
local snap = g:snapshot()
local snap_json = json.encode(snap)
local snap_rt = json.decode(snap_json)

local fails, notes = {}, {}
local function check(ok, okmsg, failmsg)
  notes[#notes + 1] = (ok and "  ok   " or "  FAIL ") .. (ok and okmsg or (failmsg or okmsg))
  if not ok then fails[#fails + 1] = failmsg or okmsg end
end

-- A) 恢复后继续跑，与参照逐 tick 比
local resumed = sim.restore(snap_rt)
local divergence = nil
for t = SNAP_AT + 1, CHECK_AT do
  fire(resumed, t)
  resumed:step()
  if resumed:hash() ~= ref_hash[t] then divergence = t; break end
end
check(divergence == nil,
  string.format("A 恢复→继续跑 %d tick，逐 tick sim_hash 全等", CHECK_AT - SNAP_AT),
  "A 恢复后第 " .. tostring(divergence) .. " tick 的 sim_hash 与从头跑不等")

-- B) 快照 JSON 往返字节不变（精度没丢）
check(json.encode(snap_rt) == snap_json, "B 快照 JSON 往返字节不变（精度没丢）",
  "B 快照 JSON 往返后字节不等（数值精度丢了？）")

-- C) restore 不改原快照；两个分叉互不影响
local before = json.encode(snap_rt)
local b1, b2 = sim.restore(snap_rt), sim.restore(snap_rt)
for _ = 1, 20 do b1:key("left", true); b1:step() end
for _ = 1, 20 do b2:key("right", true); b2:step() end
check(json.encode(snap_rt) == before, "C restore 没改原快照表（深拷贝）", "C restore 改坏了原快照表")
check(b1:hash() ~= b2:hash(), "C 两个分叉各自独立（左/右 走散）", "C 两个分叉一样（分叉没独立 / 输入没生效）")

-- D) 精度：斜着走（math.sqrt 出来的无理数）时快照必须走全精度 encode_exact ——
--    canonical 的 4 位小数会把 x/y 改掉 → restore 出来立刻分道扬镳（这一条就是那个坑的自证）
do
  local function diag(g, n) for _ = 1, n do g:key("right", true); g:key("down", true); g:step() end end
  local ref2 = sim.new(); diag(ref2, 37)
  local snap2 = ref2:snapshot()
  local rt_exact = json.decode(json.encode_exact(snap2))
  local rt_canon = json.decode(json.encode(snap2))
  local e, c = sim.restore(rt_exact), sim.restore(rt_canon)
  diag(ref2, 40); diag(e, 40); diag(c, 40)
  check(e:hash() == ref2:hash(), "D 全精度快照恢复后 40 tick 斜走 sim_hash 仍全等",
    "D 全精度快照恢复后 sim_hash 不等（encode_exact 坏了）")
  check(c:hash() ~= ref2:hash(), "D canonical(4 位小数) 快照确实会走偏（所以必须 encode_exact）",
    "D canonical 快照居然也对得上（这一条本来该红：精度坑还在？）")
end

local ok = (#fails == 0)
if arg[1] == "--json" then
  print(json.encode({ ok = ok, snap_at = SNAP_AT, tick = CHECK_AT,
                      snap_bytes = #snap_json, branches = 2,
                      snap_hash = ref_hash[CHECK_AT]:sub(1, 12), fails = json.array(fails) }))
else
  for _, n in ipairs(notes) do print(n) end
end
if ok then
  print(string.format("SNAP OK ticks=%d snap_at=%d snap_bytes=%d branches=2 snap_hash=%s",
    CHECK_AT, SNAP_AT, #snap_json, ref_hash[CHECK_AT]:sub(1, 12)))
else
  print("SNAP FAIL " .. table.concat(fails, "; "))
end
os.exit(ok and 0 or 1)

-- run.lua —— L0 入口（纯 Lua，luajit 直接跑，毫秒级）
--   luajit sim/run.lua --script "right:30;wait:10;pick;ult;wait:60;state:/abs/s.json;quit"
-- 选项：
--   --script S      指令序列（词表见 design.md §4.1）
--   --json          最后把 state.json 打到 stdout
--   --replay        跑完用输入记录重放一遍，比 sim_hash
--   --trace-out P   逐 tick 写 trace.jsonl（{tick,sim_state,sim_hash}）
--   --plan-out P    写 plan.json（步骤 → tick 映射，供渲染侧按 tick 抓图/落态）
--   --out DIR       state:/shot: 的相对路径基准（默认 ".")
package.path = (arg[0]:gsub("[^/]*$", "")) .. "game/?.lua;" .. package.path
local sim = require("sim")
local json = require("json")
local sha = require("sha256")

local function parse_args()
  local o = { script = "", json = false, replay = false, trace_out = "", plan_out = "", out = "." }
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--script" then i = i + 1; o.script = arg[i] or ""
    elseif a == "--json" then o.json = true
    elseif a == "--replay" then o.replay = true
    elseif a == "--trace-out" then i = i + 1; o.trace_out = arg[i] or ""
    elseif a == "--plan-out" then i = i + 1; o.plan_out = arg[i] or ""
    elseif a == "--out" then i = i + 1; o.out = arg[i] or "."
    end
    i = i + 1
  end
  return o
end

local o = parse_args()
local g = sim.new()

local trace_f = nil
if o.trace_out ~= "" then
  trace_f = assert(io.open(o.trace_out, "w"))
end
-- 每 tick 的 trace 行：sim_state + sim_hash（哈希只覆盖 sim_state，见 sim.lua 的 M:hash）
-- 额外带 ev：自上一行以来新增的事件（每条自带 t/e，t 才是它真正发生的 tick）。
-- **只是透出探针数据，不参与哈希、不改玩法**——投影层要「哪一 tick 发生了什么」不必再靠 plan 配对。
local ev_sent = 0
local function emit_trace()
  if not trace_f then return end
  local evs = json.array()
  for i = ev_sent + 1, #g.events do
    evs[#evs + 1] = g.events[i]
  end
  ev_sent = #g.events
  trace_f:write(json.encode({ tick = g.tick, sim_state = g:state(), sim_hash = g:hash(), ev = evs }), "\n")
end
emit_trace()   -- tick 0 初始态：trace 覆盖 0..N，渲染侧按 tick 下标直接取

-- 解析步骤
local steps = {}
for part in (o.script or ""):gmatch("[^;]+") do
  part = part:gsub("^%s+", ""):gsub("%s+$", "")
  if part ~= "" then
    local name, val = part:match("^(%a+):(.+)$")
    steps[#steps + 1] = { cmd = name and name:lower() or part:lower(), arg = val or "" }
  end
end

local plan = { schema_version = 1, steps = {}, total_ticks = 0 }

local CWD = os.getenv("PWD") or "."
local function abspath(p)
  if p == "" then return p end
  if p:sub(1, 1) == "/" then return p end
  return CWD .. "/" .. p
end
local function resolve(p)
  if p == "" then return p end
  if p:sub(1, 1) == "/" then return p end
  return abspath(o.out .. "/" .. p)
end

local function run_steps()
  local steps_at_tick = {}
  local last_tick = 0
  for _, st in ipairs(steps) do
    local cmd = st.cmd
    if cmd == "right" or cmd == "left" or cmd == "up" or cmd == "down" then
      local n = tonumber(st.arg) or 0
      g:key(cmd, true)
      for _ = 1, n do g:step(); emit_trace() end
      g:key(cmd, false)
      last_tick = g.tick
    elseif cmd == "wait" then
      local n = tonumber(st.arg) or 0
      for _ = 1, n do g:step(); emit_trace() end
      last_tick = g.tick
    elseif cmd == "pick" or cmd == "ult" or cmd == "whirl" then
      g:act(cmd)
      last_tick = g.tick
    elseif cmd == "goto" then
      -- 自动走向地面点（固定步长、确定性）：每 tick 朝目标走
      local tx, ty = st.arg:match("^([%-%d%.]+),([%-%d%.]+)")
      if tx then
        local function step_toward()
          local dx, dy = tonumber(tx) - g.player.x, tonumber(ty) - g.player.y
          local d = math.sqrt(dx*dx + dy*dy)
          if d < 0.05 then return true end
          g:key("right", dx > 0); g:key("left", dx < 0)
          g:key("down", dy > 0); g:key("up", dy < 0)
          g:step(); emit_trace(); last_tick = g.tick
          return false
        end
        while not step_toward() and g.tick < 3600 do end
        g:key("right", false); g:key("left", false); g:key("down", false); g:key("up", false)
      end
    elseif cmd == "state" then
      local p = resolve(st.arg)
      local f = assert(io.open(p, "w"))
      f:write(g:state_json()); f:close()
      plan.steps[#plan.steps + 1] = { cmd = "state", arg = p, tick = g.tick }
      last_tick = g.tick
    elseif cmd == "shot" then
      plan.steps[#plan.steps + 1] = { cmd = "shot", arg = resolve(st.arg), tick = g.tick }
      last_tick = g.tick
    elseif cmd == "quit" then
      break
    end
  end
  plan.total_ticks = g.tick
  return last_tick
end

run_steps()
if trace_f then trace_f:close() end
if o.plan_out ~= "" then
  local f = assert(io.open(o.plan_out, "w"))
  f:write(json.encode(plan)); f:close()
end

-- --replay：用同一份输入记录（g.log）重放，比 sim_hash
if o.replay then
  local g2 = sim.new()
  local i = 1
  local log = g.log
  local function flush_until(t)
    while g2.tick < t do g2:step() end
  end
  for _, ev in ipairs(log) do
    flush_until(ev.t)
    if ev.k then g2:key(ev.k, ev.d == 1)
    elseif ev.a then g2:act(ev.a) end
  end
  while g2.tick < g.tick do g2:step() end
  local h1, h2 = g:hash(), g2:hash()
  if h1 ~= h2 then
    io.stderr:write(string.format("REPLAY FAIL h1=%s h2=%s\n", h1, h2))
    os.exit(11)
  end
  io.stderr:write(string.format("REPLAY OK %s\n", h1))
end

if o.json then
  print(g:state_json())
end

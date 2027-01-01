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
  local o = { script = "", json = false, replay = false, trace_out = "", plan_out = "", out = ".",
              snap_out = "", from_snap = "", text = false, text_every = 0 }
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--script" then i = i + 1; o.script = arg[i] or ""
    elseif a == "--json" then o.json = true
    elseif a == "--replay" then o.replay = true
    elseif a == "--trace-out" then i = i + 1; o.trace_out = arg[i] or ""
    elseif a == "--plan-out" then i = i + 1; o.plan_out = arg[i] or ""
    elseif a == "--out" then i = i + 1; o.out = arg[i] or "."
    elseif a == "--snap-out" then i = i + 1; o.snap_out = arg[i] or ""
    elseif a == "--from-snap" then i = i + 1; o.from_snap = arg[i] or ""
    elseif a == "--text" then o.text = true
    elseif a == "--text-every" then i = i + 1; o.text_every = tonumber(arg[i]) or 0
    end
    i = i + 1
  end
  return o
end

local o = parse_args()
-- --from-snap：从快照接着跑（不从头重放；tick 从快照那一刻继续）
local g
if o.from_snap ~= "" then
  local f = assert(io.open(o.from_snap, "r"), "打不开快照: " .. o.from_snap)
  local txt = f:read("*a"); f:close()
  g = sim.restore(json.decode(txt))
else
  g = sim.new()
end

local trace_f = nil
if o.trace_out ~= "" then
  trace_f = assert(io.open(o.trace_out, "w"))
end
-- 每 tick 的 trace 行：sim_state + sim_hash（哈希只覆盖 sim_state，见 sim.lua 的 M:hash）
-- 额外带 ev：自上一行以来新增的事件（每条自带 t/e，t 才是它真正发生的 tick）。
-- **只是透出探针数据，不参与哈希、不改玩法**——投影层要「哪一 tick 发生了什么」不必再靠 plan 配对。
-- --replay 时逐 tick 留校验和（lockstep 的每回合 checksum：0 A.D./Spring 的做法）→
-- 重放不再只比末态哈希，而是每 tick 比一次，红了能说「第几个 tick、哪个字段」分歧。
-- **便宜**：FNV-1a 32bit 直接读数（不建表、不 encode、不 sha256）——全量 state+sha 每 tick 一次
-- 实测把 2000 tick 的 --replay 从 3.5ms 拖到 318ms（90×），这里只要 ~20ms。
local bit = require("bit")
local tick_csum
if o.replay then tick_csum = {} end
local function csum(g)
  local h = 2166136261
  local function mi(v) h = bit.tobit(bit.bxor(h, bit.tobit(v)) * 16777619) end
  local function mf(x) mi(math.floor(x * 4096 + 0.5)) end
  mi(g.tick); mi(g.player.hp); mf(g.player.x); mf(g.player.y)
  mi(g.resource); mi(g.wave); mi(g.bases.left); mi(g.bases.right)
  mi(g.selected == json.null and -1 or g.selected)
  mi(#g.units)
  for i = 1, #g.units do
    local u = g.units[i]
    mi(u.id); mf(u.x); mf(u.y); mi(u.hp); mi(u.lane)
  end
  mi(g.over and 1 or 0)
  return h
end
local function snap_tick()
  if not tick_csum then return end
  tick_csum[g.tick + 1] = csum(g)      -- tick 0 存 index 1，顺序与 tick 一一对应
end

local ev_sent = 0
local draw_text   -- 定义在后面（world-as-text），先声明
local function maybe_text()
  if o.text_every > 0 and g.tick % o.text_every == 0 then draw_text() end
end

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
snap_tick()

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

-- ---------- world-as-text（借 Shards/Artificer：agent 直接读世界，不必解 JSON） ----------
local C = require("config")
draw_text = function(tag)
  local rows, cols = C.ROWS, C.COLS
  local grid = {}
  for r = 0, rows - 1 do
    local line = {}
    for c = 0, cols - 1 do line[c + 1] = "." end
    grid[r + 1] = line
  end
  local function put(x, y, ch)
    local c, r = math.floor(x) + 1, math.floor(y) + 1
    if r >= 1 and r <= rows and c >= 1 and c <= cols then grid[r][c] = ch end
  end
  for _, u in ipairs(g.units) do
    put(u.x, u.y, u.hp >= u.max and "e" or (u.hp * 2 <= u.max and "x" or "E"))
  end
  put(g.player.x, g.player.y, "@")
  if g.selected ~= json.null and g.selected ~= nil then
    for _, u in ipairs(g.units) do if u.id == g.selected then put(u.x, u.y, "*") end end
  end
  local out = {}
  out[#out + 1] = string.format("-- tick %d%s -- hp=%d res=%d wave=%d base(L/R)=%d/%d units=%d%s%s",
    g.tick, tag and (" [" .. tag .. "]") or "", g.player.hp, g.resource, g.wave,
    g.bases.left, g.bases.right, #g.units,
    g.over and " OVER winner=" or "", g.over and tostring(g.winner) or "")
  for r = 1, rows do out[#out + 1] = "|" .. table.concat(grid[r]) .. "|" end
  out[#out + 1] = " @=player *=selected e=full E=hurt x=near-death .=empty   (列 0.." .. (cols - 1) ..
    " 从左到右, 行 0.." .. (rows - 1) .. " 从上到下)"
  print(table.concat(out, "\n"))
end

local function run_steps()
  local steps_at_tick = {}
  local last_tick = 0
  for _, st in ipairs(steps) do
    local cmd = st.cmd
    if cmd == "right" or cmd == "left" or cmd == "up" or cmd == "down" then
      local n = tonumber(st.arg) or 0
      g:key(cmd, true)
      for _ = 1, n do g:step(); emit_trace(); snap_tick(); maybe_text() end
      g:key(cmd, false)
      last_tick = g.tick
    elseif cmd == "wait" then
      local n = tonumber(st.arg) or 0
      for _ = 1, n do g:step(); emit_trace(); snap_tick(); maybe_text() end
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
          g:step(); emit_trace(); snap_tick(); maybe_text(); last_tick = g.tick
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
-- --snap-out：跑完拍快照（整局状态，纯 JSON）→ 之后可用 --from-snap 从这个 tick 分叉，不必从头重跑
if o.snap_out ~= "" then
  local f = assert(io.open(o.snap_out, "w"))
  f:write(json.encode_exact(g:snapshot())); f:close()   -- 全精度：canonical 的 4 位小数会把 x/y 改掉
end
if o.plan_out ~= "" then
  local f = assert(io.open(o.plan_out, "w"))
  f:write(json.encode(plan)); f:close()
end

-- --replay：用同一份输入记录（g.log）重放；**逐 tick 比校验和**（lockstep 的每回合 checksum）→
-- 分歧能指到「第几个 tick、哪个字段」，不再只有一句末态 h1~=h2。
local function first_diff(a, b, path)
  path = path or ""
  if type(a) ~= type(b) then return path ~= "" and path or "(type)" end
  if type(a) ~= "table" then
    if a ~= b then return path ~= "" and path or "(root)" end
    return nil
  end
  local keys, seen = {}, {}
  for k in pairs(a) do keys[#keys + 1] = k; seen[k] = true end
  for k in pairs(b) do if not seen[k] then keys[#keys + 1] = k end end
  table.sort(keys, function(x, y) return tostring(x) < tostring(y) end)
  for _, k in ipairs(keys) do
    local sub
    if type(k) == "number" then sub = path .. "[" .. k .. "]"
    elseif path == "" then sub = tostring(k)
    else sub = path .. "." .. tostring(k) end
    local d = first_diff(a[k], b[k], sub)
    if d then return d end
  end
  return nil
end

if o.replay then
  local g2 = sim.new()
  local log = g.log
  -- 坏输入夹具：SIM_BAD_REPLAY=1 把第一条按键记录的 d 翻一下（模拟「输入日志记错/丢了」）
  if os.getenv("SIM_BAD_REPLAY") == "1" then
    local copy = {}
    for i, ev in ipairs(log) do
      local e = { t = ev.t, k = ev.k, a = ev.a, d = ev.d }
      if i == 1 and e.k then e.d = (e.d == 1) and 0 or 1 end
      copy[i] = e
    end
    log = copy
  end
  local diverged = false
  local function check_tick()
    local idx = g2.tick + 1
    if tick_csum[idx] == nil then return end   -- 主 run 没走到这个 tick（提前 quit）
    local c2 = csum(g2)
    if c2 ~= tick_csum[idx] then
      -- 只在失败路径上重建「正确那一路」到该 tick，逐字段 diff 拿可归因的 field
      local g3 = sim.new()
      for _, ev in ipairs(g.log) do
        while g3.tick < ev.t do g3:step() end
        if g3.tick > g2.tick then break end
        if ev.t > g2.tick then break end
        if ev.k then g3:key(ev.k, ev.d == 1)
        elseif ev.a then g3:act(ev.a) end
      end
      while g3.tick < g2.tick do g3:step() end
      local st3, st2 = g3:state(), g2:state()
      local where = first_diff(st3, st2) or "?"
      io.stderr:write(string.format(
        "REPLAY FAIL tick=%d field=%s csum1=%d csum2=%d h1=%s h2=%s\n",
        g2.tick, where, tick_csum[idx], c2,
        sha.sha256(json.encode(st3)), sha.sha256(json.encode(st2))))
      diverged = true
      os.exit(11)
    end
  end
  for _, ev in ipairs(log) do
    while g2.tick < ev.t do g2:step(); check_tick() end
    if ev.k then g2:key(ev.k, ev.d == 1)
    elseif ev.a then g2:act(ev.a) end
  end
  while g2.tick < g.tick do g2:step(); check_tick() end
  if not diverged then
    io.stderr:write(string.format("REPLAY OK ticks=%d h=%s\n", g.tick, g:hash()))
  end
end

if o.text and o.text_every == 0 then draw_text("final") end
if o.json then
  print(g:state_json())
end

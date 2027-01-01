-- sim.lua —— L0 纯 Lua 游戏仿真（确定性、headless、可回放）。引擎无关：只用表和算术。
-- 用法：
--   package.path = "sim/game/?.lua;" .. package.path
--   local sim = require("sim")
--   local g = sim.new()
--   g:key("right", true); for i=1,60 do g:step() end; g:key("right", false)
--   print(g:state_json())
local C = require("config")
local json = require("json")
local sha = require("sha256")

local NULL = json.null
local M = {}

local function clamp(v, lo, hi)
  if v < lo then return lo elseif v > hi then return hi end
  return v
end

function M.new(opts)
  opts = opts or {}
  return setmetatable({
    tick = 0,
    keys = {},                                 -- 持续按键
    player = { x = C.COLS / 2, y = C.ROWS / 2, r = C.PLAYER_R, hp = C.PLAYER_HP },
    units = {},                                -- 敌人
    nid = 0,
    resource = 0,
    wave = 0,
    over = false,
    winner = NULL,
    selected = NULL,
    bases = { left = C.BASE_HP, right = C.BASE_HP },
    ult_cd = 0,
    whirl_cd = 0,
    events = {},                               -- 事件时间线（供门禁 4 事件窗口）
    log = {},                                  -- 输入记录（回放）
  }, { __index = M })
end

-- ---------- 输入 ----------
function M:key(dir, down)
  self.keys[dir] = down and true or nil
  self.log[#self.log + 1] = { t = self.tick, k = dir, d = down and 1 or 0 }
end

function M:act(name)
  self.log[#self.log + 1] = { t = self.tick, a = name }
  if name == "pick" then
    -- 选最近的 unit（同距取 id 小者，确定性）
    local best, bd = nil, math.huge
    for _, u in ipairs(self.units) do
      local dx, dy = u.x - self.player.x, u.y - self.player.y
      local d = dx * dx + dy * dy
      if d < bd or (d == bd and best and u.id < best.id) then best, bd = u, d end
    end
    self.selected = best and best.id or NULL
    self.events[#self.events + 1] = { t = self.tick, e = "pick", id = best and best.id or -1 }
  elseif name == "ult" then
    if self.ult_cd <= 0 and not self.over then
      self.ult_cd = C.ULT_CD
      self.events[#self.events + 1] = { t = self.tick, e = "ult" }
      self:_aoe(C.ULT_R, C.ULT_DMG)
    end
  elseif name == "whirl" then
    if self.whirl_cd <= 0 and not self.over then
      self.whirl_cd = C.WHIRL_CD
      self.events[#self.events + 1] = { t = self.tick, e = "whirl" }
      self:_aoe(C.WHIRL_R, C.WHIRL_DMG)
    end
  end
end

function M:_aoe(r, dmg)
  local keep = {}
  for _, u in ipairs(self.units) do
    local dx, dy = u.x - self.player.x, u.y - self.player.y
    if dx * dx + dy * dy <= r * r then
      u.hp = u.hp - dmg
      if u.hp <= 0 then
        self.resource = self.resource + C.KILL_RES
        self.events[#self.events + 1] = { t = self.tick, e = "kill", id = u.id }
        if self.selected ~= NULL and self.selected == u.id then self.selected = NULL end
      else
        keep[#keep + 1] = u
      end
    else
      keep[#keep + 1] = u
    end
  end
  self.units = keep
end

-- ---------- 单步 ----------
function M:step()
  self.tick = self.tick + 1
  if self.over then return end
  if self.ult_cd > 0 then self.ult_cd = self.ult_cd - 1 end
  if self.whirl_cd > 0 then self.whirl_cd = self.whirl_cd - 1 end

  -- 玩家移动
  local dx, dy = 0, 0
  if self.keys.right then dx = dx + 1 end
  if self.keys.left then dx = dx - 1 end
  if self.keys.up then dy = dy - 1 end
  if self.keys.down then dy = dy + 1 end
  if dx ~= 0 or dy ~= 0 then
    local n = math.sqrt(dx * dx + dy * dy)
    dx, dy = dx / n, dy / n
    local sp = C.PLAYER_SPEED * C.DT
    self.player.x = clamp(self.player.x + dx * sp, 0, C.COLS)
    self.player.y = clamp(self.player.y + dy * sp, 0, C.ROWS)
    self.events[#self.events + 1] = { t = self.tick, e = "move" }
  end

  -- 刷波：每 WAVE_GAP tick 一波（确定性；位置随 wave 固定）
  if self.tick % C.WAVE_GAP == 0 and self.wave < C.WAVE_MAX then
    self.wave = self.wave + 1
    for i = 1, C.WAVE_UNITS do
      self.nid = self.nid + 1
      local lane = ((self.wave * 3 + i) % C.ROWS)
      self.units[#self.units + 1] = {
        id = self.nid, x = C.COLS - 0.5, y = lane + 0.5,
        lane = lane, side = "right", kind = "grunt",
        hp = C.ENEMY_HP, max = C.ENEMY_HP,
      }
    end
    self.events[#self.events + 1] = { t = self.tick, e = "wave", n = self.wave }
  end

  -- 敌人向左推进；到左基地扣血
  local keep = {}
  for _, u in ipairs(self.units) do
    u.x = u.x - C.ENEMY_SPEED * C.DT
    if u.x <= 0 then
      self.bases.left = clamp(self.bases.left - C.ENEMY_DMG, 0, C.BASE_HP)
      self.events[#self.events + 1] = { t = self.tick, e = "leak", id = u.id }
    else
      keep[#keep + 1] = u
    end
  end
  self.units = keep

  -- 胜负
  if self.bases.left <= 0 then
    self.over = true; self.winner = "right"
  elseif self.wave >= C.WAVE_MAX and #self.units == 0 then
    self.over = true; self.winner = "left"
  end
end

-- ---------- 输出 ----------
-- sim_state：唯一真相（参与哈希）
function M:state()
  local units = json.array()      -- 空也编成 []，别变 {}（渲染侧按数组取）
  for i, u in ipairs(self.units) do
    units[i] = { id = u.id, x = u.x, y = u.y, lane = u.lane,
                 side = u.side, kind = u.kind, hp = u.hp, max = u.max }
  end
  return {
    tick = self.tick,
    player = { x = self.player.x, y = self.player.y, r = self.player.r, hp = self.player.hp },
    selected = self.selected,
    resource = self.resource,
    wave = self.wave,
    over = self.over,
    winner = self.winner,
    bases = { left = self.bases.left, right = self.bases.right },
    units = units,
  }
end

-- ---------- 快照/恢复（借 Bevy/Flecs 的 snapshot：时间旅行、从任意 tick 分叉） ----------
-- snapshot 是**纯数据**（能 json 往返）：整局状态（含冷却/按键/nid/胜负）都在里面，不含 events/log
-- （event 时间线是探针数据，log 是输入记录——分叉要的不是它）。
-- 判据（tests/snapshot.lua）：restore(snapshot at tick N) 再往后跑，必须与「从头跑到同一 tick」
-- 逐 tick sim_hash 相同；且 restore 不改原 snapshot 表（深拷贝）。
function M:snapshot()
  local units = json.array()
  for i, u in ipairs(self.units) do
    units[i] = { id = u.id, x = u.x, y = u.y, lane = u.lane, side = u.side,
                 kind = u.kind, hp = u.hp, max = u.max }
  end
  local keys = {}
  -- 顺序无关（encode 会把键排序）→ 显式豁免 lint 的 pairs-order
  for k, v in pairs(self.keys) do if v then keys[k] = true end end  -- lint:allow pairs-order
  return {
    schema_version = 1,
    tick = self.tick,
    keys = keys,
    player = { x = self.player.x, y = self.player.y, r = self.player.r, hp = self.player.hp },
    units = units,
    nid = self.nid,
    resource = self.resource,
    wave = self.wave,
    over = self.over,
    winner = self.winner,
    selected = self.selected,
    bases = { left = self.bases.left, right = self.bases.right },
    ult_cd = self.ult_cd,
    whirl_cd = self.whirl_cd,
  }
end

function M.restore(snap)
  assert(type(snap) == "table", "snapshot 必须是表（先 json.decode 或 sim.new():snapshot()）")
  assert(tonumber(snap.tick), "snapshot 缺 tick：不是一份有效快照")
  local units = {}
  for i, u in ipairs(snap.units or {}) do
    units[i] = { id = u.id, x = u.x, y = u.y, lane = u.lane, side = u.side,
                 kind = u.kind, hp = u.hp, max = u.max }
  end
  local keys = {}
  for k, v in pairs(snap.keys or {}) do if v then keys[k] = true end end  -- lint:allow pairs-order
  local pl, bs = snap.player or {}, snap.bases or {}
  return setmetatable({
    tick = snap.tick,
    keys = keys,
    player = { x = pl.x, y = pl.y, r = pl.r, hp = pl.hp },
    units = units,
    nid = snap.nid or 0,
    resource = snap.resource or 0,
    wave = snap.wave or 0,
    over = snap.over and true or false,
    winner = snap.winner == nil and NULL or snap.winner,
    selected = snap.selected == nil and NULL or snap.selected,
    bases = { left = bs.left, right = bs.right },
    ult_cd = snap.ult_cd or 0,
    whirl_cd = snap.whirl_cd or 0,
    events = {},
    log = {},
  }, { __index = M })
end

function M:canonical() return json.encode(self:state()) end
function M:hash() return sha.sha256(self:canonical()) end

function M:state_json()
  local s = self:state()
  return json.encode({
    schema_version = 1,
    engine = "luajit",
    sim_state = s,
    sim_hash = sha.sha256(json.encode(s)),
    render_diag = NULL,
  })
end

return M

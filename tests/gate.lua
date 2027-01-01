-- tests/gate.lua —— 八层门禁（design.md §5）
-- 用法：luajit tests/gate.lua --script "right:30;pick;ult;wait:120" [--layers sim,replay,...]
--        [--name golden_name] [--strict] [--bless] [--bad swallow_log|freeze|coord|sprites|short_frames|hash]
-- 输出：一行 JSON（三元组 ok/failed_gate/exit_code/...），退出码见 §5 映射表。
-- 不用 sh 包装：luajit 是全局命令，真身在仓库根跑 `luajit tests/gate.lua ...` 即可。
local ROOT = (arg[0] or "tests/gate.lua"):match("^(.*)tests/gate%.lua$") or ""
ROOT = ROOT:gsub("/$", "")
-- ROOT 必须是绝对路径：RUN 目录会传给 Godot（它 cwd 切到 --path godot/，相对路径打不开）
if ROOT == "" or ROOT == "." then
  local p = io.popen("pwd"); ROOT = (p:read("*l") or "."):gsub("%s+$", ""); p:close()
end
package.path = ROOT .. "/sim/game/?.lua;" .. package.path
local json = require("json")
local sha = require("sha256")

-- ---------- 退出码映射（§5） ----------
local EXIT = { sim = 10, replay = 11, align = 12, state = 13, frame = 14,
               motion = 15, log = 16, api = 17, visual = 18, timeout = 124, crash = 139 }
local ORDER = { "sim", "replay", "log", "frame", "motion", "state", "align", "visual", "api" }

-- ---------- 参数 ----------
local o = { script = "wait:60", layers = "", name = "", strict = false, bless = false,
            bad = "", out = ROOT .. "/out", json = true }
do
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--script" then i = i + 1; o.script = arg[i] or ""
    elseif a == "--layers" then i = i + 1; o.layers = arg[i] or ""
    elseif a == "--name" then i = i + 1; o.name = arg[i] or ""
    elseif a == "--bad" then i = i + 1; o.bad = arg[i] or ""
    elseif a == "--out" then i = i + 1; o.out = arg[i] or o.out
    elseif a == "--strict" then o.strict = true
    elseif a == "--bless" then o.bless = true
    end
    i = i + 1
  end
end
local want = {}
if o.layers == "" or o.layers == "all" then
  for _, L in ipairs(ORDER) do want[L] = true end
else
  for L in o.layers:gmatch("[^,]+") do want[L:gsub("%s", "")] = true end
end

-- ---------- 迷你 JSON 解码（只为本文件用） ----------
local function jdec(s)
  local pos = 1
  local function ws() pos = s:find("[^ \t\r\n]", pos) or (#s + 1) end
  local val
  local function str()
    pos = pos + 1
    local out = {}
    while true do
      local c = s:sub(pos, pos)
      if c == "" then break end
      if c == '"' then pos = pos + 1; break end
      if c == "\\" then
        local n = s:sub(pos + 1, pos + 1)
        pos = pos + 2
        if n == "n" then out[#out + 1] = "\n"
        elseif n == "t" then out[#out + 1] = "\t"
        elseif n == "r" then out[#out + 1] = "\r"
        elseif n == "u" then
          local hex = s:sub(pos, pos + 3); pos = pos + 4
          local cp = tonumber(hex, 16) or 63
          -- 只处理 BMP 内（够用：本引擎只写中文/ASCII 无代理对）
          out[#out + 1] = (cp < 128) and string.char(cp) or "?"
        else out[#out + 1] = n end
      else
        local nxt = s:find('[\\"]', pos) or (#s + 1)
        out[#out + 1] = s:sub(pos, nxt - 1)
        pos = nxt
      end
    end
    return table.concat(out)
  end
  local function num()
    local a, b = s:find("^-?%d+%.?%d*[eE]?[%+%-]?%d*", pos)
    local t = s:sub(a, b)
    pos = b + 1
    return tonumber(t) or 0
  end
  val = function()
    ws()
    local c = s:sub(pos, pos)
    if c == "{" then
      pos = pos + 1; local t = {}
      ws()
      if s:sub(pos, pos) == "}" then pos = pos + 1; return t end
      while true do
        ws(); local k = str(); ws(); pos = pos + 1 -- ':'
        t[k] = val(); ws()
        local d = s:sub(pos, pos); pos = pos + 1
        if d == "}" then break end
      end
      return t
    elseif c == "[" then
      pos = pos + 1; local t = {}
      ws()
      if s:sub(pos, pos) == "]" then pos = pos + 1; return json.array(t) end
      while true do
        t[#t + 1] = val(); ws()
        local d = s:sub(pos, pos); pos = pos + 1
        if d == "]" then break end
      end
      return json.array(t)   -- 保住「这是数组」：空数组 回写要还是 []
    elseif c == '"' then return str()
    elseif s:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
    elseif s:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
    elseif s:sub(pos, pos + 3) == "null" then pos = pos + 4; return json.null
    else return num() end
  end
  return val()
end
local function slurp(p)
  local f = io.open(p, "rb"); if not f then return nil end
  local s = f:read("*a"); f:close(); return s
end
local function spew(p, s)
  local f = assert(io.open(p, "wb")); f:write(s); f:close()
end

-- ---------- 子进程（带硬超时 + 独立进程组） ----------
local function run(cmd, timeout_s)
  local rcf = os.tmpname()
  local full = string.format("cd %q && timeout -k 2s %ds setsid sh -c %q; echo $? > %q",
    ROOT, timeout_s or 60, cmd, rcf)
  local p = io.popen(full .. " 2>&1", "r")
  local out = p:read("*a")
  p:close()
  local rc = tonumber((slurp(rcf) or "1"):match("%d+")) or 1
  os.remove(rcf)
  return rc, out
end

-- ---------- run_id 目录 ----------
local rid = "r-" .. os.date("%Y%m%d-%H%M%S") .. "-" .. string.format("%04x", math.random(0, 0xffff))
local RUN = o.out .. "/run_" .. rid
os.execute(string.format("mkdir -p %q", RUN))
local t0 = os.time()

local function cleanup_runs()  -- 只留最后 10 个
  local p = io.popen(string.format("ls -1dt %q/run_* 2>/dev/null | tail -n +11", o.out))
  for line in p:lines() do os.execute(string.format("rm -rf %q", line)) end
  p:close()
end

-- ---------- 层工具 ----------
local function is_null(v) return v == json.null or v == nil end
local function near(a, b, ep) return math.abs((tonumber(a) or 0) - (tonumber(b) or 0)) <= (ep or 1e-6) end

local function check_invariants(st)
  local bad = {}
  local C = { COLS = 10, ROWS = 8, PLAYER_HP = 100, BASE_HP = 100 }
  if type(st) ~= "table" then return { "sim_state 不是表" } end
  local pl = st.player
  if type(pl) ~= "table" then bad[#bad + 1] = "player 缺失"
  else
    if not (pl.x >= 0 and pl.x <= C.COLS) then bad[#bad + 1] = "player.x 越界: " .. tostring(pl.x) end
    if not (pl.y >= 0 and pl.y <= C.ROWS) then bad[#bad + 1] = "player.y 越界: " .. tostring(pl.y) end
    if not (pl.hp >= 0 and pl.hp <= C.PLAYER_HP) then bad[#bad + 1] = "player.hp 越界: " .. tostring(pl.hp) end
  end
  local b = st.bases
  if type(b) ~= "table" then bad[#bad + 1] = "bases 缺失"
  else
    for _, k in ipairs({ "left", "right" }) do
      if not (b[k] >= 0 and b[k] <= C.BASE_HP) then bad[#bad + 1] = "bases." .. k .. " 越界: " .. tostring(b[k]) end
    end
  end
  local ids = {}
  for i, u in ipairs(st.units or {}) do
    ids[u.id] = true
    if not (u.x >= 0 and u.x <= C.COLS) then bad[#bad + 1] = string.format("unit#%s x 越界: %s", tostring(u.id), tostring(u.x)) end
    if not (u.y >= 0 and u.y <= C.ROWS) then bad[#bad + 1] = string.format("unit#%s y 越界: %s", tostring(u.id), tostring(u.y)) end
    if not (u.hp >= 0 and u.hp <= u.max) then bad[#bad + 1] = string.format("unit#%s hp 越界: %s/%s", tostring(u.id), tostring(u.hp), tostring(u.max)) end
    if (u.max or 0) <= 0 then bad[#bad + 1] = "unit#" .. tostring(u.id) .. " max<=0" end
    if not (u.lane >= 0 and u.lane <= C.ROWS - 1) then bad[#bad + 1] = "unit#" .. tostring(u.id) .. " lane 越界" end
  end
  if not is_null(st.selected) and not ids[st.selected] then
    bad[#bad + 1] = "selected 指向不存在的 unit: " .. tostring(st.selected)
  end
  local over = st.over == true
  local wnull = is_null(st.winner)
  if over and wnull then bad[#bad + 1] = "over=true 但 winner=null" end
  if not over and not wnull then bad[#bad + 1] = "over=false 但 winner=" .. tostring(st.winner) end
  if not wnull and st.winner ~= "left" and st.winner ~= "right" then bad[#bad + 1] = "winner 非法" end
  return bad
end
local function hash_of(sim_state) return sha.sha256(json.encode(sim_state)) end

-- 引擎日志噪声白名单
local NOISE = { "libdecor", "XOpenIM", "ALSA lib", "amixer", "XDG_RUNTIME", "Wayland",
                "Vulkan", "OpenGL", "GLES", "libpng", "xvfb", "dbus", "pulse", "PipeWire",
                "extension", "subsurface", "libEGL", "texture format", "falling back" }
local ERR_PAT = { "SCRIPT ERROR", "Lua Error", "attempt to call", "attempt to index",
                  "Parser Error", "Failed to load script", "Invalid call", "Invalid access" }
local function log_errors(logtxt)
  local hits = {}
  for line in logtxt:gmatch("[^\n]+") do
    local noisy = false
    for _, n in ipairs(NOISE) do if line:find(n, 1, true) then noisy = true break end end
    if not noisy then
      for _, p in ipairs(ERR_PAT) do
        if line:find(p, 1, true) then hits[#hits + 1] = line; break end
      end
    end
  end
  return hits
end

-- ---------- 构造门禁脚本（追加收尾 state / 两张不同 tick 的 shot） ----------
local base = o.script:gsub(";?%s*quit%s*$", ""):gsub("^%s+", ""):gsub("%s+$", "")
local gscript = base
if gscript ~= "" then gscript = gscript .. ";" end
gscript = gscript .. "state:gate_final.json;shot:gate_a.png;wait:20;shot:gate_b.png;state:gate_last.json"

local GODOT = os.getenv("ISO_GODOT") or (os.getenv("HOME") .. "/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64")

-- ---------- 结果状态 ----------
local failed_gate, msg = nil, ""
local notes = {}
local function fail(g, m) if not failed_gate then failed_gate = g; msg = m end end

-- ---------- 层 1/2：L0 sim + replay ----------
local l0out, plan, trace = nil, nil, nil
do
  local cmd = string.format(
    "luajit sim/run.lua --script %q --replay --json --trace-out %q --plan-out %q --out %q > %q 2> %q",
    gscript, RUN .. "/trace.jsonl", RUN .. "/plan.json", RUN, RUN .. "/l0.out", RUN .. "/l0.err")
  -- 坏输入夹具 nondet：让 sim 的输入日志记错一条（模拟「不确定/日志丢事件」）→ 重放必须红在 replay 层
  if o.bad == "nondet" then cmd = "SIM_BAD_REPLAY=1 " .. cmd end
  local rc, _ = run(cmd, 15)
  l0out = slurp(RUN .. "/l0.out") or ""
  local l0err = slurp(RUN .. "/l0.err") or ""
  if want.sim then
    if rc ~= 0 then
      -- 退出码 11 = 重放分歧（sim/run.lua 的 REPLAY FAIL）：归因到 replay 层，别算成 sim 崩
      local rline = l0err:match("REPLAY FAIL[^\n]*")
      if rline and want.replay then fail("replay", "replay 未通过: " .. rline)
      else fail("sim", "sim 退出码 " .. rc .. " : " .. l0err:sub(-200)) end
    else
      local okj, obj = pcall(jdec, l0out)
      if not okj or type(obj) ~= "table" then fail("sim", "sim --json 输出不是合法 JSON")
      else
        local bad = check_invariants(obj.sim_state)
        if #bad > 0 then fail("sim", "不变式破: " .. table.concat(bad, "; "))
        elseif obj.sim_hash ~= hash_of(obj.sim_state) then fail("sim", "sim_hash 与 canonical 不符")
        end
      end
    end
  end
  if want.replay and not failed_gate then
    if not l0err:find("REPLAY OK", 1, true) then
      -- 逐 tick 校验和（sim/run.lua）：优先报「第几个 tick、哪个字段」分歧
      local line = l0err:match("REPLAY FAIL[^\n]*")
      fail("replay", "replay 未通过: " .. (line or l0err:sub(-200)))
    end
  end
  plan = slurp(RUN .. "/plan.json") and jdec((slurp(RUN .. "/plan.json"))) or nil
  local tl = slurp(RUN .. "/trace.jsonl") or ""
  trace = {}
  for line in tl:gmatch("[^\n]+") do
    local ok2, t = pcall(jdec, line)
    if ok2 and type(t) == "table" then trace[t.tick] = t end
  end
end

-- ---------- 层 3~8 前置：跑 Godot L2 ----------
local grc, glog = 0, ""
if not failed_gate then
  local cmd = string.format(
    "TRACE=%q PLAN=%q OUT=%q %q --path godot --fixed-fps 60 > %q 2>&1",
    RUN .. "/trace.jsonl", RUN .. "/plan.json", RUN, GODOT, RUN .. "/log.txt")
  grc, _ = run(cmd, 60)
  glog = slurp(RUN .. "/log.txt") or ""
  if grc == 124 then fail("timeout", "godot 超时 60s")
  elseif grc == 139 or grc == 134 then fail("crash", "godot 崩了 rc=" .. grc)
  elseif grc ~= 0 then fail("log", "godot 退出码 " .. grc)
  end
end

-- ---------- 坏输入注入（判别器自证，§5 夹具） ----------
local function inject_bad()
  local b = o.bad
  if b == "" or failed_gate then return end   -- 前面已经红了就不用注入
  if b == "swallow_log" then
    local fake = "\nSCRIPT ERROR: fake swallowed error\n"
    local f = io.open(RUN .. "/log.txt", "a"); f:write(fake); f:close()
    glog = glog .. fake        -- 内存里那份也要带（日志门禁读的是它）
  elseif b == "freeze" then
    os.execute(string.format("cp %q %q", RUN .. "/gate_a.png", RUN .. "/gate_b.png"))
  elseif b == "coord" then
    local p = RUN .. "/gate_final.json"
    local obj = jdec(slurp(p))
    local u = obj.sim_state.units and obj.sim_state.units[1]
    if u then u.x = (u.x or 0) + 5 else obj.sim_state.player.x = (obj.sim_state.player.x or 0) + 5 end
    spew(p, json.encode(obj))
  elseif b == "sprites" then
    local p = RUN .. "/gate_final.json"
    local obj = jdec(slurp(p)); obj.render_diag.sprites = 0; spew(p, json.encode(obj))
  elseif b == "short_frames" then
    -- 帧数门禁看末态（gate_last.json）的 render_diag.frame
    local p = RUN .. "/gate_last.json"
    local obj = jdec(slurp(p))
    obj.render_diag.frame = math.floor((obj.render_diag.frame or 0) / 2)
    spew(p, json.encode(obj))
  elseif b == "hash" then
    local p = RUN .. "/gate_final.json"
    local obj = jdec(slurp(p)); obj.sim_state.resource = (obj.sim_state.resource or 0) + 1
    spew(p, json.encode(obj))
  end
end
inject_bad()

-- ---------- pixdiff 助手（Godot headless） ----------
-- pHash 汉明距离：两个 16 位 hex 串（dHash 64bit）逐位异或
local function phash_hamming(a, b)
  if type(a) ~= "string" or type(b) ~= "string" or #a ~= #b then return 64 end
  local d = 0
  for i = 1, #a do
    local x = tonumber(a:sub(i, i), 16)
    local y = tonumber(b:sub(i, i), 16)
    if not x or not y then return 64 end
    local v = 0
    for k = 0, 3 do
      local ba = math.floor(x / math.pow(2, k)) % 2
      local bb = math.floor(y / math.pow(2, k)) % 2
      if ba ~= bb then v = v + 1 end
    end
    d = d + v
  end
  return d
end

local function pixdiff(a, b)
  local cmd = string.format("A=%q B=%q %q --headless --path godot --script res://tests/pixdiff.lua", a, b, GODOT)
  local rc, out = run(cmd, 30)
  local js = out:match("PIXDIFF ([^\n]+)")
  if not js then return nil, "pixdiff 无输出 rc=" .. rc .. " " .. out:sub(-200) end
  return pcall(jdec, js) and jdec(js) or nil, nil
end

-- ---------- 层 3：日志门禁 ----------
if want.log and not failed_gate then
  local hits = log_errors(glog)
  if #hits > 0 then fail("log", "日志有错被吞: " .. hits[1]:sub(1, 160)) end
end

-- ---------- 读 L2 落盘状态 ----------
local gf, gl = nil, nil
if not failed_gate then
  local s1 = slurp(RUN .. "/gate_final.json")
  local s2 = slurp(RUN .. "/gate_last.json")
  if not s1 or not s2 then
    fail("frame", "Godot 没落 gate_final.json / gate_last.json")
  else
    local ok1, o1 = pcall(jdec, s1); local ok2, o2 = pcall(jdec, s2)
    if ok1 then gf = o1 end
    if ok2 then gl = o2 end
    if not gf or not gl then fail("frame", "state.json 解析失败") end
  end
end

-- ---------- 层 4：帧到齐 / 事件窗口 ----------
if want.frame and not failed_gate then
  -- 用末态（tick=total_ticks）的 render_diag 判「帧到齐」，gate_final 是脚本中途的态
  local rd = gl.render_diag or {}
  local total = (plan and plan.total_ticks) or 0
  local frame = tonumber(rd.frame) or 0
  local draws = tonumber(rd.draws) or 0
  if frame < total then fail("frame", string.format("帧数不足: frame=%d < total_ticks=%d", frame, total))
  elseif draws < total then fail("frame", string.format("draw 次数不足: draws=%d < total_ticks=%d", draws, total))
  elseif not near(gl.sim_state.tick, total) then
    fail("frame", string.format("末态 tick=%s != plan.total_ticks=%d", tostring(gl.sim_state.tick), total))
  end
end

-- ---------- 层 5：动效曲线阈值 ----------
if want.motion and not failed_gate then
  local d, err = pixdiff(RUN .. "/gate_a.png", RUN .. "/gate_b.png")
  if not d then fail("motion", err or "pixdiff 失败")
  elseif (d.changed_frac or 0) < 0.0005 and (d.mean or 0) < 0.05 then
    fail("motion", string.format("画面近似静止: mean=%.4f changed_frac=%.5f", d.mean or 0, d.changed_frac or 0))
  else
    -- 位移上界（防瞬移）：相邻 trace tick 的 unit 位移 <= ENEMY_SPEED*DT*1.5 + 容差
    local C = { ENEMY_SPEED = 1.2, DT = 1 / 60 }
    local cap = C.ENEMY_SPEED * C.DT * 1.5 + 1e-4
    local prev = nil
    for t = 0, (plan and plan.total_ticks or 0) do
      local cur = trace[t]
      if cur and prev then
        for _, u in ipairs(cur.sim_state.units or {}) do
          for _, pv in ipairs(prev.sim_state.units or {}) do
            if pv.id == u.id and math.abs(u.x - pv.x) > cap then
              fail("motion", string.format("unit#%s 瞬移 dx=%.4f > %.4f", tostring(u.id), math.abs(u.x - pv.x), cap))
              break
            end
          end
          if failed_gate then break end
        end
      end
      prev = cur
      if failed_gate then break end
    end
    notes[#notes + 1] = string.format("motion mean=%.3f peak=%d changed=%.4f", d.mean or 0, d.peak or 0, d.changed_frac or 0)
  end
end

-- ---------- 层 6：状态不变式（L2 落盘） ----------
if want.state and not failed_gate then
  for _, stt in ipairs({ gf, gl }) do
    local bad = check_invariants(stt.sim_state)
    if #bad > 0 then fail("state", table.concat(bad, "; ")) break end
    if stt.sim_hash ~= hash_of(stt.sim_state) then
      fail("state", "state.json 的 sim_hash 与 sim_state canonical 不符（被改过）")
      break
    end
  end
end

-- ---------- 层 7：tick 对齐 + 渲染探针 ----------
if want.align and not failed_gate then
  for _, stt in ipairs({ gf, gl }) do
    local tk = tonumber(stt.sim_state.tick)
    local tr = trace[tk]
    if not tr then fail("align", "trace 里没有 tick=" .. tostring(tk))
    elseif tr.sim_hash ~= stt.sim_hash then
      fail("align", string.format("tick %d 哈希不等: sim=%s godot=%s", tk, tr.sim_hash:sub(1, 12), tostring(stt.sim_hash):sub(1, 12)))
    elseif json.encode(tr.sim_state) ~= json.encode(stt.sim_state) then
      fail("align", string.format("tick %d sim_state 字段不一致", tk))
    end
    if failed_gate then break end
  end
  if not failed_gate then
    local rd = gf.render_diag or {}
    if (tonumber(rd.sprites) or 0) <= 0 then fail("align", "render_diag.sprites=0（贴图静默消失）")
    elseif (tonumber(rd.nbframes) or 0) <= 0 then fail("align", "render_diag.nbframes=0")
    elseif (tonumber(rd.nunits) or 0) ~= #((gf.sim_state.units) or {}) then
      fail("align", string.format("render_diag.nunits=%s != #units=%d", tostring(rd.nunits), #((gf.sim_state.units) or {})))
    else
      local cv = (rd.geom or {}).canvas or {}
      if tonumber(cv.w) ~= 640 or tonumber(cv.h) ~= 360 then
        fail("align", string.format("画布尺寸漂了: %sx%s", tostring(cv.w), tostring(cv.h)))
      end
      local cam = rd.cam or {}
      if not (tonumber(cam.s) and tonumber(cam.s) > 0) then fail("align", "cam.s 非法") end
    end
  end
end

-- ---------- 层 8：视觉容差（SSIM/pHash vs golden；--strict 才逐字节） ----------
local golden_path = nil
if want.visual and not failed_gate then
  local gname = o.name ~= "" and o.name or (sha.sha256(base):sub(1, 12))
  golden_path = ROOT .. "/test/golden/" .. gname .. ".png"
  local cur = RUN .. "/gate_a.png"
  if o.bless then
    os.execute(string.format("mkdir -p %q && cp %q %q", ROOT .. "/test/golden", cur, golden_path))
    notes[#notes + 1] = "blessed golden " .. gname
  elseif not slurp(golden_path) then
    notes[#notes + 1] = "golden 缺失，跳过 visual（--bless 生成）: " .. gname
  elseif o.strict then
    if slurp(cur) ~= slurp(golden_path) then fail("visual", "strict 逐字节不等: " .. gname) end
  else
    local d, err = pixdiff(cur, golden_path)
    if not d then fail("visual", err or "pixdiff 失败")
    elseif (d.ssim or 0) < 0.98 then
      fail("visual", string.format("SSIM=%.4f < 0.98 (golden=%s)", d.ssim or 0, gname))
    else
      -- 第 8 层第二判据：pHash（dHash 64bit）汉明距离 —— 抓「SSIM 还挺高但结构变了」
      local hd = phash_hamming(d.phash_a or d.phash, d.phash_b or d.phash)
      -- 第 8 层第三判据：关键 ROI —— HUD 带 / 棋盘各自容差
      local roi = d.roi or {}
      local hud = roi.hud or {}
      local board = roi.board or {}
      if d.phash and hd > 12 then
        fail("visual", string.format("pHash 汉明=%d > 12 (golden=%s)", hd, gname))
      elseif (hud.ssim or 1) < 0.97 then
        fail("visual", string.format("ROI hud ssim=%.4f < 0.97（HUD 变了，golden=%s）", hud.ssim or 0, gname))
      elseif (board.ssim or 1) < 0.97 then
        fail("visual", string.format("ROI board ssim=%.4f < 0.97（棋盘变了，golden=%s）", board.ssim or 0, gname))
      else
        notes[#notes + 1] = string.format("ssim=%.4f phash_hd=%d roi_hud=%.4f roi_board=%.4f",
          d.ssim or 0, hd, hud.ssim or 0, board.ssim or 0)
      end
    end
  end
end

-- ---------- 层 9：API 存在性（静态） ----------
if want.api and not failed_gate then
  local toks = {}
  local seen = {}
  local lp = io.popen(string.format("ls %q/godot/*.lua %q/godot/tests/*.lua 2>/dev/null", ROOT, ROOT))
  for path in lp:lines() do
    local src = slurp(path) or ""
    for line in src:gmatch("[^\n]+") do
      if not line:match("^%s*#") then
        -- 字符串字面量里的 "Node2D.x=%.1f" 不是 API 调用，先剥掉引号内内容
        -- （caps 的 detail 串曾把 api 层误判成 API FAIL Node2D.x）
        local code = line:gsub('"[^"]*"', '""'):gsub("'[^']*'", "''")
        for cls, mth in code:gmatch("([A-Z][%w_]+)%.([%a_][%w_]*)") do
          local t = cls .. "." .. mth
          if not seen[t] then seen[t] = true; toks[#toks + 1] = t end
        end
      end
    end
  end
  lp:close()
  local cmd = string.format("TOKENS=%q %q --headless --path godot --script res://tests/api_check.lua",
    table.concat(toks, ","), GODOT)
  local rc, out = run(cmd, 30)
  if rc ~= 0 then
    fail("api", "API 静态检查失败: " .. (out:match("API FAIL ([^\n]+)") or out:sub(-200)))
  end
end

-- ---------- 收尾 ----------
local ok = failed_gate == nil
local exit_code = ok and 0 or (EXIT[failed_gate] or 1)
local summary = {}
if gf and gf.sim_state then
  local s = gf.sim_state
  summary = { tick = s.tick, wave = s.wave, resource = s.resource,
              units = #(s.units or {}), winner = s.winner == json.null and nil or s.winner }
end
local shots = {}
for _, n in ipairs({ "gate_a.png", "gate_b.png" }) do
  if slurp(RUN .. "/" .. n) then shots[#shots + 1] = RUN .. "/" .. n end
end
local logtail = glog
local truncated = false
if #logtail > 4000 then logtail = logtail:sub(-4000); truncated = true end
os.remove(RUN .. "/lock")
cleanup_runs()

local res = {
  ok = ok,
  failed_gate = failed_gate and failed_gate or json.null,
  exit_code = exit_code,
  duration_ms = (os.time() - t0) * 1000,
  run_id = rid,
  state = RUN .. "/gate_final.json",
  shots = shots,
  summary = summary,
  note = msg ~= "" and msg or table.concat(notes, " | "),
  log_tail = logtail,
  log_truncated = truncated,
}
print(json.encode(res))
-- F4：跑在引擎里（--agent-gate）时，把归因也走引擎的通道（一行 AGENT_FAIL + §5 退出码），
-- 字典归引擎、判据仍归这里。纯 luajit 下没有 gs，走不着也无所谓（EXIT 表已在本地）。
if not ok and gs and gs.agent_fail then
  local code = gs.agent_fail(failed_gate, res.note or "")
  if type(code) == "number" and code > 0 then exit_code = code end
end
os.exit(exit_code)

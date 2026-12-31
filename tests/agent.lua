-- tests/agent.lua —— AI agent 适配层（薄层，不碰 L0 规则、不碰 Godot 渲染）
-- 契约：给 agent 的返回值「短、带归因、带下一步」，而不是把 4KB 日志甩进上下文。
--
--   luajit tests/agent.lua --scenario kill_first_wave
--   luajit tests/agent.lua --scenario scenarios/kill_first_wave.json
--   luajit tests/agent.lua --script "right:30;pick" --name demo --layers sim,replay
--   luajit tests/agent.lua --list
--   luajit tests/agent.lua --doctor
--
-- 场景文件（scenarios/*.json）：
--   { "name": "kill_first_wave",
--     "script": "right:30;pick;wait:60;ult;wait:120",
--     "layers": "sim,replay,state,align,visual,api",     -- 省略 = 全部八层
--     "golden": "kill_first_wave",                        -- 省略 = name
--     "expect": [ {"tick": 180, "path": "wave", "op": ">=", "value": 1},
--                 {"path": "resource", "op": "==", "value": 40} ] }   -- tick 省略 = 末帧
--   op: == != > >= < <= approx(带 tol) exists
--
-- 退出码：expect 失败 = 19；其余沿用 gate.lua 的 10..18（sim 10 / replay 11 /
--         align 12 / state 13 / frame 14 / motion 15 / log 16 / api 17 / visual 18）。
local ROOT = (arg[0] or "tests/agent.lua"):match("^(.*)tests/agent%.lua$") or ""
ROOT = ROOT:gsub("/$", "")
if ROOT == "" or ROOT == "." then
  local p = io.popen("pwd"); ROOT = (p:read("*l") or "."):gsub("%s+$", ""); p:close()
end
package.path = ROOT .. "/sim/game/?.lua;" .. package.path
local json = require("json")

local EXIT = { sim = 10, replay = 11, align = 12, state = 13, frame = 14,
               motion = 15, log = 16, api = 17, visual = 18, expect = 19,
               timeout = 124, crash = 139 }

-- ---------- 归因表：层 → 谁负责 + 下一步该怎么查 ----------
-- owner：L0 = 玩法/确定性（sim/game/*.lua）；L2 = 投影（godot/main.gd）；
--        golden = 参照图（test/golden）；tooling = 门禁自身（tests/*.lua）
local HINT = {
  sim      = { owner = "L0", file = "sim/game/sim.lua",
               hint = "L0 崩了或状态不合法：先单独跑 L0 看报错（毫秒级）",
               next = "luajit sim/run.lua --script %s --replay --json" },
  replay   = { owner = "L0", file = "sim/game/sim.lua",
               hint = "同一份输入重放 hash 不一致：L0 里混了非确定性（遍历顺序/随机/时间）",
               next = "luajit sim/run.lua --script %s --replay --json" },
  expect   = { owner = "L0", file = "sim/game/sim.lua",
               hint = "玩法数值没达到期望：改 sim/game/sim.lua 或 config.lua，或改场景的 expect",
               next = "luajit sim/run.lua --script %s --json" },
  state    = { owner = "L0", file = "godot/main.gd",
               hint = "L2 导出的 sim_state 与 L0 的 hash 对不上：投影器偷偷改了状态",
               next = "luajit tests/agent.lua --scenario %s --layers state" },
  align    = { owner = "L2", file = "godot/main.gd",
               hint = "画面上的坐标/精灵数与 state.json 不一致：投影器几何算错了",
               next = "luajit tests/agent.lua --scenario %s --layers align" },
  frame    = { owner = "L2", file = "godot/main.gd",
               hint = "截图帧数/分辨率不对：渲染循环没按 plan 的 tick 走完",
               next = "luajit tests/agent.lua --scenario %s --layers frame" },
  motion   = { owner = "L2", file = "godot/main.gd",
               hint = "两张截图几乎没变化：动画/粒子/相位没随 tick 推进（画面冻结）",
               next = "luajit tests/agent.lua --scenario %s --layers motion" },
  log      = { owner = "L2", file = "godot/main.gd",
               hint = "引擎日志里有脚本错误：打开 log_tail 或 run 目录看完整日志",
               next = "luajit tests/agent.lua --scenario %s --verbose" },
  api      = { owner = "L2", file = "godot/main.gd",
               hint = "引用了不存在的引擎 API（或用了 .new 这类需实例化的）：核对真名",
               next = "luajit tests/caps.lua --json" },
  visual   = { owner = "golden", file = "test/golden/",
               hint = "画面与 golden 不符：确认是预期变化就 --bless 重录，否则找 L2 的改动",
               next = "luajit tests/agent.lua --scenario %s --bless" },
  timeout  = { owner = "tooling", file = "tests/gate.lua",
               hint = "某层超时：看 run 目录里的产物停在哪一步",
               next = "luajit tests/agent.lua --scenario %s --verbose" },
  crash    = { owner = "tooling", file = "tests/gate.lua",
               hint = "引擎进程崩了（常见：--write-movie 配 --headless，dummy 渲染器没有 texture）",
               next = "luajit tests/agent.lua --scenario %s --verbose" },
}

-- ---------- 参数 ----------
local o = { script = "", scenario = "", name = "", layers = "", out = ROOT .. "/out",
            expect_file = "", verbose = false, bless = false, strict = false,
            list = false, doctor = false, all = false }
do
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--script" then i = i + 1; o.script = arg[i] or ""
    elseif a == "--scenario" then i = i + 1; o.scenario = arg[i] or ""
    elseif a == "--name" then i = i + 1; o.name = arg[i] or ""
    elseif a == "--layers" then i = i + 1; o.layers = arg[i] or ""
    elseif a == "--out" then i = i + 1; o.out = arg[i] or o.out
    elseif a == "--expect" then i = i + 1; o.expect_file = arg[i] or ""
    elseif a == "--verbose" then o.verbose = true
    elseif a == "--bless" then o.bless = true
    elseif a == "--strict" then o.strict = true
    elseif a == "--list" then o.list = true
    elseif a == "--doctor" then o.doctor = true
    elseif a == "--all" then o.all = true
    elseif a == "--movie" then o.movie = true; if (arg[i + 1] or ""):match("^%d+$") then i = i + 1; o.movie_n = arg[i] end
    end
    i = i + 1
  end
end

local function slurp(p)
  local f = io.open(p, "rb"); if not f then return nil end
  local s = f:read("*a"); f:close(); return s
end
local function sh(cmd)
  local p = io.popen(cmd .. " 2>&1", "r")
  local out = p:read("*a") or ""
  p:close()
  return out
end
local function q(s) return string.format("%q", tostring(s)) end

-- ---------- --list：场景清单 ----------
if o.list then
  local p = io.popen("ls -1 " .. q(ROOT .. "/scenarios") .. " 2>/dev/null")
  local names = {}
  for line in p:lines() do
    local n = line:match("^(.+)%.json$")
    if n then names[#names + 1] = n end
  end
  p:close()
  table.sort(names)
  local rows = json.array()
  for _, n in ipairs(names) do
    local okj, sc = pcall(json.decode, slurp(ROOT .. "/scenarios/" .. n .. ".json") or "")
    rows[#rows + 1] = { name = n, script = okj and sc.script or "",
                        expect = okj and #(sc.expect or {}) or 0 }
  end
  print(json.encode({ ok = true, count = #names, scenarios = rows }))
  os.exit(0)
end

-- ---------- --all：跑全部场景，回一张紧凑表 ----------
-- agent 环里最常用：改完 L0/L2 想知道「有没有把别的场景弄坏」。逐个跑（各自独立 run_id），
-- 汇总成一行 JSON：{ok,passed,failed,total,ms,results:[{name,ok,failed_gate,code,ms,note}]}。
-- 失败只给 note 与 failed_gate，不带 log_tail（要细节就单独跑那个场景，或加 --verbose）。
if o.all then
  local p = io.popen("ls -1 " .. q(ROOT .. "/scenarios") .. " 2>/dev/null")
  local names = {}
  for line in p:lines() do
    local n = line:match("^(.+)%.json$")
    if n then names[#names + 1] = n end
  end
  p:close()
  table.sort(names)
  local results = json.array()
  local nt0 = os.time()
  local npass, nfail = 0, 0
  for _, n in ipairs(names) do
    local t1 = os.time()
    local out = sh(string.format("cd %s && luajit tests/agent.lua --scenario %s --out %s",
      q(ROOT), q(n), q(o.out)))
    local line = out:match("({.*})")
    local row = { name = n, ok = false, failed_gate = "tooling", code = 1 }
    if line then
      local okj, r = pcall(json.decode, line)
      if okj and r then
        row.ok = (r.ok == true)
        local fg = r.failed_gate
        row.failed_gate = (fg == json.null or fg == nil) and nil or fg
        row.code = r.exit_code or 1
        row.note = r.note or ""
        if r.next then row.next = r.next end
        if r.hint then row.hint = r.hint end
      end
    end
    row.ms = (os.time() - t1) * 1000
    if row.ok then npass = npass + 1 else nfail = nfail + 1 end
    results[#results + 1] = row
  end
  local res = { ok = (nfail == 0), passed = npass, failed = nfail, total = #names,
                ms = (os.time() - nt0) * 1000, results = results }
  if nfail > 0 then
    local first
    for _, r in ipairs(results) do
      if not r.ok then first = r break end
    end
    if first then
      res.failed_gate = first.failed_gate
      res.note = string.format("场景 %s 挂了：%s", tostring(first.name), tostring(first.note))
      res.next = string.format("luajit tests/agent.lua --scenario %s", tostring(first.name))
    end
  else
    res.next = "全绿；继续改 L0/L2，或加新场景到 scenarios/"
  end
  print(json.encode(res))
  os.exit(res.ok and 0 or 1)
end

-- ---------- --doctor：环境自检（一次调用看全，不用拼三次） ----------
if o.doctor then
  local godot = os.getenv("ISO_GODOT") or (os.getenv("HOME") .. "/godot/Godot_v4.8-stable_linux.x86_64")
  local ver = sh(q(godot) .. " --version 2>/dev/null | tail -1"):gsub("%s+$", "")
  local goldens = tonumber((sh("ls -1 " .. q(ROOT .. "/test/golden") .. " 2>/dev/null | wc -l"):gsub("%s", ""))) or 0
  local scenarios = tonumber((sh("ls -1 " .. q(ROOT .. "/scenarios") .. " 2>/dev/null | wc -l"):gsub("%s", ""))) or 0
  local last = sh("ls -1dt " .. q(o.out .. "/run_*") .. " 2>/dev/null | head -1"):gsub("%s+$", "")
  local d = {
    ok = (ver ~= ""), godot = ver, display = os.getenv("DISPLAY") or "",
    golden = goldens, scenarios = scenarios,
    last_run = (last ~= "" and last) or json.null,
    luajit = sh("luajit -v 2>&1 | head -1"):gsub("%s+$", ""),
  }
  print(json.encode(d))
  os.exit(d.ok and 0 or 1)
end

-- ---------- 载入场景 ----------
local sc = { name = o.name, script = o.script, layers = o.layers, expect = json.array() }
if o.scenario ~= "" then
  local path = o.scenario
  if not path:find("%.json$") then
    path = ROOT .. "/scenarios/" .. o.scenario .. ".json"
  end
  local raw = slurp(path)
  if not raw then
    print(json.encode({ ok = false, failed_gate = "tooling", exit_code = 1,
      note = "找不到场景文件: " .. path,
      hint = "luajit tests/agent.lua --list 看有哪些场景" }))
    os.exit(1)
  end
  local okj, obj = pcall(json.decode, raw)
  if not okj then
    print(json.encode({ ok = false, failed_gate = "tooling", exit_code = 1,
      note = "场景 JSON 解析失败: " .. tostring(obj) }))
    os.exit(1)
  end
  sc = obj
  if o.script ~= "" then sc.script = o.script end      -- 命令行覆盖
  if o.layers ~= "" then sc.layers = o.layers end
  if sc.name == nil or sc.name == "" then sc.name = "ad_hoc" end
  if sc.expect == nil then sc.expect = json.array() end
end
if o.expect_file ~= "" then
  local raw = slurp(o.expect_file) or ""
  local okj, obj = pcall(json.decode, raw)
  if okj then sc.expect = obj end
end
if sc.script == nil or sc.script == "" then
  print(json.encode({ ok = false, failed_gate = "tooling", exit_code = 1,
    note = "空脚本：给 --scenario <名字> 或 --script \"right:30;pick\"" }))
  os.exit(1)
end
local golden = sc.golden or sc.name

-- ---------- expect 求值（对 L0 trace，不碰引擎） ----------
local function resolve_path(v, path)
  for seg in tostring(path):gmatch("[^%.]+") do
    if type(v) ~= "table" then return nil end
    local n = tonumber(seg)
    v = (n ~= nil) and v[n + 1] or v[seg]
    if v == json.null then v = nil end
  end
  return v
end

local function eval_expect(exp, actual)
  local op = exp.op or "=="
  local want = exp.value
  if op == "exists" then return actual ~= nil end
  if actual == nil then return false end
  if op == "==" then return actual == want end
  if op == "!=" then return actual ~= want end
  local a, w = tonumber(actual), tonumber(want)
  if not a or not w then return false end
  if op == ">" then return a > w
  elseif op == ">=" then return a >= w
  elseif op == "<" then return a < w
  elseif op == "<=" then return a <= w
  elseif op == "approx" then return math.abs(a - w) <= (tonumber(exp.tol) or 0.5) end
  return false
end

-- ---------- 跑 L0（毫秒级） ----------
local rid = "a-" .. os.date("%Y%m%d-%H%M%S") .. "-" .. string.format("%04x", math.random(0, 0xffff))
local RUN = o.out .. "/run_" .. rid
os.execute(string.format("mkdir -p %q", RUN))
local t0 = os.time()

local base_script = sc.script:gsub(";?%s*quit%s*$", ""):gsub("^%s+", ""):gsub("%s+$", "")
do
  local cmd = string.format(
    "cd %s && luajit sim/run.lua --script %s --replay --json --trace-out %s --plan-out %s --out %s > %s 2> %s",
    q(ROOT), q(base_script), q(RUN .. "/trace.jsonl"), q(RUN .. "/plan.json"),
    q(RUN), q(RUN .. "/l0.out"), q(RUN .. "/l0.err"))
  local rc = os.execute(cmd)
  if rc ~= 0 then
    local err = (slurp(RUN .. "/l0.err") or "")
    print(json.encode({ ok = false, failed_gate = "sim", exit_code = EXIT.sim,
      note = "L0 跑失败: " .. err:sub(-300), owner = "L0", file = "sim/game/sim.lua",
      hint = HINT.sim.hint, next = string.format(HINT.sim.next, base_script),
      run_id = rid }))
    os.exit(EXIT.sim)
  end
end

-- trace → 每 tick 的 sim_state（L0 的 trace 首行是 tick 0）
local states = {}
local final_state, final_tick = nil, 0
do
  local f = io.open(RUN .. "/trace.jsonl", "r")
  if f then
    for line in f:lines() do
      local okj, ev = pcall(json.decode, line)
      if okj and ev and ev.tick then
        states[ev.tick] = ev.sim_state
        final_state, final_tick = ev.sim_state, ev.tick
      end
    end
    f:close()
  end
end

-- ---------- expect 检查（L0 部分：path 不带 diag. 前缀） ----------
local fails = json.array()
local total = #(sc.expect or {})
local diag_expect = {}
for idx, exp in ipairs(sc.expect or {}) do
  local is_diag = tostring(exp.path):sub(1, 5) == "diag."
  if is_diag then
    diag_expect[#diag_expect + 1] = { idx = idx, exp = exp }
  else
    local tick = exp.tick
    local st = (tick == nil) and final_state or states[tonumber(tick)]
    -- 注意别写 `st and resolve(...) or nil`：actual 合法值 false（over=false）会被 `or nil` 吃掉
    local actual = nil
    if st then actual = resolve_path(st, exp.path) end
    if not eval_expect(exp, actual) then
      fails[#fails + 1] = {
        index = idx, path = exp.path, op = exp.op or "==",
        want = exp.value, got = (actual == nil) and { ["$nil"] = true } or actual,
        tick = tick or final_tick,
      }
    end
  end
end

if #fails > 0 then
  local first = fails[1]
  local note = string.format("expect #%d 失败: %s %s %s（tick %s 实际 %s）",
    first.index, tostring(first.path), tostring(first.op),
    tostring(first.want), tostring(first.tick),
    type(first.got) == "table" and "nil" or tostring(first.got))
  print(json.encode({ ok = false, failed_gate = "expect", exit_code = EXIT.expect,
    run_id = rid, expect = { total = total, passed = total - #fails, failed = fails },
    note = note, owner = "L0", file = "sim/game/sim.lua", hint = HINT.expect.hint,
    next = string.format(HINT.expect.next, base_script),
    artifacts = { trace = RUN .. "/trace.jsonl" } }))
  os.exit(EXIT.expect)
end

-- ---------- 跑门禁（八层） ----------
local parts = { "cd " .. q(ROOT) .. " && luajit tests/gate.lua", "--script " .. q(base_script),
                "--name " .. q(golden), "--out " .. q(o.out) }
if sc.layers and sc.layers ~= "" then parts[#parts + 1] = "--layers " .. q(sc.layers) end
if o.bless then parts[#parts + 1] = "--bless" end
if o.strict then parts[#parts + 1] = "--strict" end
local gout = sh(table.concat(parts, " "))
local gline = gout:match("({.*})")
local res = nil
if gline then
  local okj, obj = pcall(json.decode, gline)
  if okj then res = obj end
end
if not res then
  print(json.encode({ ok = false, failed_gate = "tooling", exit_code = 1,
    run_id = rid, note = "gate.lua 没吐出 JSON: " .. gout:sub(-300),
    owner = "tooling", file = "tests/gate.lua", hint = HINT.crash.hint }))
  os.exit(1)
end

local ok = res.ok == true
local fg = res.failed_gate
if fg == json.null or fg == nil then fg = nil end
local h = fg and HINT[fg] or nil

-- ---------- expect 检查（L2 部分：path 带 diag. 前缀，读 gate 落的 render_diag） ----------
if #diag_expect > 0 and ok then
  local diag = {}
  local sraw = res.state and slurp(res.state)
  if sraw then
    local okj, obj = pcall(json.decode, sraw)
    if okj and obj and obj.render_diag then diag = obj.render_diag end
  end
  for _, d in ipairs(diag_expect) do
    local sub = tostring(d.exp.path):sub(6)
    local actual = resolve_path(diag, sub)
    if not eval_expect(d.exp, actual) then
      fails[#fails + 1] = {
        index = d.idx, path = d.exp.path, op = d.exp.op or "==",
        want = d.exp.value, got = (actual == nil) and { ["$nil"] = true } or actual,
        tick = final_tick,
      }
    end
  end
  if #fails > 0 then
    ok = false
    fg = "expect"
    local first = fails[1]
    print(json.encode({ ok = false, failed_gate = "expect", exit_code = EXIT.expect,
      run_id = rid, scenario = sc.name,
      expect = { total = total, passed = total - #fails, failed = fails },
      note = string.format("expect #%d 失败（L2 render_diag）: %s %s %s（实际 %s）",
        first.index, tostring(first.path), tostring(first.op), tostring(first.want),
        type(first.got) == "table" and "nil" or tostring(first.got)),
      owner = "L2", file = "godot/main.gd",
      hint = "引擎侧探针没达到期望：render_diag 的计数/相机值没动，说明这条引擎能力没真正跑起来",
      next = "luajit tests/play.lua " .. q(base_script) .. " out/play",
      artifacts = { state = res.state } }))
    os.exit(EXIT.expect)
  end
end

-- ---------- 可选：--movie 录一段逐帧录像 + 缩略图（给人/ agent 看动效，不进判据） ----------
local movie_info = nil
if o.movie then
  local mdir = ROOT .. "/out/movie/" .. (sc.name ~= "" and sc.name or ("s" .. rid))
  local mn = tostring(o.movie_n or 12)
  local mout = sh(string.format("cd %s && luajit tests/movie.lua %s %s %s",
    q(ROOT), q(base_script), q(mdir), q(mn)))
  local okm = mout:find("THUMBS OK", 1, true) ~= nil
  local frames = 0
  local p = io.popen("ls -1 " .. q(mdir) .. "/frame*.png 2>/dev/null | wc -l")
  frames = tonumber((p:read("*l") or "0"):match("%d+") or 0) or 0
  p:close()
  movie_info = { ok = okm, dir = mdir, thumbs = mdir .. "/thumbs.png", frames = frames,
                 note = okm and "" or mout:sub(-200) }
end

local out = {
  ok = ok,
  failed_gate = fg or json.null,
  exit_code = res.exit_code or (ok and 0 or 1),
  run_id = rid,
  scenario = sc.name,
  duration_ms = (os.time() - t0) * 1000,
  expect = { total = total, passed = total, failed = json.array() },
  summary = res.summary or {},
  artifacts = { state = res.state, shots = res.shots or json.array(),
                trace = RUN .. "/trace.jsonl", run_dir = RUN },
}
if not ok and h then
  out.owner = h.owner
  out.file = h.file
  out.hint = h.hint
  out.next = string.format(h.next, sc.name)
end
if ok then
  out.next = "跑下一个场景，或改 L0 后 luajit sim/run.lua --script ... --replay（2ms）"
end
if movie_info then out.movie = movie_info end
local note = res.note
if o.verbose then
  out.note = note
  out.log_tail = res.log_tail
else
  out.note = note
end
print(json.encode(out))
os.exit(out.exit_code)

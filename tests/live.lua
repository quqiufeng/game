-- tests/live.lua —— 互动模式端到端自测：外部进程像玩家一样操控真引擎跑的一局
--
-- 用法：luajit tests/live.lua [outdir]        （默认 out/live；要有 DISPLAY）
-- 做的事：
--   1) 起引擎：ISO_LIVE=<dir> godot --path godot   （不读 trace，内嵌 LuaJIT 自己跑 sim）
--   2) 外部"玩家"往 <dir>/cmd 追加命令（key/act/step/shot/log/quit），每步读 <dir>/state.json
--   3) 断言：state.json 的 sim_hash、画面文件落了、输入日志能重放
--   4) **重放等价**：拿 input_log.json 在纯 sim 里重放 → sim_hash 必须与互动那局完全相同
--      （证明「互动模式 = 确定性 sim 同一条路」，不是另一套逻辑）
-- 输出：一行 JSON {ok, dir, frames, ticks, hash, replay_hash, shot, note}，退出码 0/1。
local ROOT = (arg[0]:match("^(.*)tests/live%.lua$") or ""):gsub("/$", "")
if ROOT == "" then ROOT = "." end
package.path = ROOT .. "/sim/game/?.lua;" .. package.path
local sim = require("sim")
local json = require("json")
local sha = require("sha256")

local GODOT = os.getenv("ISO_GODOT") or (os.getenv("HOME") .. "/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64")
local outdir = arg[1] or "out/live"

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end
local function sh(cmd)
	local p = io.popen(cmd .. " 2>&1; echo __RC__$?")
	local out = p:read("*a") or ""
	p:close()
	local rc = tonumber(out:match("__RC__(%d+)%s*$")) or 1
	return rc, (out:gsub("\n?__RC__%d+%s*$", ""))
end

local rc, OUT = sh("mkdir -p " .. q(outdir) .. " && cd " .. q(outdir) .. " && pwd")
if rc ~= 0 then print('{"ok":false,"failed_gate":"live","note":"建目录失败"}'); os.exit(1) end
OUT = (OUT:gsub("%s+$", ""))

-- 1) 起引擎（ISO_LIVE = 互动模式）
local logpath = OUT .. "/log.txt"
sh(string.format("cd %q && ISO_LIVE=%q nohup %q --path %q > %q 2>&1 &",
	ROOT, OUT, GODOT, ROOT .. "/godot", logpath))

local function read_state()
	local f = io.open(OUT .. "/state.json", "r")
	if not f then return nil end
	local s = f:read("*a")
	f:close()
	local ok, obj = pcall(json.decode, s)
	if not ok or type(obj) ~= "table" then return nil end
	return obj
end

local function wait_for(pred, timeout)
	local t0 = os.time()
	while os.time() - t0 <= (timeout or 15) do
		local st = read_state()
		if st and st.frame and st.frame > 5 and pred(st) then return st end
		os.execute("sleep 0.1")
	end
	return nil
end

local function send(...)
	local f = assert(io.open(OUT .. "/cmd", "a"))
	for _, c in ipairs({ ... }) do f:write(c, "\n") end
	f:close()
end

local function frame_of(st) return st and math.floor(tonumber(st.frame) or 0) or -1 end

-- 等引擎起来
local boot = wait_for(function(st) return frame_of(st) >= 10 end, 20)
if not boot then
	print('{"ok":false,"failed_gate":"live","note":"引擎没起来（看 log_tail）"}')
	os.exit(1)
end

-- 2) 像玩家一样玩：按住右 60 tick、按 pick、再等一波
send("key right 1")
os.execute("sleep 0.5")
send("key right 0")
os.execute("sleep 0.3")
send("act pick")
os.execute("sleep 0.2")
send("shot " .. OUT .. "/live_shot.png")
os.execute("sleep 0.4")
send("log " .. OUT .. "/input_log.json")
os.execute("sleep 0.4")

local stA = read_state()
local fA = frame_of(stA)
local ok_shot = io.open(OUT .. "/live_shot.png") ~= nil

-- 3) 等日志落盘 + 收摊
local log_f, l
for _ = 1, 30 do
	log_f = io.open(OUT .. "/input_log.json", "r")
	if log_f then l = log_f:read("*a"); log_f:close(); if #l > 2 then break end end
	os.execute("sleep 0.1")
end
send("quit")
os.execute("sleep 0.8")

-- 4) 重放等价：用同一份输入日志在纯 sim 里重放，比 sim_hash
local okj, evs = pcall(json.decode, l or "")
local replay_hash, replay_tick = "", -1
if okj and type(evs) == "table" then
	local g = sim.new()
	for _, ev in ipairs(evs) do
		local t = math.floor(ev.t or 0)
		while g.tick < t do g:step() end
		if ev.k then g:key(ev.k, ev.d == 1)
		elseif ev.a then g:act(ev.a) end
	end
	local target = math.floor(stA.sim_state.tick or g.tick)
	while g.tick < target do g:step() end
	replay_hash = g:hash()
	replay_tick = g.tick
end

local hash = stA.sim_hash
local ok = ok_shot and (replay_hash ~= "") and (replay_hash == hash) and (replay_tick == math.floor(stA.sim_state.tick or -1))
print(json.encode({
	ok = ok and true or false,
	dir = OUT,
	frame = fA,
	tick = math.floor(stA.sim_state.tick or -1),
	hash = hash,
	replay_hash = replay_hash,
	shot = ok_shot,
	events = okj and type(evs) == "table" and #evs or -1,
	note = ok and "live 打通：外部进程发命令 → 引擎跑真回合 → 重放同 hash" or "看 log.txt / 各字段",
}))
os.exit(ok and 0 or 1)

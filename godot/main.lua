-- L2 渲染适配器（Godot 4.8 + 内嵌 LuaJIT）—— 无状态投影器
-- 只读 L0 产出的 trace.jsonl（逐 tick 的 sim_state）按 tick 投影成画面；
-- 不在脚本里写任何玩法规则（不许 pick/goto/冷却在这里重算）。
--
-- 用的是引擎的真节点（不是一块 immediate-mode 画布）：
--   TileMapLayer + TileSet + TileSetAtlasSource   棋盘格
--   AnimatedSprite2D + SpriteFrames               单位（帧号由 L0 的 tick 推，pause 掉自身计时）
--   ColorRect                                     血条
--   PointLight2D + GradientTexture2D              玩家光晕
--   GPUParticles2D + ParticleProcessMaterial      爆点（use_fixed_seed）
--   AudioStreamPlayer + AudioStreamWAV            刷波/击杀音（程序生成 PCM）
--   CanvasLayer + Label                           HUD
--   Shader 受击闪白 / Camera2D 抖动缩放 / AnimationPlayer 淡出（都由 tick 驱动）
--
-- 环境变量：TRACE / PLAN / OUT / ISO_AUDIO=0
--           ISO_LIVE=<dir> → 互动模式（不用 TRACE，外部 luajit -e 像玩家一样操控这一局）

local COLS, ROWS = 10, 8
local HUD_H = 40
local CELL = 40.0
local OX = 120.0
local CELL_I = 40
local SPR_W, SPR_H = 32.0, 53.0
local FLASH_TICKS, SHAKE_TICKS, ZOOM_TICKS, FADE_TICKS = 6, 10, 14, 15
local TAU = math.pi * 2
local FLASH_SHADER = "shader_type canvas_item;\nuniform float flash : hint_range(0.0, 1.0) = 0.0;\nvoid fragment() {\n\tvec4 c = texture(TEXTURE, UV);\n\tc.rgb = mix(c.rgb, vec3(1.0, 0.96, 0.86), flash);\n\tCOLOR = c * COLOR;\n}\n"
-- 闪白 + 2.5D 视差（design.md §12.15.11）：按深度图横移 UV，yaw 由 tick 推（纯表现量，不改 sim_hash）。
-- 深度图拿不到 / ISO_PARALLAX=0 → 退回 FLASH_SHADER（画面与以前一致，可回退）。
local PARALLAX_SHADER = "shader_type canvas_item;\nuniform float flash : hint_range(0.0, 1.0) = 0.0;\nuniform sampler2D depth_tex : filter_linear, repeat_disable;\nuniform float yaw = 0.0;\nuniform float strength = 0.08;\nuniform float dframe = 0.0;\nuniform vec2 dgrid = vec2(1.0, 1.0);\nvoid fragment() {\n\tvec2 cell = vec2(mod(dframe, dgrid.x), floor(dframe / dgrid.x));\n\tfloat d = texture(depth_tex, (cell + UV) / dgrid).r - 0.5;\n\tvec2 src = vec2(UV.x - d * yaw * strength, UV.y);\n\tfloat fade = smoothstep(0.0, 0.02, src.x) * smoothstep(0.0, 0.02, 1.0 - src.x);\n\tvec4 c = texture(TEXTURE, clamp(src, vec2(0.0), vec2(1.0)));\n\tc.rgb = mix(c.rgb, vec3(1.0, 0.96, 0.86), flash);\n\tCOLOR = vec4(c.rgb, c.a * fade) * COLOR;\n}\n"

local function clampf(v, lo, hi)
	if v < lo then return lo end
	if v > hi then return hi end
	return v
end

-- ---- 状态 ----
states = {}          -- 1 起：states[tick + 1]
hashes = {}
steps_by_tick = {}
total_ticks = 0
tick = 0
frames = 0
tex = {}
frames_res = nil
sprites_loaded = 0
walk_frames_src = "?"
-- 挥剑素材（res://assets/knight_attack16/，16 帧）：由 trace 的 ev（ult/whirl）触发，
-- **纯表现量**：不改 sim_hash、不影响任何 sim 判定；素材缺失就整段跳过（回退到只有圆点）。
atk_tex = {}
-- 多视角「假转身」（路线②，design.md §12.15.16）：三个视角各 16 帧拼进同一个 SpriteFrames，
-- 帧号 = (view-1)*16 + fr。**默认关**（ISO_TURN=1 才开）→ 门禁画面逐字节不变。
-- view 是 tick 的纯函数（确定性，不读 delta/随机），和视差路线同一套纪律。
turn_views = 1
-- 5 档视角（0°/22°/34°/67°/90°）+ 每档停 32 tick 来回转。**不用 scale.x 挤压当过渡**
-- （实测很假：角色被压扁变形）；腿的相位用全局 tick/8，切档瞬间不跳拍。
TURN_PLAN = { 1,2,3,4,5,4,3,2 }
atk_frames = nil
atk_loaded = 0
slash_spr = nil
evs_at = {}          -- tick → { "ult" / "whirl" / ... } 来自 trace 的 ev[].t（真发生 tick）
slash_start = -1
slash_frame = -1
nslash = 0
swing_tick_seen = {}
outdir = "."
done = false
draw_count = 0
bursts = 0
sfx_plays = 0
particles_emitted = 0

board = nil
units_root = nil
unit_nodes = {}
player_light = nil
player_dot = nil
burst = nil
sfx = nil
sfx_wave = nil
sfx_kill = nil
hud = nil
hud_label = nil

prev_wave = 0
prev_res = 0

unit_hp = {}
unit_last = {}
hit_tick = {}
flash_shader = nil
-- 2.5D 视差：深度图 + 每 tick 的 yaw（纯表现量；深度图缺失 → parallax_on=false 走老闪白 shader）
depth_tex = nil
parallax_on = false
depth_grid = 1           -- 深度图 atlas 网格边长（1 = 单张 depth.png，4 = depth_atlas.png 4x4）
dframe_last = -1         -- 上次写进 shader 的帧号（16 帧深度图逐帧切，见 §12.15.12）
PARALLAX_TICKS = 48      -- yaw 摆动周期（tick）；60fps 下 0.8s 一个来回
PARALLAX_STEP = 1 / 4    -- yaw 量化步长：只写变化的单位（省跨桥），0.125 肉眼看不出来
cam = nil
shake_tick = -999
zoom_tick = -999
fx_layer = nil
fx_overlay = nil
fx_anim = nil
fade_tick = -999
nflashes = 0
nfades = 0
cam_shake = 0.0
cam_zoom = 1.0
cam_last_ox = nil
cam_last_oy = nil
cam_last_zoom = nil
fade_seeked = false
dot_has_sel = nil
dot_sel_x = nil
dot_sel_y = nil
dot_px = nil
dot_py = nil
hud_last_text = nil

-- 批量通道（gs.bulk.*）的复用缓冲：每帧只写前 n 项，按 count 传给桥，零分配
bp_nodes, bp_xy, bp_n = {}, {}, 0        -- 位置（Vector2 平铺）
bf_nodes, bf_vals, bf_n = {}, {}, 0      -- 帧号（int）
bh_nodes, bh_xy, bh_n = {}, {}, 0        -- 血条宽度（Vector2 平铺）
bs_mats, bs_vals, bs_n = {}, {}, 0       -- 闪白（set_shader_parameter）
by_mats, by_vals, by_n = {}, {}, 0       -- 视差 yaw（同一条 bulk.set_shader 通道，另一批参数名）
bd_mats, bd_vals, bd_n = {}, {}, 0       -- 视差 dframe（16 帧深度图逐帧切；全单位同值）

pending_shots = {}
pending_quit = false

-- 互动模式（ISO_LIVE=<dir>）：内嵌 LuaJIT 直接 require("sim") 跑同一个玩法模块，
-- 每帧 step 一次；外部进程（luajit -e，或别的 agent）把命令**追加**到 <dir>/cmd，
-- 引擎每帧只读新增的字节，并把当帧真值写 <dir>/state.json —— 和真人玩没有区别，只是
-- 手换成了外部进程。命令（一行一条）：
--   key right 1 | key right 0 | act pick | step 30 | shot /abs/a.png | log /abs/log.json | quit
live = nil

function _live_init(dirp)
	local ps = gs.singleton("ProjectSettings")
	local base = ps.globalize_path("res://")
	package.path = base .. "../sim/game/?.lua;" .. package.path
	local ok, simmod = pcall(require, "sim")
	if not ok or type(simmod) ~= "table" then
		gs.error("live: 加载 sim 失败: " .. tostring(simmod))
		return false
	end
	live = { dir = dirp, cmd_off = 0, g = simmod.new() }
	states[1] = live.g:state()
	hashes[1] = live.g:hash()
	total_ticks = math.huge
	print("[live] dir=" .. dirp .. " sim loaded")
	return true
end

function _live_cmd(line)
	local verb, rest = line:match("^(%S+)%s*(.*)$")
	local g = live.g
	if verb == "key" then
		local dir, v = rest:match("^(%S+)%s+(%S+)$")
		if dir then g:key(dir, tonumber(v) == 1) end
	elseif verb == "act" then
		g:act((rest:match("^(%S+)")) or "")
	elseif verb == "step" then
		for _ = 1, math.floor(tonumber(rest) or 0) do g:step() end
	elseif verb == "shot" then
		pending_shots[#pending_shots + 1] = rest
	elseif verb == "log" then
		local lg = io.open(rest, "w")
		if lg then
			lg:write(gs.json_stringify(g.log))
			lg:close()
		end
	elseif verb == "quit" then
		pending_quit = true
	end
end

function _live_poll()
	local f = io.open(live.dir .. "/cmd", "r")
	if not f then return end
	local size = f:seek("end")
	if not size or size <= live.cmd_off then
		f:close()
		return
	end
	f:seek("set", live.cmd_off)
	local chunk = f:read(size - live.cmd_off) or ""
	f:close()
	-- 只吃完整的行（最后一行可能还没写完）
	local last_nl = 0
	for i = 1, #chunk do
		if chunk:byte(i) == 10 then last_nl = i end
	end
	if last_nl == 0 then return end
	live.cmd_off = live.cmd_off + last_nl
	for line in chunk:sub(1, last_nl):gmatch("[^\n]+") do
		line = line:match("^%s*(.-)%s*$")
		if line ~= "" then _live_cmd(line) end
	end
end

function _live_write_state()
	local obj = {
		schema_version = 1,
		engine = "godot",
		frame = frames,
		sim_state = states[1],
		sim_hash = hashes[1],
		render_diag = _render_diag(),
	}
	local tmp = live.dir .. "/state.json.tmp"
	local f = io.open(tmp, "w")
	if not f then return end
	f:write(gs.json_stringify(obj))
	f:close()
	os.rename(tmp, live.dir .. "/state.json")
end

-- ---------- 场景搭建 ----------

function _make_frames()
	return _make_frames_of(tex, true)
end

function _make_frames_of(list, looped)
	local sf = gs.new("SpriteFrames")
	sf.set_animation_speed("default", 8.0)
	sf.set_animation_loop("default", looped == true)
	for i = 1, #list do
		sf.add_frame("default", list[i])
	end
	return sf
end

function _make_tileset()
	local img = gs.static("Image", "create", CELL_I, CELL_I, false, 5) -- FORMAT_RGBA8
	img.fill(gs.Color(0.10, 0.11, 0.15))
	local line = gs.Color(0.20, 0.22, 0.28)
	for x = 0, CELL_I - 1 do
		img.set_pixel(x, 0, line)
		img.set_pixel(x, CELL_I - 1, line)
	end
	for y = 0, CELL_I - 1 do
		img.set_pixel(0, y, line)
		img.set_pixel(CELL_I - 1, y, line)
	end
	local tex_t = gs.new("ImageTexture")
	tex_t.set_image(img)
	local ts = gs.new("TileSet")
	ts.tile_size = gs.Vector2i(CELL_I, CELL_I)
	local src = gs.new("TileSetAtlasSource")
	src.texture = tex_t
	src.texture_region_size = gs.Vector2i(CELL_I, CELL_I)
	src.create_tile(gs.Vector2i(0, 0))
	ts.add_source(src, 0)
	return ts
end

function _make_dot_tex()
	local img = gs.static("Image", "create", 8, 8, false, 5)
	img.fill(gs.Color(0, 0, 0, 0))
	for y = 0, 7 do
		for x = 0, 7 do
			local dx, dy = x - 3.5, y - 3.5
			local d = math.sqrt(dx * dx + dy * dy)
			if d <= 3.6 then
				local a = clampf(1.0 - d / 3.6, 0.0, 1.0)
				img.set_pixel(x, y, gs.Color(1, 1, 1, a))
			end
		end
	end
	local t = gs.new("ImageTexture")
	t.set_image(img)
	return t
end

function _make_glow_tex()
	local g = gs.new("Gradient")
	g.set_color(0, gs.Color(1, 1, 1, 1))
	g.set_color(1, gs.Color(1, 1, 1, 0))
	local gt = gs.new("GradientTexture2D")
	gt.gradient = g
	gt.width = 128
	gt.height = 128
	gt.fill = 1 -- FILL_RADIAL
	gt.fill_from = gs.Vector2(0.5, 0.5)
	gt.fill_to = gs.Vector2(0.5, 0.0)
	return gt
end

function _make_wav(freq, secs, vol)
	local rate = 22050
	local n = math.floor(rate * secs)
	local chunks = {}
	for i = 0, n - 1 do
		local tt = i / rate
		local env = 1.0 - i / n
		local v = math.sin(TAU * freq * tt) * vol * env
		local s = math.floor(clampf(v, -1.0, 1.0) * 32767.0)
		if s < 0 then s = s + 65536 end
		chunks[i + 1] = string.char(s % 256, math.floor(s / 256) % 256)
	end
	local wav = gs.new("AudioStreamWAV")
	wav.format = 1 -- FORMAT_16_BITS
	wav.mix_rate = rate
	wav.stereo = false
	wav.data = gs.bytes_from_string(table.concat(chunks))
	return wav
end

function _build_scene()
	local rs = gs.singleton("RenderingServer")
	rs.set_default_clear_color(gs.Color(0.07, 0.08, 0.11))

	cam = gs.new("Camera2D")
	cam.name = "Cam"
	cam.position = gs.Vector2(320, 180)
	cam.zoom = gs.Vector2(1.0, 1.0)
	cam.ignore_rotation = true
	self.add_child(cam)
	cam.make_current()

	flash_shader = gs.new("Shader")
	flash_shader.code = parallax_on and PARALLAX_SHADER or FLASH_SHADER

	board = gs.new("TileMapLayer")
	board.name = "Board"
	board.position = gs.Vector2(OX, HUD_H)
	board.tile_set = _make_tileset()
	for cy = 0, ROWS - 1 do
		for cx = 0, COLS - 1 do
			board.set_cell(gs.Vector2i(cx, cy), 0, gs.Vector2i(0, 0), 0)
		end
	end
	self.add_child(board)

	units_root = gs.new("Node2D")
	units_root.name = "Units"
	self.add_child(units_root)

	player_dot = gs.new("Node2D")
	player_dot.name = "PlayerDot"
	player_dot.set_script(gs.load("res://player_dot.lua"))
	self.add_child(player_dot)

	if atk_frames ~= nil then
		slash_spr = gs.new("AnimatedSprite2D")
		slash_spr.name = "PlayerSlash"
		slash_spr.sprite_frames = atk_frames
		slash_spr.centered = true
		slash_spr.position = gs.Vector2(-999, -999)
		slash_spr.scale = gs.Vector2(SPR_W / 96.0, SPR_H / 160.0)
		slash_spr.play("default")
		slash_spr.pause()
		slash_spr.visible = false
		self.add_child(slash_spr)
	end

	player_light = gs.new("PointLight2D")
	player_light.name = "PlayerLight"
	player_light.texture = _make_glow_tex()
	player_light.texture_scale = 0.55
	player_light.color = gs.Color(0.55, 0.72, 1.0)
	player_light.energy = 1.1
	self.add_child(player_light)

	burst = gs.new("GPUParticles2D")
	burst.name = "Burst"
	burst.amount = 24
	burst.lifetime = 0.45
	burst.one_shot = true
	burst.explosiveness = 1.0
	burst.use_fixed_seed = true
	burst.seed = 20261231
	burst.emitting = false
	burst.local_coords = true
	burst.texture = _make_dot_tex()
	local pm = gs.new("ParticleProcessMaterial")
	pm.emission_shape = 1 -- EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 6.0
	pm.direction = gs.Vector3(0.0, -1.0, 0.0)
	pm.spread = 180.0
	pm.initial_velocity_min = 40.0
	pm.initial_velocity_max = 95.0
	pm.gravity = gs.Vector3(0.0, 140.0, 0.0)
	pm.scale_min = 0.6
	pm.scale_max = 1.4
	pm.color = gs.Color(1.0, 0.85, 0.35, 1.0)
	burst.process_material = pm
	self.add_child(burst)

	if gs.singleton("OS").get_environment("ISO_AUDIO") ~= "0" then
		sfx_wave = _make_wav(660.0, 0.12, 0.28)
		sfx_kill = _make_wav(220.0, 0.10, 0.24)
		sfx = gs.new("AudioStreamPlayer")
		sfx.name = "Sfx"
		sfx.volume_db = -6.0
		self.add_child(sfx)
	end

	hud = gs.new("CanvasLayer")
	hud.name = "Hud"
	hud.layer = 1
	self.add_child(hud)
	local hud_bg = gs.new("ColorRect")
	hud_bg.color = gs.Color(0.12, 0.14, 0.18)
	hud_bg.position = gs.Vector2(0, 0)
	hud_bg.size = gs.Vector2(640, HUD_H)
	hud.add_child(hud_bg)
	hud_label = gs.new("Label")
	hud_label.position = gs.Vector2(8, 8)
	hud_label.add_theme_font_size_override("font_size", 14)
	hud_label.add_theme_color_override("font_color", gs.Color(0.9, 0.92, 0.96))
	hud.add_child(hud_label)

	fx_layer = gs.new("CanvasLayer")
	fx_layer.name = "Fx"
	fx_layer.layer = 2
	self.add_child(fx_layer)
	fx_overlay = gs.new("ColorRect")
	fx_overlay.name = "Overlay"
	fx_overlay.color = gs.Color(1.0, 0.95, 0.8, 1.0)
	fx_overlay.position = gs.Vector2(0, 0)
	fx_overlay.size = gs.Vector2(640, 360)
	fx_overlay.modulate = gs.Color(1, 1, 1, 0)
	fx_overlay.mouse_filter = 2 -- MOUSE_FILTER_IGNORE
	fx_layer.add_child(fx_overlay)
	local anim = gs.new("Animation")
	anim.length = FADE_TICKS / 60.0
	anim.loop_mode = 0 -- LOOP_NONE
	local tr = anim.add_track(0) -- TYPE_VALUE
	anim.track_set_path(tr, gs.NodePath("Overlay:modulate:a"))
	anim.track_insert_key(tr, 0.0, 1.0)
	anim.track_insert_key(tr, FADE_TICKS / 60.0, 0.0)
	local lib = gs.new("AnimationLibrary")
	lib.add_animation("fade", anim)
	fx_anim = gs.new("AnimationPlayer")
	fx_anim.name = "FxAnim"
	fx_anim.root_node = gs.NodePath("..")
	fx_anim.add_animation_library("", lib)
	fx_layer.add_child(fx_anim)
	fx_anim.play("fade")
	fx_anim.pause()
	fx_anim.seek(anim.length, true)
end

-- ---------- 投影 ----------

function _units_of(st)
	local u = st and st.units
	if type(u) == "table" then
		return u
	end
	return {}
end

function _get_unit_node(id)
	local nd = unit_nodes[id]
	if nd then
		return nd
	end
	-- 一个单位 = 一个 Node2D 根（每帧只写 1 次 position），子节点偏移相对根固定
	local root = gs.new("Node2D")
	root.name = string.format("Unit%d", id)
	units_root.add_child(root)
	local spr = gs.new("AnimatedSprite2D")
	spr.sprite_frames = frames_res
	spr.centered = true
	spr.position = gs.Vector2(0, -29.5)
	spr.scale = gs.Vector2(SPR_W / 96.0, SPR_H / 160.0)
	local mat = gs.new("ShaderMaterial")
	mat.shader = flash_shader
	mat.set_shader_parameter("flash", 0.0)
	if parallax_on then
		mat.set_shader_parameter("depth_tex", depth_tex)
		mat.set_shader_parameter("yaw", 0.0)
		mat.set_shader_parameter("strength", 0.08)
		mat.set_shader_parameter("dframe", 0.0)
		mat.set_shader_parameter("dgrid", gs.Vector2(depth_grid, depth_grid))
	end
	spr.material = mat
	spr.play("default")
	spr.pause()
	root.add_child(spr)
	local bg = gs.new("ColorRect")
	bg.color = gs.Color(0.20, 0.20, 0.20)
	bg.size = gs.Vector2(28, 3)
	bg.position = gs.Vector2(-14, -4)
	root.add_child(bg)
	local fg = gs.new("ColorRect")
	fg.color = gs.Color(0.35, 0.85, 0.45)
	fg.size = gs.Vector2(28, 3)
	fg.position = gs.Vector2(-14, -4)
	root.add_child(fg)
	nd = { root = root, spr = spr, bg = bg, fg = fg, mat = mat }
	unit_nodes[id] = nd
	return nd
end

function _emit_burst(pos, col)
	if burst == nil then
		return
	end
	local pm = burst.process_material
	if pm then
		pm.color = col
	end
	burst.position = pos
	burst.restart()
	burst.emitting = true
	bursts = bursts + 1
	particles_emitted = particles_emitted + burst.amount
end

function _play_sfx(w)
	if sfx == nil or w == nil then
		return
	end
	sfx.stream = w
	sfx.play()
	sfx_plays = sfx_plays + 1
end

function sync_view()
	local st = states[tick + 1] or {}
	local units = _units_of(st)

	-- 1) 本 tick 消失的单位 → 爆点
	local alive = {}
	for i = 1, #units do
		alive[math.floor(units[i].id)] = true
	end
	for id, nd in pairs(unit_nodes) do
		if not alive[id] then
			local p = nd.root.position
			_emit_burst(gs.Vector2(p.x, p.y - 19.5), gs.Color(0.55, 0.85, 1.0))
			nd.root.queue_free()
			unit_nodes[id] = nil
			unit_last[id] = nil
		end
	end

	-- 2) 单位投影：先算（纯 Lua、不碰引擎）→ 再走批量通道一次写完
	--    （值没变就不进批量列表：脏值缓存 + gs.bulk 合并跨桥调用）
	bp_n, bf_n, bh_n, bs_n, by_n = 0, 0, 0, 0, 0
	local ntex = math.max(1, #tex)
	local nfr = turn_views > 1 and 16 or ntex
	local fr = math.floor(tick / 8) % nfr
	if turn_views > 1 then
		local v = TURN_PLAN[(math.floor(tick / 32) % #TURN_PLAN) + 1]
		fr = (v - 1) * 16 + fr
	end
	for i = 1, #units do
		local u = units[i]
		local id = math.floor(u.id)
		local nd = _get_unit_node(id)
		local sx = OX + u.x * CELL
		local sy = HUD_H + u.y * CELL
		local last = unit_last[id]
		if last == nil then
			last = {}
			unit_last[id] = last
		end
		if last.sx ~= sx or last.sy ~= sy then
			local k = bp_n + 1
			bp_n = k
			bp_nodes[k] = nd.root
			bp_xy[2 * k - 1] = sx
			bp_xy[2 * k] = sy
			last.sx, last.sy = sx, sy
		end
		if last.fr ~= fr then
			local k = bf_n + 1
			bf_n = k
			bf_nodes[k] = nd.spr
			bf_vals[k] = fr
			last.fr = fr
		end
		local hp_now = math.floor(u.hp or 0)
		if unit_hp[id] ~= nil and hp_now < unit_hp[id] then
			hit_tick[id] = tick
			nflashes = nflashes + 1
			shake_tick = tick
			zoom_tick = tick
		end
		unit_hp[id] = hp_now
		local fl = 0.0
		if hit_tick[id] ~= nil then
			fl = clampf(1.0 - (tick - hit_tick[id]) / FLASH_TICKS, 0.0, 1.0)
		end
		if last.fl ~= fl then   -- mat 建节点时缓存（原来每帧 spr.material 是属性 get + ObjBox 分配）
			local k = bs_n + 1
			bs_n = k
			bs_mats[k] = nd.mat
			bs_vals[k] = fl
			last.fl = fl
		end
		if parallax_on then
			-- 相位按 id（纯函数，确定性）；量化到 1/8 步 → 只有变了的单位才写
			local ph = (id % 8) * (TAU / 8)
			local yw = math.floor(math.sin(TAU * tick / PARALLAX_TICKS + ph) / PARALLAX_STEP + 0.5) * PARALLAX_STEP
			if last.yw ~= yw then
				local k = by_n + 1
				by_n = k
				by_mats[k] = nd.mat
				by_vals[k] = yw
				last.yw = yw
			end
		end
		local hp = (u.hp or 0) / math.max(1.0, u.max or 1)
		local hw = 28.0 * clampf(hp, 0.0, 1.0)
		if last.hw ~= hw then
			local k = bh_n + 1
			bh_n = k
			bh_nodes[k] = nd.fg   -- bg/fg 局部偏移建节点时固定，根移动就跟着走
			bh_xy[2 * k - 1] = hw
			bh_xy[2 * k] = 3.0
			last.hw = hw
		end
	end
	if bp_n > 0 then gs.bulk.set_vec2(bp_nodes, "position", bp_xy, bp_n) end
	if bf_n > 0 then gs.bulk.set_num(bf_nodes, "frame", bf_vals, bf_n) end
	if bh_n > 0 then gs.bulk.set_vec2(bh_nodes, "size", bh_xy, bh_n) end
	if bs_n > 0 then gs.bulk.set_shader(bs_mats, "flash", bs_vals, bs_n) end
	if by_n > 0 then gs.bulk.set_shader(by_mats, "yaw", by_vals, by_n) end
	if parallax_on and dframe_last ~= fr then
		-- 深度图按帧切（16 帧 atlas）：fr 变了才写一次，全单位同值
		dframe_last = fr
		for i = 1, #units do
			local nd = unit_nodes[math.floor(units[i].id)]
			if nd ~= nil then
				local k = bd_n + 1
				bd_n = k
				bd_mats[k] = nd.mat
				bd_vals[k] = fr
			end
		end
		if bd_n > 0 then gs.bulk.set_shader(bd_mats, "dframe", bd_vals, bd_n) end
		bd_n = 0
	end

	-- 3) 玩家本体/光晕/选中环
	if st.player then
		local ppos = gs.Vector2(OX + st.player.x * CELL, HUD_H + st.player.y * CELL)
		if player_light ~= nil then
			player_light.position = ppos
		end
		if player_dot ~= nil then
			player_dot.position = ppos
			local sel = st.selected
			local sel_pos = gs.Vector2(0, 0)
			local has_sel = false
			if type(sel) == "number" then
				for i = 1, #units do
					local u = units[i]
					if math.floor(u.id) == math.floor(sel) then
						sel_pos = gs.Vector2(OX + u.x * CELL, HUD_H + u.y * CELL)
						has_sel = true
						break
					end
				end
			end
			if dot_has_sel ~= has_sel or dot_sel_x ~= sel_pos.x or dot_sel_y ~= sel_pos.y
				or dot_px ~= ppos.x or dot_py ~= ppos.y then
				player_dot.has_sel = has_sel
				player_dot.sel_pos = sel_pos
				dot_has_sel, dot_sel_x, dot_sel_y = has_sel, sel_pos.x, sel_pos.y
				dot_px, dot_py = ppos.x, ppos.y
				player_dot.queue_redraw()
			end
		end

		-- 挥剑（纯表现量）：玩家在本 tick 之前 SWING_TICKS 内放过 ult/whirl 就播对应那帧。
		-- 事件来自 trace 的 ev（§12.10，按 ev.t 归位，不是按行号）；素材/事件缺就整段不动。
		if slash_spr ~= nil then
			local SWING = 16
			local st_tick = math.floor(tonumber(st.tick) or tick)
			local start = -1
			for back = 0, SWING - 1 do
				local tt = st_tick - back
				local l = evs_at[tt]
				if l then
					for i = 1, #l do
						local nm = l[i]
						if nm == "ult" or nm == "whirl" then
							start = tt
							break
						end
					end
				end
				if start >= 0 then
					break
				end
			end
			if start >= 0 then
				if slash_start ~= start then
					slash_start = start
					nslash = nslash + 1
				end
				local fr2 = math.min(SWING - 1, st_tick - start)
				-- 挥剑期间由骑士精灵充当玩家本体 → 把蓝圆点藏起来（否则圆圈盖在脸上看不清）
				if player_dot ~= nil and player_dot.visible then
					player_dot.visible = false
				end
				slash_spr.position = ppos
				if not slash_spr.visible then
					slash_spr.visible = true
				end
				if slash_frame ~= fr2 then
					slash_spr.frame = fr2
					slash_frame = fr2
				end
			else
				if slash_start >= 0 then
					slash_start = -1
					slash_frame = -1
				end
				if slash_spr.visible then
					slash_spr.visible = false
				end
				if player_dot ~= nil and not player_dot.visible then
					player_dot.visible = true
				end
			end
		end
	end

	-- 4) HUD 文本（tick 取 sim_state 的 tick：互动模式下投影 tick 恒为 0）
	if hud_label ~= nil and st.bases then
		local show_tick = math.floor(tonumber(st.tick) or tick)
		local txt = string.format("wave %d  res %d  baseL %d  baseR %d  tick %d",
			math.floor(st.wave or 0), math.floor(st.resource or 0),
			math.floor(st.bases.left), math.floor(st.bases.right), show_tick)
		if txt ~= hud_last_text then
			hud_label.text = txt
			hud_last_text = txt
		end
	end

	-- 5) 事件音/爆点
	local wave = math.floor(st.wave or 0)
	local res = math.floor(st.resource or 0)
	if wave > prev_wave then
		_play_sfx(sfx_wave)
	end
	if res > prev_res then
		_play_sfx(sfx_kill)
		fade_tick = tick
		shake_tick = tick
		if st.player then
			_emit_burst(gs.Vector2(OX + st.player.x * CELL, HUD_H + st.player.y * CELL), gs.Color(1.0, 0.85, 0.35, 1.0))
		end
	end
	prev_wave = wave
	prev_res = res

	-- 6) 相机抖动/缩放 + 全屏淡出
	if cam ~= nil then
		local sh = clampf(1.0 - (tick - shake_tick) / SHAKE_TICKS, 0.0, 1.0)
		cam_shake = 3.0 * sh * sh
		local ph = tick * 1.7
		local ox = math.sin(ph * 2.3) * cam_shake
		local oy = math.cos(ph * 3.1) * cam_shake
		if cam_last_ox ~= ox or cam_last_oy ~= oy then
			cam.offset = gs.Vector2(ox, oy)
			cam_last_ox, cam_last_oy = ox, oy
		end
		local zp = clampf(1.0 - (tick - zoom_tick) / ZOOM_TICKS, 0.0, 1.0)
		cam_zoom = 1.0 + 0.03 * zp * zp
		if cam_last_zoom ~= cam_zoom then
			cam.zoom = gs.Vector2(cam_zoom, cam_zoom)
			cam_last_zoom = cam_zoom
		end
	end
	if fx_anim ~= nil and fx_overlay ~= nil then
		local ft = clampf((tick - fade_tick) / FADE_TICKS, 0.0, 1.0)
		if tick - fade_tick < FADE_TICKS and fade_tick >= 0 then
			fx_anim.seek(ft * FADE_TICKS / 60.0, true)
			nfades = nfades + 1
			fade_seeked = true
		elseif fade_seeked then
			fx_anim.seek(FADE_TICKS / 60.0, true)
			fade_seeked = false
		end
	end
end

-- ---------- 每帧推进 ----------

function _on_post_draw()
	if #pending_shots > 0 then
		local shots = pending_shots
		pending_shots = {}
		for i = 1, #shots do
			_capture(shots[i])
		end
	end
end

function _process(delta)
	if pending_quit then
		pending_quit = false
		self.get_tree().quit(0)
		return
	end
	if done then
		return
	end
	frames = frames + 1
	if live then
		-- 互动模式：收外部命令 → 走一 tick → 投影 → 把当帧真值写回去
		_live_poll()
		live.g:step()
		states[1] = live.g:state()
		hashes[1] = live.g:hash()
		tick = 0
		sync_view()
		self.queue_redraw()
		_live_write_state()
		return
	end
	tick = tick + 1
	if tick >= #states then
		tick = #states - 1
	end
	sync_view()
	self.queue_redraw()
	local evs = steps_by_tick[tick] or {}
	for i = 1, #evs do
		local ev = evs[i]
		local cmd = ev.cmd
		if cmd == "state" then
			_write_state(ev.arg)
		elseif cmd == "shot" then
			pending_shots[#pending_shots + 1] = ev.arg
		end
	end
	if tick >= total_ticks then
		done = true
		pending_quit = true
	end
end

function _draw()
	draw_count = draw_count + 1
end

function _render_diag()
	local st = states[tick + 1] or {}
	return {
		frame = frames,
		cam = { ox = OX, oy = HUD_H, s = CELL, shake = cam_shake, zoom = cam_zoom },
		geom = { hudH = HUD_H, sprRows = 1, canvas = { w = 640, h = 360 } },
		sprites = sprites_loaded,
		nbframes = #tex,
		nparts = particles_emitted,
		npops = bursts,
		naudio = sfx_plays,
		nflash = nflashes,
		nfade = nfades,
		nslash = nslash,
		atkframes = atk_loaded,
		nunits = #_units_of(st),
		draws = draw_count,
	}
end

function _write_state(path)
	local st = states[tick + 1] or {}
	local h = hashes[tick + 1] or ""
	local obj = {
		schema_version = 1,
		engine = "godot",
		sim_state = st,
		sim_hash = h,
		render_diag = _render_diag(),
	}
	local f = io.open(path, "w")
	if not f then
		gs.error("写不了 state: " .. path)
		return
	end
	f:write(gs.json_stringify(obj))
	f:close()
	print(string.format("[godot] state %s tick=%d hash=%s", path, tick, h))
end

function _capture(path)
	local img = self.get_viewport().get_texture().get_image()
	img.save_png(path)
	print(string.format("[godot] shot %s tick=%d %dx%d", path, tick, img.get_width(), img.get_height()))
end

-- ---------- 入口 ----------

function _ready()
	local _b0 = os.clock()
	io.stdout:setvbuf("line")
	local trace_path = gs.singleton("OS").get_environment("TRACE")
	local plan_path = gs.singleton("OS").get_environment("PLAN")
	local live_dir = gs.singleton("OS").get_environment("ISO_LIVE")
	if live_dir ~= "" then
		-- 互动模式：不读 trace，内嵌 LuaJIT 自己跑 sim，外部进程像玩家一样发命令
		if _live_init(live_dir) ~= true then
			self.get_tree().quit(2)
			return
		end
		trace_path = ""
		plan_path = ""
	elseif trace_path == "" then
		gs.error("TRACE 未设置")
		self.get_tree().quit(2)
		return
	end
	local f = trace_path ~= "" and io.open(trace_path, "r") or nil
	if trace_path ~= "" and not f then
		gs.error("打不开 TRACE: " .. trace_path)
		self.get_tree().quit(2)
		return
	end
	if f then
	for line in f:lines() do
		line = line:match("^%s*(.-)%s*$")
		if line ~= "" then
			local obj = gs.json_parse(line)
			if type(obj) == "table" then
				states[#states + 1] = obj.sim_state
				hashes[#hashes + 1] = obj.sim_hash
				-- ev：自上一行以来新增的事件，**按事件自己的 t 归位**（不是按行号，§12.10）
				if type(obj.ev) == "table" then
					for i = 1, #obj.ev do
						local e = obj.ev[i]
						if type(e) == "table" then
							local et = math.floor(tonumber(e.t) or 0)
							local name = tostring(e.e or "")
							if name ~= "" then
								local l = evs_at[et]
								if not l then l = {}; evs_at[et] = l end
								l[#l + 1] = name
							end
						end
					end
				end
			end
		end
	end
	f:close()
	end
	print("[boot] trace_parse=" .. tostring(math.floor((os.clock()-_b0)*1000)) .. "ms lines=" .. #states)
	local _b1 = os.clock()
	if plan_path ~= "" then
		local pf = io.open(plan_path, "r")
		if pf then
			local txt = pf:read("*a")
			pf:close()
			local p = gs.json_parse(txt)
			if type(p) == "table" then
				total_ticks = math.floor(tonumber(p.total_ticks) or 0)
				for _, s in ipairs(p.steps or {}) do
					local t = math.floor(s.tick)
					local l = steps_by_tick[t]
					if not l then
						l = {}
						steps_by_tick[t] = l
					end
					l[#l + 1] = s
				end
			end
		end
	end
	print("[boot] plan_parse=" .. tostring(math.floor((os.clock()-_b1)*1000)) .. "ms")
	if total_ticks <= 0 then
		total_ticks = #states - 1
	end

	local ps = gs.singleton("ProjectSettings")
	-- 走路帧：优先新素材 godot/assets/knight_walk16/（16 帧 96x160，luajit tests/slice.lua 切的），
	-- 拿不到就回退老的 4 帧 —— 缺素材不许崩（和 ffi_native 的回退纪律一样）。
	local function load_frames(dir_fmt, n)
		local got = 0
		for i = 0, n - 1 do
			local p = string.format(dir_fmt, i)
			local img = gs.new("Image")
			local err = img.load(ps.globalize_path(p))
			if err == 0 then
				local t = gs.new("ImageTexture")
				t.set_image(img)
				tex[#tex + 1] = t
				sprites_loaded = sprites_loaded + 1
				got = got + 1
			end
		end
		return got
	end
	local ngot = load_frames("res://assets/knight_walk16/knight_%d.png", 16)
	if ngot == 0 then
		ngot = load_frames("res://assets/knight_walk_%d.png", 4)
		walk_frames_src = "legacy4"
	else
		walk_frames_src = "knight_walk16"
	end
	if os.getenv("ISO_TURN") == "1" then
		-- 路线② 多视角：0°(已加载) → 22° → 34° → 67° → 90°，各 16 帧顺排进同一个表
		local got, break_views = 1, false
		if load_frames("res://assets/knight_walk16_22/knt22_%d.png", 16) == 16 then got = got + 1 else break_views = true end
		if not break_views and load_frames("res://assets/knight_walk16_34/knt34_%d.png", 16) == 16 then got = got + 1 else break_views = true end
		if not break_views and load_frames("res://assets/knight_walk16_67/knt67_%d.png", 16) == 16 then got = got + 1 else break_views = true end
		if not break_views and load_frames("res://assets/knight_walk16_front/kntfr_%d.png", 16) == 16 then got = got + 1 else break_views = true end
		if not break_views and got == 5 then turn_views = 5 end
	end
	frames_res = _make_frames()

	-- 挥剑帧（16 帧 96x160）：拿不到就整段跳过（atk_frames 为 nil，只画圆点）
	local function load_group(fmt, n, into)
		local got = 0
		for i = 0, n - 1 do
			local img = gs.new("Image")
			local err = img.load(ps.globalize_path(string.format(fmt, i)))
			if err == 0 then
				local t = gs.new("ImageTexture")
				t.set_image(img)
				into[#into + 1] = t
				got = got + 1
			end
		end
		return got
	end
	atk_loaded = load_group("res://assets/knight_attack16/knight_atk_%d.png", 16, atk_tex)
	if atk_loaded > 0 then
		atk_frames = _make_frames_of(atk_tex, false)
	end
	-- 深度图（路线① 2.5D 视差）：拿不到就整段关掉（parallax_on=false → 老闪白 shader）
	if os.getenv("ISO_PARALLAX") ~= "0" then
		local dimg = gs.new("Image")
		-- 优先 16 帧深度 atlas（4x4，逐帧对齐姿势）；没有就退回单张 depth.png
		if dimg.load(ps.globalize_path("res://assets/knight_walk16/depth_atlas.png")) == 0 then
			depth_tex = gs.new("ImageTexture")
			depth_tex.set_image(dimg)
			depth_grid = 4
			parallax_on = true
		elseif dimg.load(ps.globalize_path("res://assets/knight_walk16/depth.png")) == 0 then
			depth_tex = gs.new("ImageTexture")
			depth_tex.set_image(dimg)
			depth_grid = 1
			parallax_on = true
		end
	end
	_build_scene()
	gs.connect(gs.singleton("RenderingServer"), "frame_post_draw", _on_post_draw)
	local nsteps = 0
	for _ in pairs(steps_by_tick) do
		nsteps = nsteps + 1
	end
	print(string.format("[godot] tick0..%d  steps=%d  sprites=%d  walk=%s parallax=%s turn=%s",
		total_ticks, nsteps, sprites_loaded, tostring(walk_frames_src),
		parallax_on and ("on/" .. depth_grid .. "x" .. depth_grid) or "off",
		turn_views > 1 and ("multi" .. turn_views) or "off"))
	print("[boot] total=" .. tostring(math.floor((os.clock()-_b0)*1000)) .. "ms")
end

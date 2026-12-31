extends Node2D
# L2 渲染适配器（Godot 4.8）—— 无状态投影器
# 只读 L0 产出的 trace.jsonl（逐 tick 的 sim_state）按 tick 投影成画面；
# 不在 GDScript 里写任何玩法规则（不许 pick/goto/冷却在这里重算）。
#
# 用的是引擎的真节点（不是一块 immediate-mode 画布）：
#   TileMapLayer + TileSet + TileSetAtlasSource   棋盘格
#   AnimatedSprite2D + SpriteFrames               单位（帧号仍由 L0 的 tick 推，pause 掉自身计时）
#   ColorRect                                     血条（Control 节点）
#   PointLight2D + GradientTexture2D              玩家光晕（2D 光照）
#   GPUParticles2D + ParticleProcessMaterial      技能/击杀爆点（use_fixed_seed，可复现）
#   AudioStreamPlayer + AudioStreamWAV            刷波/击杀音（程序生成 PCM）
#   CanvasLayer + Label                            HUD
# 状态一律来自 trace：位置/血量/帧号都由 tick 决定，不靠节点物理或真实时间，
# 所以固定帧率下逐帧可复现（门禁 visual 的 SSIM 才稳）。
#
# 环境变量：
#   TRACE  trace.jsonl 路径（must）
#   PLAN   plan.json 路径（steps: cmd/tick/arg）
#   OUT    产物目录（相对路径基准；state:/shot: 的 arg 原样就是路径）
#   ISO_AUDIO=0  关掉音效（无声卡/排错用）
#
# 单步时序（design.md §4.1）：apply_input(tick)→sim_step(tick)→sync_view()→emit_state()→capture_shot()
# 这里 apply/sim 已经由 L0 做完，本层只做 sync_view → emit_state → capture_shot。

const COLS := 10
const ROWS := 8
const HUD_H := 40
const CELL := 40.0
const OX := 120.0
const CELL_I := 40
const SPR_W := 32.0      # 单位贴图投影到画布的尺寸（原 96x160 → 32x53）
const SPR_H := 53.0

# 引擎能力（②）：Shader 受击闪白 / Camera2D 抖动缩放 / AnimationPlayer 淡出
# 全部由 tick 驱动（不看 real time / 不 randf），所以逐帧可复现。
const FLASH_TICKS := 6      # 受击闪白持续多少 tick
const SHAKE_TICKS := 10     # 相机抖动衰减窗口
const ZOOM_TICKS := 14      # 相机缩放脉冲窗口
const FADE_TICKS := 15      # 全屏闪白淡出（AnimationPlayer 0.25s @60fps）
const FLASH_SHADER := "shader_type canvas_item;\nuniform float flash : hint_range(0.0, 1.0) = 0.0;\nvoid fragment() {\n\tvec4 c = texture(TEXTURE, UV);\n\tc.rgb = mix(c.rgb, vec3(1.0, 0.96, 0.86), flash);\n\tCOLOR = c * COLOR;\n}\n"

var states: Array = []        # tick -> sim_state
var hashes: Array = []        # tick -> sim_hash
var steps_by_tick: Dictionary = {}
var total_ticks := 0
var tick := 0
var frames := 0
var tex: Array = []           # Texture2D 列表
var frames_res: SpriteFrames = null
var sprites_loaded := 0
var outdir := "."
var done := false
var draw_count := 0
var bursts := 0
var sfx_plays := 0
var particles_emitted := 0

# 节点
var board: TileMapLayer
var units_root: Node2D
var unit_nodes: Dictionary = {}    # id -> {spr: AnimatedSprite2D, bg: ColorRect, fg: ColorRect}
var player_light: PointLight2D
var player_dot: Node2D
var burst: GPUParticles2D
var sfx: AudioStreamPlayer
var sfx_wave: AudioStreamWAV
var sfx_kill: AudioStreamWAV
var hud: CanvasLayer
var hud_label: Label

var prev_wave := 0
var prev_res := 0

# ② 新引擎能力的状态（全部是 tick 的函数）
var unit_hp: Dictionary = {}       # id -> 上一 tick 的 hp（判受击）
var hit_tick: Dictionary = {}      # id -> 受击 tick（Shader flash 衰减）
var flash_shader: Shader = null
var cam: Camera2D = null
var shake_tick := -999             # 最近一次抖动触发的 tick
var zoom_tick := -999              # 最近一次缩放脉冲触发的 tick
var fx_layer: CanvasLayer = null   # 全屏闪白淡出（AnimationPlayer 驱动）
var fx_overlay: ColorRect = null
var fx_anim: AnimationPlayer = null
var fade_tick := -999
var nflashes := 0
var nfades := 0
var cam_shake := 0.0
var cam_zoom := 1.0

func _ready() -> void:
	var trace_path := OS.get_environment("TRACE")
	var plan_path := OS.get_environment("PLAN")
	if trace_path == "":
		push_error("TRACE 未设置")
		get_tree().quit(2)
		return
	var f := FileAccess.open(trace_path, FileAccess.READ)
	if f == null:
		push_error("打不开 TRACE: " + trace_path)
		get_tree().quit(2)
		return
	while not f.eof_reached():
		var line := f.get_line().strip_edges()
		if line == "":
			continue
		var obj = JSON.parse_string(line)
		if obj == null:
			continue
		states.append(obj["sim_state"])
		hashes.append(obj["sim_hash"])
	f.close()
	if plan_path != "":
		var pf := FileAccess.open(plan_path, FileAccess.READ)
		if pf != null:
			var p = JSON.parse_string(pf.get_as_text())
			pf.close()
			if p != null:
				total_ticks = int(p.get("total_ticks", 0))
				for st in p.get("steps", []):
					var t := int(st["tick"])
					if not steps_by_tick.has(t):
						steps_by_tick[t] = []
					steps_by_tick[t].append(st)
	if total_ticks <= 0:
		total_ticks = states.size() - 1
	# 贴图（走 Image.load_from_file，不依赖 --import 生成的 .import）
	for i in range(4):
		var p := "res://assets/knight_walk_%d.png" % i
		var img := Image.load_from_file(ProjectSettings.globalize_path(p))
		if img != null:
			tex.append(ImageTexture.create_from_image(img))
			sprites_loaded += 1
	frames_res = _make_frames()
	_build_scene()
	print("[godot] tick0..%d  steps=%d  sprites=%d" % [total_ticks, steps_by_tick.size(), sprites_loaded])

# ---------- 场景搭建（全用引擎节点） ----------

func _make_frames() -> SpriteFrames:
	var sf := SpriteFrames.new()
	sf.set_animation_speed("default", 8.0)
	sf.set_animation_loop("default", true)
	for t in tex:
		sf.add_frame("default", t)
	return sf

func _make_tileset() -> TileSet:
	# 程序生成一块 40x40 的格砖（底色 + 四边线），包成 TileSetAtlasSource
	var img := Image.create(CELL_I, CELL_I, false, Image.FORMAT_RGBA8)
	img.fill(Color(0.10, 0.11, 0.15))
	var line := Color(0.20, 0.22, 0.28)
	for x in range(CELL_I):
		img.set_pixel(x, 0, line)
		img.set_pixel(x, CELL_I - 1, line)
	for y in range(CELL_I):
		img.set_pixel(0, y, line)
		img.set_pixel(CELL_I - 1, y, line)
	var tile_tex := ImageTexture.create_from_image(img)
	var ts := TileSet.new()
	ts.tile_size = Vector2i(CELL_I, CELL_I)
	var src := TileSetAtlasSource.new()
	src.texture = tile_tex
	src.texture_region_size = Vector2i(CELL_I, CELL_I)
	src.create_tile(Vector2i(0, 0))
	ts.add_source(src, 0)
	return ts

func _make_dot_tex() -> ImageTexture:
	# 8x8 白色圆点（粒子贴图；纯程序生成，不进资源管线）
	var img := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	img.fill(Color(0, 0, 0, 0))
	for y in range(8):
		for x in range(8):
			var d: float = Vector2(x - 3.5, y - 3.5).length()
			if d <= 3.6:
				var a: float = clampf(1.0 - d / 3.6, 0.0, 1.0)
				img.set_pixel(x, y, Color(1, 1, 1, a))
	return ImageTexture.create_from_image(img)

func _make_glow_tex() -> GradientTexture2D:
	var g := Gradient.new()
	g.set_color(0, Color(1, 1, 1, 1))
	g.set_color(1, Color(1, 1, 1, 0))
	var gt := GradientTexture2D.new()
	gt.gradient = g
	gt.width = 128
	gt.height = 128
	gt.fill = GradientTexture2D.FILL_RADIAL
	gt.fill_from = Vector2(0.5, 0.5)
	gt.fill_to = Vector2(0.5, 0.0)
	return gt

func _make_wav(freq: float, secs: float, vol: float) -> AudioStreamWAV:
	# 程序生成正弦 beep（PCM16 单声道）——不依赖任何音频资源文件
	var rate := 22050
	var n := int(rate * secs)
	var data := PackedByteArray()
	data.resize(n * 2)
	for i in range(n):
		var tt := float(i) / float(rate)
		var env: float = 1.0 - float(i) / float(n)
		var v := sin(TAU * freq * tt) * vol * env
		var s := int(clampf(v, -1.0, 1.0) * 32767.0)
		data.encode_s16(i * 2, s)
	var wav := AudioStreamWAV.new()
	wav.format = AudioStreamWAV.FORMAT_16_BITS
	wav.mix_rate = rate
	wav.stereo = false
	wav.data = data
	return wav

func _build_scene() -> void:
	# 背景色（清屏色）
	RenderingServer.set_default_clear_color(Color(0.07, 0.08, 0.11))

	# 相机：所有世界节点在它之下；位置=视口中心（zoom 1.0 时与无相机等价）
	cam = Camera2D.new()
	cam.name = "Cam"
	cam.position = Vector2(320, 180)
	cam.zoom = Vector2(1.0, 1.0)
	cam.ignore_rotation = true
	add_child(cam)
	cam.make_current()

	# 受击闪白用的 Shader（每个单位一份 ShaderMaterial，uniform flash 由 tick 推）
	flash_shader = Shader.new()
	flash_shader.code = FLASH_SHADER

	# 棋盘：真 TileMapLayer + TileSet
	board = TileMapLayer.new()
	board.name = "Board"
	board.position = Vector2(OX, HUD_H)
	board.tile_set = _make_tileset()
	for cy in range(ROWS):
		for cx in range(COLS):
			board.set_cell(Vector2i(cx, cy), 0, Vector2i(0, 0), 0)
	add_child(board)

	# 单位容器（子节点在 sync_view 里按状态增删）
	units_root = Node2D.new()
	units_root.name = "Units"
	add_child(units_root)

	# 玩家本体 + 选中环（子节点，画在棋盘之上）
	player_dot = Node2D.new()
	player_dot.name = "PlayerDot"
	player_dot.set_script(load("res://player_dot.gd"))
	add_child(player_dot)

	# 玩家光晕：PointLight2D + 径向渐变贴图
	player_light = PointLight2D.new()
	player_light.name = "PlayerLight"
	player_light.texture = _make_glow_tex()
	player_light.texture_scale = 0.55
	player_light.color = Color(0.55, 0.72, 1.0)
	player_light.energy = 1.1
	add_child(player_light)

	# 爆点：GPUParticles2D（固定种子 → 可复现）
	burst = GPUParticles2D.new()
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
	var pm := ParticleProcessMaterial.new()
	pm.emission_shape = ParticleProcessMaterial.EMISSION_SHAPE_SPHERE
	pm.emission_sphere_radius = 6.0
	pm.direction = Vector3(0.0, -1.0, 0.0)
	pm.spread = 180.0
	pm.initial_velocity_min = 40.0
	pm.initial_velocity_max = 95.0
	pm.gravity = Vector3(0.0, 140.0, 0.0)
	pm.scale_min = 0.6
	pm.scale_max = 1.4
	pm.color = Color(1.0, 0.85, 0.35, 1.0)
	burst.process_material = pm
	add_child(burst)

	# 音效（ISO_AUDIO=0 可关）
	if OS.get_environment("ISO_AUDIO") != "0":
		sfx_wave = _make_wav(660.0, 0.12, 0.28)
		sfx_kill = _make_wav(220.0, 0.10, 0.24)
		sfx = AudioStreamPlayer.new()
		sfx.name = "Sfx"
		sfx.volume_db = -6.0
		add_child(sfx)

	# HUD：CanvasLayer + ColorRect 底 + Label
	hud = CanvasLayer.new()
	hud.name = "Hud"
	hud.layer = 1
	add_child(hud)
	var hud_bg := ColorRect.new()
	hud_bg.color = Color(0.12, 0.14, 0.18)
	hud_bg.position = Vector2(0, 0)
	hud_bg.size = Vector2(640, HUD_H)
	hud.add_child(hud_bg)
	hud_label = Label.new()
	hud_label.position = Vector2(8, 8)
	hud_label.add_theme_font_size_override("font_size", 14)
	hud_label.add_theme_color_override("font_color", Color(0.9, 0.92, 0.96))
	hud.add_child(hud_label)

	# 全屏闪白淡出：AnimationPlayer 驱动 ColorRect.modulate:a（0.25s）
	# 动画本身由 tick 定位（play→pause→seek），不看 delta，所以逐帧可复现。
	fx_layer = CanvasLayer.new()
	fx_layer.name = "Fx"
	fx_layer.layer = 2
	add_child(fx_layer)
	fx_overlay = ColorRect.new()
	fx_overlay.name = "Overlay"
	fx_overlay.color = Color(1.0, 0.95, 0.8, 1.0)
	fx_overlay.position = Vector2.ZERO
	fx_overlay.size = Vector2(640, 360)
	fx_overlay.modulate = Color(1, 1, 1, 0)
	fx_overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
	fx_layer.add_child(fx_overlay)
	var anim := Animation.new()
	anim.length = float(FADE_TICKS) / 60.0
	anim.loop_mode = Animation.LOOP_NONE
	var tr := anim.add_track(Animation.TYPE_VALUE)
	anim.track_set_path(tr, NodePath("Overlay:modulate:a"))
	anim.track_insert_key(tr, 0.0, 1.0)
	anim.track_insert_key(tr, float(FADE_TICKS) / 60.0, 0.0)
	var lib := AnimationLibrary.new()
	lib.add_animation("fade", anim)
	fx_anim = AnimationPlayer.new()
	fx_anim.name = "FxAnim"
	fx_anim.root_node = NodePath("..")
	fx_anim.add_animation_library("", lib)
	fx_layer.add_child(fx_anim)
	fx_anim.play("fade")
	fx_anim.pause()
	fx_anim.seek(anim.length, true)

# ---------- 投影 ----------

func _units_of(st: Dictionary) -> Array:
	# sim 空表可能是 {}（Lua 空表）也可能是 []，两种都吃
	var u = st.get("units", [])
	if u is Array:
		return u
	return []

func _get_unit_node(id: int) -> Dictionary:
	if unit_nodes.has(id):
		return unit_nodes[id]
	var spr := AnimatedSprite2D.new()
	spr.name = "Unit%d" % id
	spr.sprite_frames = frames_res
	spr.centered = true
	spr.scale = Vector2(SPR_W / 96.0, SPR_H / 160.0)
	var mat := ShaderMaterial.new()
	mat.shader = flash_shader
	mat.set_shader_parameter("flash", 0.0)
	spr.material = mat
	spr.play("default")
	spr.pause()               # 帧号由 L0 的 tick 推，不让动画自己走（确定性）
	units_root.add_child(spr)
	var bg := ColorRect.new()
	bg.color = Color(0.20, 0.20, 0.20)
	bg.size = Vector2(28, 3)
	units_root.add_child(bg)
	var fg := ColorRect.new()
	fg.color = Color(0.35, 0.85, 0.45)
	fg.size = Vector2(28, 3)
	units_root.add_child(fg)
	var nd := { "spr": spr, "bg": bg, "fg": fg }
	unit_nodes[id] = nd
	return nd

func _emit_burst(pos: Vector2, col: Color) -> void:
	if burst == null:
		return
	var pm = burst.process_material
	if pm is ParticleProcessMaterial:
		(pm as ParticleProcessMaterial).color = col
	burst.position = pos
	burst.restart()
	burst.emitting = true
	bursts += 1
	particles_emitted += burst.amount

func _play_sfx(w: AudioStreamWAV) -> void:
	if sfx == null or w == null:
		return
	sfx.stream = w
	sfx.play()
	sfx_plays += 1

func sync_view() -> void:
	var st: Dictionary = states[tick] if tick < states.size() else {}
	var units := _units_of(st)

	# 1) 本 tick 消失的单位 → 爆点（贴图/节点收掉）
	var alive := {}
	for u in units:
		alive[int(u["id"])] = true
	for id in unit_nodes.keys():
		if not alive.has(id):
			var nd: Dictionary = unit_nodes[id]
			var spr: AnimatedSprite2D = nd["spr"]
			_emit_burst(spr.position + Vector2(0, 10), Color(0.55, 0.85, 1.0))
			spr.queue_free()
			(nd["bg"] as ColorRect).queue_free()
			(nd["fg"] as ColorRect).queue_free()
			unit_nodes.erase(id)

	# 2) 单位投影：AnimatedSprite2D 的位置/帧号全由 state + tick 推
	for u in units:
		var id := int(u["id"])
		var nd := _get_unit_node(id)
		var sx: float = OX + float(u["x"]) * CELL
		var sy: float = HUD_H + float(u["y"]) * CELL
		var spr: AnimatedSprite2D = nd["spr"]
		spr.position = Vector2(sx, sy - 29.5)
		spr.frame = int(tick / 8) % max(1, tex.size())
		# 受击：hp 掉了就记 tick（Shader 闪白由 tick 衰减，不看 delta）
		var hp_now := int(u.get("hp", 0))
		if unit_hp.has(id) and hp_now < int(unit_hp[id]):
			hit_tick[id] = tick
			nflashes += 1
			shake_tick = tick
			zoom_tick = tick
		unit_hp[id] = hp_now
		var fl := 0.0
		if hit_tick.has(id):
			fl = clampf(1.0 - float(tick - int(hit_tick[id])) / float(FLASH_TICKS), 0.0, 1.0)
		var mat := spr.material
		if mat is ShaderMaterial:
			(mat as ShaderMaterial).set_shader_parameter("flash", fl)
		var bg: ColorRect = nd["bg"]
		var fg: ColorRect = nd["fg"]
		bg.position = Vector2(sx - 14, sy - 4)
		fg.position = Vector2(sx - 14, sy - 4)
		var hp: float = float(u.get("hp", 0)) / max(1.0, float(u.get("max", 1)))
		fg.size = Vector2(28.0 * clampf(hp, 0.0, 1.0), 3.0)

	# 3) 玩家本体/光晕/选中环跟人
	if st.has("player"):
		var ppos := Vector2(OX + float(st["player"]["x"]) * CELL,
			HUD_H + float(st["player"]["y"]) * CELL)
		if player_light != null:
			player_light.position = ppos
		if player_dot != null:
			player_dot.position = ppos
			var sel = st.get("selected", null)
			var sel_pos := Vector2.ZERO
			var has_sel := false
			if sel != null:
				for u in units:
					if int(u["id"]) == int(sel):
						sel_pos = Vector2(OX + float(u["x"]) * CELL, HUD_H + float(u["y"]) * CELL)
						has_sel = true
						break
			player_dot.has_sel = has_sel
			player_dot.sel_pos = sel_pos
			player_dot.queue_redraw()

	# 4) HUD 文本（Label 节点）
	if hud_label != null and st.has("bases"):
		hud_label.text = "wave %d  res %d  baseL %d  baseR %d  tick %d" % [
			int(st.get("wave", 0)), int(st.get("resource", 0)),
			int(st["bases"]["left"]), int(st["bases"]["right"]), tick]

	# 5) 事件音/爆点（只看 state 的变化，不重算逻辑）
	var wave := int(st.get("wave", 0))
	var res := int(st.get("resource", 0))
	if wave > prev_wave:
		_play_sfx(sfx_wave)
	if res > prev_res:
		_play_sfx(sfx_kill)
		fade_tick = tick          # 击杀 → 全屏闪白淡出（AnimationPlayer 定位在 0）
		shake_tick = tick
		if st.has("player"):
			_emit_burst(Vector2(OX + float(st["player"]["x"]) * CELL,
				HUD_H + float(st["player"]["y"]) * CELL), Color(1.0, 0.85, 0.35, 1.0))
	prev_wave = wave
	prev_res = res

	# 6) 相机抖动/缩放 + 全屏淡出：全部是 tick 的纯函数（不看 delta）
	if cam != null:
		var sh := clampf(1.0 - float(tick - shake_tick) / float(SHAKE_TICKS), 0.0, 1.0)
		cam_shake = 3.0 * sh * sh
		var ph := float(tick) * 1.7
		cam.offset = Vector2(sin(ph * 2.3), cos(ph * 3.1)) * cam_shake
		var zp := clampf(1.0 - float(tick - zoom_tick) / float(ZOOM_TICKS), 0.0, 1.0)
		cam_zoom = 1.0 + 0.03 * zp * zp
		cam.zoom = Vector2(cam_zoom, cam_zoom)
	if fx_anim != null and fx_overlay != null:
		var ft := clampf(float(tick - fade_tick) / float(FADE_TICKS), 0.0, 1.0)
		if tick - fade_tick < FADE_TICKS and fade_tick >= 0:
			fx_anim.seek(ft * float(FADE_TICKS) / 60.0, true)
			nfades += 1
		else:
			fx_anim.seek(float(FADE_TICKS) / 60.0, true)

# ---------- 每帧推进 ----------

func _process(_delta: float) -> void:
	if done:
		return
	frames += 1
	tick += 1
	if tick >= states.size():
		tick = states.size() - 1
	sync_view()
	queue_redraw()
	var evs: Array = steps_by_tick.get(tick, [])
	for ev in evs:
		var cmd: String = ev["cmd"]
		if cmd == "state":
			_write_state(ev["arg"])
		elif cmd == "shot":
			await _capture(ev["arg"])
	if tick >= total_ticks:
		done = true
		await get_tree().process_frame
		get_tree().quit(0)

func _draw() -> void:
	# 根节点自己不再画东西：玩家/选中环是 PlayerDot 子节点（父 _draw 会被 TileMapLayer 盖住）
	draw_count += 1

func _render_diag() -> Dictionary:
	var st: Dictionary = states[tick] if tick < states.size() else {}
	return {
		"frame": frames,
		"cam": {"ox": OX, "oy": HUD_H, "s": CELL, "shake": cam_shake, "zoom": cam_zoom},
		"geom": {"hudH": HUD_H, "sprRows": 1, "canvas": {"w": 640, "h": 360}},
		"sprites": sprites_loaded,
		"nbframes": tex.size(),
		"nparts": particles_emitted,
		"npops": bursts,
		"naudio": sfx_plays,
		"nflash": nflashes,
		"nfade": nfades,
		"nunits": _units_of(st).size(),
		"draws": draw_count,
	}

func _write_state(path: String) -> void:
	var st = states[tick] if tick < states.size() else {}
	var h: String = hashes[tick] if tick < hashes.size() else ""
	var obj := {
		"schema_version": 1,
		"engine": "godot",
		"sim_state": st,
		"sim_hash": h,
		"render_diag": _render_diag(),
	}
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f == null:
		push_error("写不了 state: " + path)
		return
	f.store_string(JSON.stringify(obj))
	f.close()
	print("[godot] state %s tick=%d hash=%s" % [path, tick, h])

func _capture(path: String) -> void:
	await RenderingServer.frame_post_draw
	var img := get_viewport().get_texture().get_image()
	img.save_png(path)
	print("[godot] shot %s tick=%d %dx%d" % [path, tick, img.get_width(), img.get_height()])

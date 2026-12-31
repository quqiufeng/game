extends Node2D
# L2 渲染适配器（Godot 4.8）—— 无状态投影器
# 只读 L0 产出的 trace.jsonl（逐 tick 的 sim_state）按 tick 投影成画面；
# 不在 GDScript 里写任何玩法规则（不许 pick/goto/冷却在这里重算）。
#
# 环境变量：
#   TRACE  trace.jsonl 路径（must）
#   PLAN   plan.json 路径（steps: cmd/tick/arg）
#   OUT    产物目录（相对路径基准；state:/shot: 的 arg 原样就是路径）
#
# 单步时序（design.md §4.1）：apply_input(tick)→sim_step(tick)→sync_view()→emit_state()→capture_shot()
# 这里 apply/sim 已经由 L0 做完，本层只做 sync_view → emit_state → capture_shot。

const COLS := 10
const ROWS := 8
const HUD_H := 40
const CELL := 40.0
const OX := 120.0

var states: Array = []        # tick -> sim_state
var hashes: Array = []        # tick -> sim_hash
var steps_by_tick: Dictionary = {}
var total_ticks := 0
var tick := 0
var frames := 0
var tex: Array = []
var sprites_loaded := 0
var outdir := "."
var done := false
var draw_count := 0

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
	print("[godot] tick0..%d  steps=%d  sprites=%d" % [total_ticks, steps_by_tick.size(), sprites_loaded])

func _process(_delta: float) -> void:
	if done:
		return
	frames += 1
	tick += 1
	if tick >= states.size():
		tick = states.size() - 1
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
	draw_count += 1
	draw_rect(Rect2(0, 0, 640, 360), Color(0.07, 0.08, 0.11))
	# 棋盘
	for cx in range(COLS + 1):
		draw_line(Vector2(OX + cx * CELL, HUD_H), Vector2(OX + cx * CELL, HUD_H + ROWS * CELL), Color(0.20, 0.22, 0.28), 1.0)
	for cy in range(ROWS + 1):
		draw_line(Vector2(OX, HUD_H + cy * CELL), Vector2(OX + COLS * CELL, HUD_H + cy * CELL), Color(0.20, 0.22, 0.28), 1.0)
	# HUD
	draw_rect(Rect2(0, 0, 640, HUD_H), Color(0.12, 0.14, 0.18))
	var st: Dictionary = states[tick] if tick < states.size() else {}
	if st.has("bases"):
		var f := ThemeDB.fallback_font
		var txt := "wave %d  res %d  baseL %d  baseR %d  tick %d" % [
			int(st.get("wave", 0)), int(st.get("resource", 0)),
			int(st["bases"]["left"]), int(st["bases"]["right"]), tick]
		draw_string(f, Vector2(8, 26), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, 14, Color(0.9, 0.92, 0.96))
	# 单位（贴图动画，帧由 tick 推）
	for u in _units_of(st):
		var sx: float = OX + float(u["x"]) * CELL
		var sy: float = HUD_H + float(u["y"]) * CELL
		if tex.size() > 0:
			var fi: int = int(tick / 8) % tex.size()
			draw_texture_rect(tex[fi], Rect2(sx - 16, sy - 56, 32, 53), false)
		else:
			draw_rect(Rect2(sx - 12, sy - 24, 24, 24), Color(0.85, 0.30, 0.30))
		draw_rect(Rect2(sx - 14, sy - 4, 28, 3), Color(0.2, 0.2, 0.2))
		var hp: float = float(u.get("hp", 0)) / max(1.0, float(u.get("max", 1)))
		draw_rect(Rect2(sx - 14, sy - 4, 28 * hp, 3), Color(0.35, 0.85, 0.45))
	# 选中环
	var sel = st.get("selected", null)
	if sel != null:
		for u in _units_of(st):
			if int(u["id"]) == int(sel):
				var sx2: float = OX + float(u["x"]) * CELL
				var sy2: float = HUD_H + float(u["y"]) * CELL
				draw_arc(Vector2(sx2, sy2), 20.0, 0.0, TAU, 24, Color(1.0, 0.85, 0.3), 2.0)
	# 玩家
	if st.has("player"):
		var px: float = OX + float(st["player"]["x"]) * CELL
		var py: float = HUD_H + float(st["player"]["y"]) * CELL
		draw_circle(Vector2(px, py), 13.0, Color(0.28, 0.55, 0.95))
		draw_arc(Vector2(px, py), 13.0, 0.0, TAU, 20, Color(0.85, 0.92, 1.0), 2.0)

func _units_of(st: Dictionary) -> Array:
	# sim 空表可能是 {}（Lua 空表）也可能是 []，两种都吃
	var u = st.get("units", [])
	if u is Array:
		return u
	return []

func _render_diag() -> Dictionary:
	var st: Dictionary = states[tick] if tick < states.size() else {}
	return {
		"frame": frames,
		"cam": {"ox": OX, "oy": HUD_H, "s": CELL},
		"geom": {"hudH": HUD_H, "sprRows": 1, "canvas": {"w": 640, "h": 360}},
		"sprites": sprites_loaded,
		"nbframes": tex.size(),
		"nparts": 0, "npops": 0,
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

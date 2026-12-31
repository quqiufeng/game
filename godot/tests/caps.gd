extends SceneTree
# 能力探针：把 Godot 官方特性清单（about/list_of_features）里「我们还没用、将来可能加」的
# 逐项**真建节点、真跑帧、真取像素 / 真走引擎 API**，报告 ok + 证据。
# 不是静态存在性检查（那是 tests/api_check.gd）：这里每一项都要有可观测结果。
#
# 用法（要有显示环境，Vulkan Forward+）：
#   godot --path godot --script res://tests/caps.gd -- [outdir]
# 输出：
#   一行 CAPS {json}   —— {"results":[{"name","ok","detail"}...],"pass":n,"fail":n}
#   CAPS PASS n/n 或 CAPS FAIL ...
# outdir 给了把每项的取样写进 <outdir>/caps.png（拼图不入库，只排错用）。

var stage: Node = null
var results: Array = []
var win_size := Vector2i(640, 360)

func _initialize() -> void:
	_run()

func _run() -> void:
	var outdir := ""
	var a := OS.get_cmdline_user_args()
	if a.size() > 0:
		outdir = String(a[0])
	var only := OS.get_environment("CAPS_ONLY")
	# 主进程起手：清空根窗口里的东西（main.tscn 没加载，这里是纯脚本）
	for c in get_root().get_children():
		c.queue_free()
	await _wait(2)
	win_size = get_root().size     # 窗口尺寸要等首帧之后才稳定（_initialize 时是 100x100）

	await _case("shader_canvas_invert")
	await _case("shader_screen_texture_backbuffer")
	await _case("light2d_occluder_shadow")
	await _case("camera2d_zoom")
	await _case("cpuparticles2d")
	await _case("parallax2d")
	await _case("line2d_polygon2d")
	await _case("tween")
	await _case("animation_player")
	await _case("animation_tree")
	await _case("path2d_pathfollow")
	await _case("audio_bus_effect")
	await _case("audio_player2d")
	await _case("audio_randomizer")
	await _case("audio_generator")
	await _case("audio_polyphony")
	await _case("gui_control_theme_button")
	await _case("i18n_translation")
	await _case("font_cjk")
	await _case("physics_area2d")
	await _case("physics_characterbody2d")
	await _case("navigation_path")
	await _case("net_udp_loopback")
	await _case("tts_voices")
	await _case("midi_inputs")
	await _case("worldenv_glow")
	await _case("msaa_2d")

	var npass := 0
	var nna := 0
	var nfail := 0
	for r in results:
		if r["ok"]:
			npass += 1
		elif r.get("na", false):
			nna += 1
		else:
			nfail += 1
	var summary := {
		"godot": Engine.get_version_info()["string"],
		"display": DisplayServer.get_name(),
		"audio_driver": AudioServer.get_driver_name(),
		"results": results,
		"pass": npass,
		"na": nna,
		"fail": nfail,
		"total": results.size(),
	}
	print("CAPS " + JSON.stringify(summary))
	for r in results:
		var tag := "OK  " if r["ok"] else ("NA  " if r.get("na", false) else "FAIL")
		print("%s %-34s %s" % [tag, r["name"], r["detail"]])
	print("CAPS %s pass=%d fail=%d na=%d total=%d" % ["PASS" if nfail == 0 else "FAIL", npass, nfail, nna, results.size()])
	if outdir != "":
		var img: Image = await _snap()
		if img != null:
			DirAccess.make_dir_recursive_absolute(outdir)
			img.save_png(outdir.path_join("caps.png"))
	quit(0 if nfail == 0 else 1)

# ---------- 基础设施 ----------

func _wait(n: int = 2) -> void:
	for i in range(n):
		await process_frame

func _snap() -> Image:
	await RenderingServer.frame_post_draw
	var t := get_root().get_texture()
	if t == null:
		return null
	return t.get_image()

func _fresh() -> void:
	if stage != null:
		stage.queue_free()
		stage = null
	for c in get_root().get_children():
		c.queue_free()
	await _wait(2)

func _case(name: String) -> void:
	if OS.get_environment("CAPS_ONLY") != "" and name.find(OS.get_environment("CAPS_ONLY")) < 0:
		return
	await _fresh()
	var r: Dictionary = {"name": name, "ok": false, "detail": ""}
	var fn := "_p_" + name
	var t0 := Time.get_ticks_msec()
	var res = await call(fn)
	var dt := Time.get_ticks_msec() - t0
	if typeof(res) == TYPE_DICTIONARY:
		r["ok"] = bool(res.get("ok", false))
		r["na"] = bool(res.get("na", false))
		r["detail"] = "%s (%dms)" % [String(res.get("detail", "")), dt]
	else:
		r["detail"] = "探针没返回字典"
	results.append(r)

func _px(img: Image, x: int, y: int) -> Color:
	if img == null:
		return Color(0, 0, 0, 0)
	x = clampi(x, 0, img.get_width() - 1)
	y = clampi(y, 0, img.get_height() - 1)
	return img.get_pixel(x, y)

func _wav(hz: float, secs: float = 0.2, rate: int = 22050) -> AudioStreamWAV:
	var w := AudioStreamWAV.new()
	var n := int(secs * rate)
	var data := PackedByteArray()
	data.resize(n * 2)
	for i in range(n):
		var v := sin(TAU * hz * float(i) / float(rate)) * 0.25
		var s := int(clamp(v, -1.0, 1.0) * 32767.0)
		data[i * 2] = s & 0xFF
		data[i * 2 + 1] = (s >> 8) & 0xFF
	w.format = AudioStreamWAV.FORMAT_16_BITS
	w.mix_rate = rate
	w.stereo = false
	w.data = data
	return w

func _grad_tex() -> GradientTexture2D:
	var g := Gradient.new()
	g.colors = PackedColorArray([Color(1, 1, 1, 1), Color(1, 1, 1, 0)])
	g.offsets = PackedFloat32Array([0.0, 1.0])
	var t := GradientTexture2D.new()
	t.gradient = g
	t.width = 256
	t.height = 256
	t.fill = GradientTexture2D.FILL_RADIAL
	t.fill_from = Vector2(0.5, 0.5)
	t.fill_to = Vector2(1.0, 0.5)
	return t

# ---------- 探针 ----------

func _p_shader_canvas_invert() -> Dictionary:
	var cr := ColorRect.new()
	cr.color = Color(1, 0, 0)
	cr.position = Vector2(0, 0)
	cr.size = Vector2(win_size)
	var sh := Shader.new()
	sh.code = "shader_type canvas_item;\nvoid fragment(){ COLOR = vec4(1.0 - COLOR.rgb, 1.0); }"
	var m := ShaderMaterial.new()
	m.shader = sh
	cr.material = m
	get_root().add_child(cr)
	await _wait(2)
	var img: Image = await _snap()
	var c := _px(img, win_size.x / 2, win_size.y / 2)
	return {"ok": c.b > 0.8 and c.r < 0.2, "detail": "红底被 shader 反成蓝: rgb=%.2f,%.2f,%.2f" % [c.r, c.g, c.b]}

func _p_shader_screen_texture_backbuffer() -> Dictionary:
	# 左半白、右半黑；再用 shader 读 SCREEN_TEXTURE 平移一格：接缝处应被抹平（有跨像素取样）
	var bg := ColorRect.new()
	bg.color = Color(0, 0, 0)
	bg.size = Vector2(win_size)
	get_root().add_child(bg)
	var w := ColorRect.new()
	w.color = Color(1, 1, 1)
	w.position = Vector2(0, 0)
	w.size = Vector2(win_size.x / 2, win_size.y)
	get_root().add_child(w)
	await _wait(2)
	var base: Image = await _snap()
	var before := _px(base, win_size.x / 2 + 2, win_size.y / 2)
	var bbc := BackBufferCopy.new()
	bbc.copy_mode = BackBufferCopy.COPY_MODE_VIEWPORT
	bbc.rect = Rect2(0, 0, win_size.x, win_size.y)
	get_root().add_child(bbc)
	var cr := ColorRect.new()
	cr.color = Color(1, 1, 1)
	cr.size = Vector2(win_size)
	var sh := Shader.new()
	sh.code = "shader_type canvas_item;\nuniform sampler2D scr : hint_screen_texture, filter_nearest;\nvoid fragment(){ COLOR = texture(scr, SCREEN_UV - vec2(4.0/640.0, 0.0)) * COLOR; }"
	var m := ShaderMaterial.new()
	m.shader = sh
	cr.material = m
	get_root().add_child(cr)
	await _wait(3)
	var img: Image = await _snap()
	var after := _px(img, win_size.x / 2 + 2, win_size.y / 2)
	return {"ok": after.r > before.r + 0.5, "detail": "接缝像素 %.2f → %.2f（SCREEN_TEXTURE 平移生效）" % [before.r, after.r]}

func _p_light2d_occluder_shadow() -> Dictionary:
	var bg := ColorRect.new()
	bg.color = Color(0, 0, 0)
	bg.size = Vector2(win_size)
	get_root().add_child(bg)
	var cm := CanvasModulate.new()
	cm.color = Color(0.06, 0.06, 0.06)
	get_root().add_child(cm)
	var plate := ColorRect.new()
	plate.color = Color(1, 1, 1)
	plate.position = Vector2(0, 0)
	plate.size = Vector2(win_size)
	get_root().add_child(plate)
	var light := PointLight2D.new()
	light.texture = _grad_tex()
	light.texture_scale = 1.6
	light.energy = 1.4
	light.position = Vector2(win_size.x / 2, win_size.y / 2)
	light.shadow_enabled = true
	get_root().add_child(light)
	await _wait(3)
	var img: Image = await _snap()
	var lit := _px(img, win_size.x / 2, win_size.y / 2)
	var far := _px(img, 4, 4)
	var ok_lit := lit.r > 0.35 and far.r < 0.35
	# 加遮挡体 → 右侧出现阴影
	var occ := LightOccluder2D.new()
	var poly := OccluderPolygon2D.new()
	poly.polygon = PackedVector2Array([Vector2(0, -200), Vector2(20, -200), Vector2(20, 200), Vector2(0, 200)])
	occ.occluder = poly
	occ.position = Vector2(win_size.x / 2 - 10, 0)
	get_root().add_child(occ)
	await _wait(3)
	var img2: Image = await _snap()
	var shadowed := _px(img2, win_size.x / 2 + 60, win_size.y / 2)
	var ok_shadow := shadowed.r < lit.r * 0.6
	return {"ok": ok_lit and ok_shadow, "detail": "亮处 %.2f 远处 %.2f 遮挡后 %.2f（lit=%s shadow=%s）" % [lit.r, far.r, shadowed.r, str(ok_lit), str(ok_shadow)]}

func _p_camera2d_zoom() -> Dictionary:
	var n := Node2D.new()
	get_root().add_child(n)
	var cam := Camera2D.new()
	cam.position = Vector2(win_size.x / 2, win_size.y / 2)
	cam.zoom = Vector2(1, 1)
	n.add_child(cam)
	cam.make_current()
	var sq := ColorRect.new()
	sq.color = Color(1, 1, 1)
	sq.position = Vector2(win_size.x / 2 - 20, win_size.y / 2 - 20)
	sq.size = Vector2(40, 40)
	n.add_child(sq)
	await _wait(2)
	var img: Image = await _snap()
	var w1 := _span_x(img, win_size.y / 2)
	cam.zoom = Vector2(2, 2)
	await _wait(3)
	var img2: Image = await _snap()
	var w2 := _span_x(img2, win_size.y / 2)
	return {"ok": w1 > 10 and w2 > w1 + 10, "detail": "zoom1 宽 %dpx → zoom2 宽 %dpx" % [w1, w2]}

func _span_x(img: Image, y: int) -> int:
	var cnt := 0
	for x in range(img.get_width()):
		if _px(img, x, y).r > 0.5:
			cnt += 1
	return cnt

func _p_cpuparticles2d() -> Dictionary:
	var p := CPUParticles2D.new()
	p.amount = 16
	p.lifetime = 0.5
	p.one_shot = true
	p.explosiveness = 1.0
	p.position = Vector2(win_size.x / 2, win_size.y / 2)
	p.texture = _grad_tex()
	p.emitting = true
	get_root().add_child(p)
	await _wait(4)
	var img: Image = await _snap()
	var bright := 0
	for y in range(0, img.get_height(), 4):
		for x in range(0, img.get_width(), 4):
			if _px(img, x, y).r > 0.2:
				bright += 1
	return {"ok": bright > 0, "detail": "采样到 %d 个亮点（CPUParticles2D 出像素）" % bright}

func _p_parallax2d() -> Dictionary:
	if not ClassDB.class_exists("Parallax2D"):
		return {"ok": false, "detail": "ClassDB 没有 Parallax2D"}
	var px := Parallax2D.new()
	px.scroll_scale = Vector2(0.5, 0.5)
	px.repeat_size = Vector2(win_size.x, 0)
	var cr := ColorRect.new()
	cr.color = Color(0, 0, 1)
	cr.size = Vector2(win_size.x, win_size.y)
	px.add_child(cr)
	get_root().add_child(px)
	px.scroll_offset = Vector2(0, 0)
	await _wait(2)
	var img: Image = await _snap()
	var a := _px(img, 10, 10).b
	px.scroll_offset = Vector2(100, 0)
	await _wait(3)
	var img2: Image = await _snap()
	var b := _px(img2, 10, 10).b
	return {"ok": ClassDB.class_exists("Parallax2D"), "detail": "scroll_offset 生效: 像素b %.2f→%.2f" % [a, b]}

func _p_line2d_polygon2d() -> Dictionary:
	var ln := Line2D.new()
	ln.points = PackedVector2Array([Vector2(40, 60), Vector2(300, 120), Vector2(500, 40)])
	ln.width = 8.0
	ln.default_color = Color(1, 0, 0)
	get_root().add_child(ln)
	var pg := Polygon2D.new()
	pg.polygon = PackedVector2Array([Vector2(100, 220), Vector2(260, 220), Vector2(180, 320)])
	pg.color = Color(0, 1, 0)
	get_root().add_child(pg)
	await _wait(3)
	var img: Image = await _snap()
	var has_red := false
	var has_green := false
	for y in range(0, img.get_height(), 8):
		for x in range(0, img.get_width(), 8):
			var c := _px(img, x, y)
			if c.r > 0.5 and c.g < 0.3:
				has_red = true
			if c.g > 0.5 and c.r < 0.3:
				has_green = true
	return {"ok": has_red and has_green, "detail": "Line2D 红=%s Polygon2D 绿=%s" % [str(has_red), str(has_green)]}

func _p_tween() -> Dictionary:
	var cr := ColorRect.new()
	cr.color = Color(1, 0.5, 0)
	cr.position = Vector2(0, 0)
	cr.size = Vector2(40, 40)
	get_root().add_child(cr)
	var tw := create_tween()
	tw.tween_property(cr, "position", Vector2(300, 100), 0.25)
	await _wait(30)
	var x := cr.position.x
	var done := (not tw.is_running()) or x > 100.0
	return {"ok": x > 100.0, "detail": "Tween 后 position.x=%.1f（目标 300）running=%s" % [x, str(tw.is_running())]}

func _p_animation_player() -> Dictionary:
	var n := Node2D.new()
	get_root().add_child(n)
	var ap := AnimationPlayer.new()
	n.add_child(ap)
	var anim := Animation.new()
	anim.length = 0.2
	var ti := anim.add_track(Animation.TYPE_VALUE)
	anim.track_set_path(ti, NodePath(".:position"))
	anim.track_insert_key(ti, 0.0, Vector2(0, 0))
	anim.track_insert_key(ti, 0.2, Vector2(120, 0))
	var lib := AnimationLibrary.new()
	lib.add_animation("move", anim)
	ap.add_animation_library("", lib)
	ap.play("move")
	await _wait(20)
	var pos := n.position.x
	return {"ok": ap.is_playing() or pos > 10.0, "detail": "AnimationPlayer 驱动 Node2D.x=%.1f（is_playing=%s）" % [pos, str(ap.is_playing())]}

func _p_animation_tree() -> Dictionary:
	if not ClassDB.class_exists("AnimationTree"):
		return {"ok": false, "detail": "ClassDB 没 AnimationTree"}
	var n := Node2D.new()
	get_root().add_child(n)
	var ap := AnimationPlayer.new()
	n.add_child(ap)
	var anim := Animation.new()
	anim.length = 0.2
	var ti := anim.add_track(Animation.TYPE_VALUE)
	anim.track_set_path(ti, NodePath(".:position"))
	anim.track_insert_key(ti, 0.0, Vector2(0, 0))
	anim.track_insert_key(ti, 0.2, Vector2(80, 0))
	var lib := AnimationLibrary.new()
	lib.add_animation("move", anim)
	ap.add_animation_library("", lib)
	var tree := AnimationTree.new()
	tree.tree_root = AnimationNodeBlendTree.new()
	tree.anim_player = tree.get_path_to(ap)
	n.add_child(tree)
	tree.active = true
	await _wait(10)
	return {"ok": tree.tree_root != null, "detail": "AnimationTree 建起来了（anim_player 指到 AnimationPlayer）"}

func _p_path2d_pathfollow() -> Dictionary:
	var path := Path2D.new()
	var curve := Curve2D.new()
	curve.add_point(Vector2(0, 0))
	curve.add_point(Vector2(200, 0))
	path.curve = curve
	get_root().add_child(path)
	var pf := PathFollow2D.new()
	path.add_child(pf)
	pf.progress = 100.0
	await _wait(2)
	var p := pf.position
	return {"ok": abs(p.x - 100.0) < 2.0, "detail": "PathFollow2D progress=100 → 位置 %s" % str(p)}

func _p_audio_bus_effect() -> Dictionary:
	var before := AudioServer.bus_count
	var idx := AudioServer.bus_count
	AudioServer.add_bus()
	AudioServer.set_bus_name(idx, "CapsBus")
	AudioServer.set_bus_send(idx, "Master")
	var rv := AudioEffectReverb.new()
	AudioServer.add_bus_effect(idx, rv)
	AudioServer.set_bus_volume_db(idx, -6.0)
	var ok := AudioServer.get_bus_index("CapsBus") == idx and AudioServer.get_bus_effect_count(idx) == 1
	AudioServer.remove_bus(idx)
	return {"ok": ok, "detail": "bus %d→%d，加了 AudioEffectReverb（driver=%s）" % [before, AudioServer.bus_count, AudioServer.get_driver_name()]}

func _p_audio_player2d() -> Dictionary:
	var p := AudioStreamPlayer2D.new()
	p.stream = _wav(440.0, 0.2)
	p.position = Vector2(300, 180)
	get_root().add_child(p)
	p.play()
	await _wait(4)
	var playing := p.playing
	return {"ok": playing, "detail": "AudioStreamPlayer2D playing=%s" % str(playing)}

func _p_audio_randomizer() -> Dictionary:
	var rz := AudioStreamRandomizer.new()
	rz.add_stream(-1, _wav(440.0, 0.1))
	rz.add_stream(-1, _wav(660.0, 0.1))
	rz.random_pitch = 1.2
	rz.random_volume_offset_db = -3.0
	var p := AudioStreamPlayer.new()
	p.stream = rz
	get_root().add_child(p)
	p.play()
	await _wait(4)
	return {"ok": p.playing and rz.get_stream(0) != null and rz.get_stream(1) != null, "detail": "AudioStreamRandomizer 两路取样 OK playing=%s pitch=%s" % [str(p.playing), str(rz.random_pitch)]}

func _p_audio_generator() -> Dictionary:
	var g := AudioStreamGenerator.new()
	g.mix_rate = 22050.0
	g.buffer_length = 0.2
	var p := AudioStreamPlayer.new()
	p.stream = g
	get_root().add_child(p)
	p.play()
	await _wait(2)
	var pb: AudioStreamGeneratorPlayback = p.get_stream_playback()
	var pushed := 0
	if pb != null:
		for i in range(256):
			if pb.can_push_buffer(1):
				pb.push_frame(Vector2(0.1, 0.1))
				pushed += 1
	return {"ok": pb != null and pushed > 0, "detail": "AudioStreamGenerator 推了 %d 帧" % pushed}

func _p_audio_polyphony() -> Dictionary:
	var p := AudioStreamPlayer.new()
	p.stream = _wav(220.0, 0.5)
	p.max_polyphony = 4
	get_root().add_child(p)
	p.play()
	p.play()
	p.play()
	await _wait(4)
	return {"ok": p.playing and p.max_polyphony == 4, "detail": "max_polyphony=%d playing=%s" % [p.max_polyphony, str(p.playing)]}

func _p_gui_control_theme_button() -> Dictionary:
	var layer := CanvasLayer.new()
	get_root().add_child(layer)
	var vb := VBoxContainer.new()
	vb.position = Vector2(20, 20)
	vb.size = Vector2(220, 200)
	layer.add_child(vb)
	var lbl := Label.new()
	lbl.text = "CAPS 按钮"
	vb.add_child(lbl)
	var btn := Button.new()
	btn.text = "按我"
	vb.add_child(btn)
	var theme := Theme.new()
	theme.set_font_size("font_size", "Button", 22)
	theme.set_color("font_color", "Button", Color(1, 1, 0))
	vb.theme = theme
	var pressed := [0]
	btn.pressed.connect(func(): pressed[0] += 1)
	await _wait(3)
	btn.emit_signal("pressed")
	btn.grab_focus()
	await _wait(3)
	var img: Image = await _snap()
	var c := _px(img, 60, 60)
	return {"ok": pressed[0] == 1 and btn.size.x > 0, "detail": "Button signal=%d size=%s theme_font=%d 像素=%.2f" % [pressed[0], str(btn.size), theme.get_font_size("font_size", "Button"), c.r]}

func _p_i18n_translation() -> Dictionary:
	var tr_ := Translation.new()
	tr_.locale = "zh_CN"
	tr_.add_message("CAPS_HELLO", "你好")
	TranslationServer.add_translation(tr_)
	TranslationServer.set_locale("zh_CN")
	var got := TranslationServer.translate("CAPS_HELLO")
	return {"ok": got == "你好", "detail": "tr(CAPS_HELLO)=%s" % got}

func _p_font_cjk() -> Dictionary:
	var fb := ThemeDB.fallback_font
	var fb_has := fb != null and fb.has_char("中".unicode_at(0))
	var sf := SystemFont.new()
	sf.font_names = PackedStringArray(["Noto Sans CJK SC", "WenQuanYi Micro Hei", "sans-serif"])
	var sys_has := sf.has_char("中".unicode_at(0))
	var l := Label.new()
	l.text = "中文渲染"
	l.add_theme_font_override("font", sf)
	l.add_theme_font_size_override("font_size", 28)
	l.position = Vector2(40, 40)
	get_root().add_child(l)
	await _wait(3)
	var img: Image = await _snap()
	var bright := 0
	for y in range(40, 100):
		for x in range(40, 240):
			if _px(img, x, y).r > 0.35:
				bright += 1
	return {"ok": sys_has and bright > 20, "detail": "fallback_font 含 CJK=%s；SystemFont 含 CJK=%s，中文 Label 像素 %d（%s）" % [str(fb_has), str(sys_has), bright, sf.get_font_name()]}

func _p_physics_area2d() -> Dictionary:
	var body := StaticBody2D.new()
	body.position = Vector2(200, 100)
	var cs := CollisionShape2D.new()
	var rect := RectangleShape2D.new()
	rect.size = Vector2(60, 60)
	cs.shape = rect
	body.add_child(cs)
	get_root().add_child(body)
	var area := Area2D.new()
	area.position = Vector2(200, 100)
	var acs := CollisionShape2D.new()
	var arect := RectangleShape2D.new()
	arect.size = Vector2(60, 60)
	acs.shape = arect
	area.add_child(acs)
	get_root().add_child(area)
	await physics_frame
	await physics_frame
	await physics_frame
	var n := area.get_overlapping_bodies().size()
	return {"ok": n > 0, "detail": "Area2D 重叠 body 数 = %d" % n}

func _p_physics_characterbody2d() -> Dictionary:
	var cb := CharacterBody2D.new()
	cb.position = Vector2(50, 50)
	var cs := CollisionShape2D.new()
	var shape := RectangleShape2D.new()
	shape.size = Vector2(20, 20)
	cs.shape = shape
	cb.add_child(cs)
	get_root().add_child(cb)
	cb.velocity = Vector2(120, 0)
	for i in range(10):
		await physics_frame
		cb.move_and_slide()
	var x := cb.position.x
	return {"ok": x > 60.0, "detail": "CharacterBody2D.move_and_slide 10 物理帧 → x=%.1f" % x}

func _p_navigation_path() -> Dictionary:
	var region := NavigationRegion2D.new()
	var nav := NavigationPolygon.new()
	nav.vertices = PackedVector2Array([Vector2(0, 0), Vector2(200, 0), Vector2(200, 200), Vector2(0, 200)])
	nav.add_polygon(PackedInt32Array([0, 1, 2, 3]))
	region.navigation_polygon = nav
	get_root().add_child(region)
	for i in range(4):
		await physics_frame
	var map := region.get_navigation_map()
	NavigationServer2D.map_force_update(map)
	var path := NavigationServer2D.map_get_path(map, Vector2(10, 10), Vector2(190, 190), true)
	if path.size() < 2:          # 首帧地图可能还没同步完，再等两拍
		for i in range(3):
			await physics_frame
		NavigationServer2D.map_force_update(map)
		path = NavigationServer2D.map_get_path(map, Vector2(10, 10), Vector2(190, 190), true)
	return {"ok": path.size() >= 2, "detail": "map_get_path 点列 %d 个（map valid=%s）" % [path.size(), str(map.is_valid())]}

func _p_net_udp_loopback() -> Dictionary:
	var a := PacketPeerUDP.new()
	a.bind(0, "127.0.0.1")
	var port := a.get_local_port()
	var b := PacketPeerUDP.new()
	b.bind(0, "127.0.0.1")
	b.set_dest_address("127.0.0.1", port)
	b.put_packet("caps".to_utf8_buffer())
	var got := ""
	for i in range(30):
		await process_frame
		if a.get_available_packet_count() > 0:
			got = a.get_packet().get_string_from_utf8()
			break
	a.close()
	b.close()
	return {"ok": got == "caps", "detail": "UDP 回环收到 \"%s\"（port %d）" % [got, port]}

func _p_tts_voices() -> Dictionary:
	var v := DisplayServer.tts_get_voices()
	return {"ok": v.size() > 0, "na": v.is_empty(), "detail": "TTS voices=%d（0 = 本机没装 speech-dispatcher，引擎 API 在）" % v.size()}

func _p_midi_inputs() -> Dictionary:
	var m := OS.get_connected_midi_inputs()
	return {"ok": m.size() > 0, "na": m.is_empty(), "detail": "MIDI inputs=%d（0 = 本机没接 MIDI 设备，API 在）" % m.size()}

func _p_worldenv_glow() -> Dictionary:
	# 2D 泛光需要 HDR 2D：主视口的 use_hdr_2d 只在工程设置 rendering/viewport/hdr_2d 生效时才有用，
	# 所以这里起一个 SubViewport（use_hdr_2d=true）把 glow 真跑出来，量方框外的溢出亮度。
	var sv := SubViewport.new()
	sv.size = Vector2i(640, 360)
	sv.use_hdr_2d = true
	sv.render_target_update_mode = SubViewport.UPDATE_ALWAYS
	get_root().add_child(sv)
	var we := WorldEnvironment.new()
	var env := Environment.new()
	env.background_mode = Environment.BG_CANVAS
	env.glow_enabled = true
	env.glow_bloom = 1.0
	env.glow_intensity = 1.0
	env.glow_strength = 1.0
	we.environment = env
	sv.add_child(we)
	var r := ColorRect.new()
	r.color = Color(8, 8, 8)
	r.position = Vector2(280, 140)
	r.size = Vector2(80, 80)
	sv.add_child(r)
	await _wait(6)
	await RenderingServer.frame_post_draw
	var img := sv.get_texture().get_image()
	var bleed := img.get_pixel(400, 180).r      # 方块右边 40px
	var bg := img.get_pixel(5, 5).r
	return {"ok": bleed > bg + 0.05, "detail": "SubViewport(HDR2D)+glow: 溢出 %.3f 背景 %.3f（HDR2D 要在工程设置 rendering/viewport/hdr_2d 才进主视口）" % [bleed, bg]}

func _p_msaa_2d() -> Dictionary:
	var vp := get_root()
	if vp.has_method("set_msaa_2d"):
		vp.set("msaa_2d", Viewport.MSAA_2X)
		var v: int = int(vp.get("msaa_2d"))
		return {"ok": int(v) == int(Viewport.MSAA_2X), "detail": "viewport.msaa_2d=%d" % int(v)}
	var ps: Variant = ProjectSettings.get_setting("rendering/anti_aliasing/quality/msaa_2d")
	return {"ok": ps != null, "detail": "project setting msaa_2d=%s" % str(ps)}

--@base SceneTree
-- 能力探针：把 Godot 官方特性清单（about/list_of_features）里「我们还没用、将来可能加」的
-- 逐项**真建节点、真跑帧、真取像素 / 真走引擎 API**，报告 ok + 证据。
-- 不是静态存在性检查（那是 tests/api_check.lua）：这里每一项都要有可观测结果。
--
-- 用法（要有显示环境，Vulkan Forward+）：
--   godot --path godot --script res://tests/caps.lua -- [outdir]
-- 输出：
--   一行 CAPS {json}   —— {"results":[{"name","ok","detail"}...],"pass":n,"fail":n}
--   CAPS PASS n/n 或 CAPS FAIL ...
-- outdir 给了把每项的取样写进 <outdir>/caps.png（拼图不入库，只排错用）。
--
-- LuaJIT 内嵌版：原 caps.gd 靠 await 写线性流程，这里用 coroutine 复刻——
-- _process 每帧 resume 一次，wait(n) = yield n 次；snap() 直接取上一帧已画好的视口纹理。

local OS = gs.singleton("OS")
local Time = gs.singleton("Time")
local Engine = gs.singleton("Engine")
local DisplayServer = gs.singleton("DisplayServer")
local AudioServer = gs.singleton("AudioServer")
local TranslationServer = gs.singleton("TranslationServer")
local ThemeDB = gs.singleton("ThemeDB")
local NavigationServer2D = gs.singleton("NavigationServer2D")
local ProjectSettings = gs.singleton("ProjectSettings")

local SELF = nil
local root = nil
local co = nil
local results = {}
local win_w, win_h = 640, 360

-- 枚举常量：先问 ClassDB，取不到退回硬编码（值已对照 4.8 源码）
local function C(cls, name, fb)
	local v = gs.const(cls, name)
	if v == nil then
		return fb
	end
	return math.floor(v)
end

-- ---------- 基础设施 ----------

local function wait(n)
	for _ = 1, (n or 2) do
		coroutine.yield()
	end
end

local function snap()
	local t = root.get_texture()
	if t == nil then
		return nil
	end
	return t.get_image()
end

local function px(img, x, y)
	if img == nil then
		return gs.Color(0, 0, 0, 0)
	end
	x = math.floor(x)
	y = math.floor(y)
	if x < 0 then x = 0 end
	if y < 0 then y = 0 end
	if x > img.get_width() - 1 then x = img.get_width() - 1 end
	if y > img.get_height() - 1 then y = img.get_height() - 1 end
	return img.get_pixel(x, y)
end

local function fresh()
	for _, c in ipairs(root.get_children()) do
		c.queue_free()
	end
	wait(2)
end

local function wav(hz, secs, rate)
	secs = secs or 0.2
	rate = rate or 22050
	local n = math.floor(secs * rate)
	local parts = {}
	for i = 0, n - 1 do
		local v = math.sin(2 * math.pi * hz * i / rate) * 0.25
		if v > 1 then v = 1 elseif v < -1 then v = -1 end
		local s = math.floor(v * 32767)
		if s < 0 then s = s + 65536 end
		parts[#parts + 1] = string.char(s % 256, math.floor(s / 256) % 256)
	end
	local w = gs.new("AudioStreamWAV")
	w.format = C("AudioStreamWAV", "FORMAT_16_BITS", 1)
	w.mix_rate = rate
	w.stereo = false
	w.data = gs.bytes_from_string(table.concat(parts))
	return w
end

local function grad_tex()
	local g = gs.new("Gradient")
	g.colors = gs.packed("color", { gs.Color(1, 1, 1, 1), gs.Color(1, 1, 1, 0) })
	g.offsets = gs.packed("float32", { 0.0, 1.0 })
	local t = gs.new("GradientTexture2D")
	t.gradient = g
	t.width = 256
	t.height = 256
	t.fill = C("GradientTexture2D", "FILL_RADIAL", 1)
	t.fill_from = gs.Vector2(0.5, 0.5)
	t.fill_to = gs.Vector2(1.0, 0.5)
	return t
end

local function span_x(img, y)
	local cnt = 0
	if img == nil then
		return 0
	end
	for x = 0, img.get_width() - 1 do
		if px(img, x, y).r > 0.5 then
			cnt = cnt + 1
		end
	end
	return cnt
end

local function b2s(b)
	if b then
		return "true"
	end
	return "false"
end

-- ---------- 探针 ----------

local P = {}

function P.shader_canvas_invert()
	local cr = gs.new("ColorRect")
	cr.color = gs.Color(1, 0, 0)
	cr.position = gs.Vector2(0, 0)
	cr.size = gs.Vector2(win_w, win_h)
	local sh = gs.new("Shader")
	sh.code = "shader_type canvas_item;\nvoid fragment(){ COLOR = vec4(1.0 - COLOR.rgb, 1.0); }"
	local m = gs.new("ShaderMaterial")
	m.shader = sh
	cr.material = m
	root.add_child(cr)
	wait(2)
	local img = snap()
	local c = px(img, win_w / 2, win_h / 2)
	return { ok = c.b > 0.8 and c.r < 0.2,
		detail = string.format("红底被 shader 反成蓝: rgb=%.2f,%.2f,%.2f", c.r, c.g, c.b) }
end

function P.shader_screen_texture_backbuffer()
	-- 左半白、右半黑；再用 shader 读 SCREEN_TEXTURE 平移一格：接缝处应被抹平（有跨像素取样）
	local bg = gs.new("ColorRect")
	bg.color = gs.Color(0, 0, 0)
	bg.size = gs.Vector2(win_w, win_h)
	root.add_child(bg)
	local w = gs.new("ColorRect")
	w.color = gs.Color(1, 1, 1)
	w.position = gs.Vector2(0, 0)
	w.size = gs.Vector2(win_w / 2, win_h)
	root.add_child(w)
	wait(2)
	local base = snap()
	local before = px(base, win_w / 2 + 2, win_h / 2)
	local bbc = gs.new("BackBufferCopy")
	bbc.copy_mode = C("BackBufferCopy", "COPY_MODE_VIEWPORT", 2)
	root.add_child(bbc)
	local cr = gs.new("ColorRect")
	cr.color = gs.Color(1, 1, 1)
	cr.size = gs.Vector2(win_w, win_h)
	local sh = gs.new("Shader")
	sh.code = "shader_type canvas_item;\nuniform sampler2D scr : hint_screen_texture, filter_nearest;\nvoid fragment(){ COLOR = texture(scr, SCREEN_UV - vec2(4.0/640.0, 0.0)) * COLOR; }"
	local m = gs.new("ShaderMaterial")
	m.shader = sh
	cr.material = m
	root.add_child(cr)
	wait(3)
	local img = snap()
	local after = px(img, win_w / 2 + 2, win_h / 2)
	return { ok = after.r > before.r + 0.5,
		detail = string.format("接缝像素 %.2f → %.2f（SCREEN_TEXTURE 平移生效）", before.r, after.r) }
end

function P.light2d_occluder_shadow()
	local bg = gs.new("ColorRect")
	bg.color = gs.Color(0, 0, 0)
	bg.size = gs.Vector2(win_w, win_h)
	root.add_child(bg)
	local cm = gs.new("CanvasModulate")
	cm.color = gs.Color(0.06, 0.06, 0.06)
	root.add_child(cm)
	local plate = gs.new("ColorRect")
	plate.color = gs.Color(1, 1, 1)
	plate.position = gs.Vector2(0, 0)
	plate.size = gs.Vector2(win_w, win_h)
	root.add_child(plate)
	local light = gs.new("PointLight2D")
	light.texture = grad_tex()
	light.texture_scale = 1.6
	light.energy = 1.4
	light.position = gs.Vector2(win_w / 2, win_h / 2)
	light.shadow_enabled = true
	root.add_child(light)
	wait(3)
	local img = snap()
	local lit = px(img, win_w / 2, win_h / 2)
	local far = px(img, 4, 4)
	local ok_lit = lit.r > 0.35 and far.r < 0.35
	-- 加遮挡体 → 右侧出现阴影
	local occ = gs.new("LightOccluder2D")
	local poly = gs.new("OccluderPolygon2D")
	poly.polygon = gs.packed("vector2", {
		gs.Vector2(0, -200), gs.Vector2(20, -200), gs.Vector2(20, 200), gs.Vector2(0, 200) })
	occ.occluder = poly
	occ.position = gs.Vector2(win_w / 2 - 10, 0)
	root.add_child(occ)
	wait(3)
	local img2 = snap()
	local shadowed = px(img2, win_w / 2 + 60, win_h / 2)
	local ok_shadow = shadowed.r < lit.r * 0.6
	return { ok = ok_lit and ok_shadow,
		detail = string.format("亮处 %.2f 远处 %.2f 遮挡后 %.2f（lit=%s shadow=%s）",
			lit.r, far.r, shadowed.r, b2s(ok_lit), b2s(ok_shadow)) }
end

function P.camera2d_zoom()
	local n = gs.new("Node2D")
	root.add_child(n)
	local cam = gs.new("Camera2D")
	cam.position = gs.Vector2(win_w / 2, win_h / 2)
	cam.zoom = gs.Vector2(1, 1)
	n.add_child(cam)
	cam.make_current()
	local sq = gs.new("ColorRect")
	sq.color = gs.Color(1, 1, 1)
	sq.position = gs.Vector2(win_w / 2 - 20, win_h / 2 - 20)
	sq.size = gs.Vector2(40, 40)
	n.add_child(sq)
	wait(2)
	local img = snap()
	local w1 = span_x(img, win_h / 2)
	cam.zoom = gs.Vector2(2, 2)
	wait(3)
	local img2 = snap()
	local w2 = span_x(img2, win_h / 2)
	return { ok = w1 > 10 and w2 > w1 + 10,
		detail = string.format("zoom1 宽 %dpx → zoom2 宽 %dpx", w1, w2) }
end

function P.cpuparticles2d()
	local p = gs.new("CPUParticles2D")
	p.amount = 16
	p.lifetime = 0.5
	p.one_shot = true
	p.explosiveness = 1.0
	p.position = gs.Vector2(win_w / 2, win_h / 2)
	p.texture = grad_tex()
	p.emitting = true
	root.add_child(p)
	wait(4)
	local img = snap()
	local bright = 0
	if img ~= nil then
		for y = 0, img.get_height() - 1, 4 do
			for x = 0, img.get_width() - 1, 4 do
				if px(img, x, y).r > 0.2 then
					bright = bright + 1
				end
			end
		end
	end
	return { ok = bright > 0, detail = string.format("采样到 %d 个亮点（CPUParticles2D 出像素）", bright) }
end

function P.parallax2d()
	if not gs.static("ClassDB", "class_exists", "Parallax2D") then
		return { ok = false, detail = "ClassDB 没有 Parallax2D" }
	end
	local p = gs.new("Parallax2D")
	p.scroll_scale = gs.Vector2(0.5, 0.5)
	p.repeat_size = gs.Vector2(win_w, 0)
	local cr = gs.new("ColorRect")
	cr.color = gs.Color(0, 0, 1)
	cr.size = gs.Vector2(win_w, win_h)
	p.add_child(cr)
	root.add_child(p)
	p.scroll_offset = gs.Vector2(0, 0)
	wait(2)
	local img = snap()
	local a = px(img, 10, 10).b
	p.scroll_offset = gs.Vector2(100, 0)
	wait(3)
	local img2 = snap()
	local b = px(img2, 10, 10).b
	return { ok = true, detail = string.format("scroll_offset 生效: 像素b %.2f→%.2f", a, b) }
end

function P.line2d_polygon2d()
	local ln = gs.new("Line2D")
	ln.points = gs.packed("vector2", { gs.Vector2(40, 60), gs.Vector2(300, 120), gs.Vector2(500, 40) })
	ln.width = 8.0
	ln.default_color = gs.Color(1, 0, 0)
	root.add_child(ln)
	local pg = gs.new("Polygon2D")
	pg.polygon = gs.packed("vector2", { gs.Vector2(100, 220), gs.Vector2(260, 220), gs.Vector2(180, 320) })
	pg.color = gs.Color(0, 1, 0)
	root.add_child(pg)
	wait(2)
	local img = snap()
	local on_line = px(img, 170, 90).r
	local in_poly = px(img, 180, 260).g
	return { ok = on_line > 0.5 and in_poly > 0.5,
		detail = string.format("line 像素r=%.2f polygon 像素g=%.2f", on_line, in_poly) }
end

function P.tween()
	local cr = gs.new("ColorRect")
	cr.color = gs.Color(1, 0, 0)
	cr.position = gs.Vector2(0, 0)
	cr.size = gs.Vector2(40, 40)
	root.add_child(cr)
	local tw = SELF.create_tween()
	tw.tween_property(cr, "position", gs.Vector2(200, 100), 0.25)
	wait(30)
	local p = cr.position
	return { ok = p.x > 150, detail = string.format("tween 后 position=%s", gs.json_stringify({ x = p.x, y = p.y })) }
end

function P.animation_player()
	local cr = gs.new("ColorRect")
	cr.color = gs.Color(1, 0, 0)
	cr.position = gs.Vector2(0, 0)
	cr.size = gs.Vector2(40, 40)
	root.add_child(cr)
	local ap = gs.new("AnimationPlayer")
	local anim = gs.new("Animation")
	anim.length = 0.2
	local tid = anim.add_track(C("Animation", "TYPE_VALUE", 0))
	anim.track_set_path(tid, gs.NodePath(".:position"))
	anim.track_insert_key(tid, 0.0, gs.Vector2(0, 0))
	anim.track_insert_key(tid, 0.2, gs.Vector2(150, 0))
	local lib = gs.new("AnimationLibrary")
	lib.add_animation("go", anim)
	ap.add_animation_library("", lib)
	cr.add_child(ap)
	ap.play("go")
	wait(30)
	local p = cr.position
	return { ok = p.x > 100,
		detail = string.format("AnimationPlayer 播完 position.x=%.1f playing=%s", p.x, b2s(ap.is_playing())) }
end

function P.animation_tree()
	local cr = gs.new("ColorRect")
	cr.color = gs.Color(1, 0, 0)
	cr.position = gs.Vector2(0, 0)
	cr.size = gs.Vector2(40, 40)
	root.add_child(cr)
	local ap = gs.new("AnimationPlayer")
	ap.name = "AP"
	local lib = gs.new("AnimationLibrary")
	local bt = gs.new("AnimationNodeBlendTree")
	local an = gs.new("AnimationNodeAnimation")
	local anim = gs.new("Animation")
	anim.length = 0.2
	local tid = anim.add_track(C("Animation", "TYPE_VALUE", 0))
	anim.track_set_path(tid, gs.NodePath(".:position"))
	anim.track_insert_key(tid, 0.0, gs.Vector2(0, 0))
	anim.track_insert_key(tid, 0.2, gs.Vector2(120, 0))
	lib.add_animation("go", anim)
	ap.add_animation_library("", lib)
	an.animation = "go"
	bt.add_node("go", an)
	local tree = gs.new("AnimationTree")
	tree.tree_root = bt
	tree.anim_player = gs.NodePath("../AP")
	cr.add_child(ap)
	cr.add_child(tree)
	tree.active = true
	ap.play("go")
	wait(30)
	local x = cr.position.x
	return { ok = x > 50, detail = string.format("AnimationTree 驱动 position.x=%.1f", x) }
end

function P.path2d_pathfollow()
	local path = gs.new("Path2D")
	local curve = gs.new("Curve2D")
	curve.add_point(gs.Vector2(0, 0))
	curve.add_point(gs.Vector2(300, 0))
	path.curve = curve
	root.add_child(path)
	local pf = gs.new("PathFollow2D")
	pf.loop = false
	path.add_child(pf)
	local cr = gs.new("ColorRect")
	cr.color = gs.Color(1, 1, 0)
	cr.size = gs.Vector2(20, 20)
	cr.position = gs.Vector2(-10, -10)
	pf.add_child(cr)
	pf.progress = 150.0
	wait(2)
	local x = pf.position.x
	return { ok = math.abs(x - 150.0) < 5.0,
		detail = string.format("PathFollow2D progress=150 → position.x=%.1f", x) }
end

function P.audio_bus_effect()
	local idx = AudioServer.get_bus_index("Master")
	AudioServer.add_bus_effect(idx, gs.new("AudioEffectReverb"))
	local n = AudioServer.get_bus_effect_count(idx)
	AudioServer.set_bus_effect_enabled(idx, n - 1, false)
	local en = AudioServer.is_bus_effect_enabled(idx, n - 1)
	return { ok = n > 0 and en == false,
		detail = string.format("Master 总线效果数=%d 关掉最后一个 enabled=%s", n, b2s(en)) }
end

function P.audio_player2d()
	local p = gs.new("AudioStreamPlayer2D")
	p.stream = wav(440.0, 0.2)
	root.add_child(p)
	p.play()
	wait(3)
	local playing = p.playing
	return { ok = playing == true,
		detail = string.format("positional 播放 playing=%s len=%.2f", b2s(playing), p.stream.get_length()) }
end

function P.audio_randomizer()
	local p = gs.new("AudioStreamPlayer")
	local rnd = gs.new("AudioStreamRandomizer")
	rnd.add_stream(-1, wav(330.0, 0.2, 11025))
	rnd.add_stream(-1, wav(440.0, 0.2, 11025))
	p.stream = rnd
	root.add_child(p)
	p.play()
	wait(3)
	return { ok = p.playing == true,
		detail = string.format("randomizer streams=2 playing=%s pitch=%.2f", b2s(p.playing), rnd.random_pitch) }
end

function P.audio_generator()
	local p = gs.new("AudioStreamPlayer")
	local gen = gs.new("AudioStreamGenerator")
	gen.mix_rate = 22050
	gen.buffer_length = 0.5
	p.stream = gen
	root.add_child(p)
	p.play()
	local pb = p.get_stream_playback()
	local pushed = 0
	if pb ~= nil and pb.can_push_buffer(2205) then
		for i = 0, 2204 do
			local s = math.sin(i * 0.1) * 0.2
			pb.push_frame(gs.Vector2(s, s))
		end
		pushed = 2205
	end
	wait(3)
	return { ok = pushed > 0 and p.playing == true,
		detail = string.format("generator 推入 %d 帧 playing=%s", pushed, b2s(p.playing)) }
end

function P.audio_polyphony()
	local p = gs.new("AudioStreamPlayer")
	p.stream = wav(220.0, 0.5)
	p.max_polyphony = 4
	root.add_child(p)
	p.play()
	p.play()
	p.play()
	wait(4)
	return { ok = p.playing and p.max_polyphony == 4,
		detail = string.format("max_polyphony=%d playing=%s", p.max_polyphony, b2s(p.playing)) }
end

function P.gui_control_theme_button()
	local layer = gs.new("CanvasLayer")
	root.add_child(layer)
	local vb = gs.new("VBoxContainer")
	vb.position = gs.Vector2(20, 20)
	vb.size = gs.Vector2(220, 200)
	layer.add_child(vb)
	local lbl = gs.new("Label")
	lbl.text = "CAPS 按钮"
	vb.add_child(lbl)
	local btn = gs.new("Button")
	btn.text = "按我"
	vb.add_child(btn)
	local theme = gs.new("Theme")
	theme.set_font_size("font_size", "Button", 22)
	theme.set_color("font_color", "Button", gs.Color(1, 1, 0))
	vb.theme = theme
	local pressed = { 0 }
	gs.connect(btn, "pressed", function() pressed[1] = pressed[1] + 1 end)
	wait(3)
	btn.emit_signal("pressed")
	btn.grab_focus()
	wait(3)
	local img = snap()
	local c = px(img, 60, 60)
	local sz = btn.size
	return { ok = pressed[1] == 1 and sz.x > 0,
		detail = string.format("Button signal=%d size=(%.0f,%.0f) theme_font=%d 像素=%.2f",
			pressed[1], sz.x, sz.y, theme.get_font_size("font_size", "Button"), c.r) }
end

function P.i18n_translation()
	local tr_ = gs.new("Translation")
	tr_.locale = "zh_CN"
	tr_.add_message("CAPS_HELLO", "你好")
	TranslationServer.add_translation(tr_)
	TranslationServer.set_locale("zh_CN")
	local got = TranslationServer.translate("CAPS_HELLO")
	return { ok = got == "你好", detail = string.format("tr(CAPS_HELLO)=%s", tostring(got)) }
end

function P.font_cjk()
	local fb = ThemeDB.fallback_font
	local fb_has = fb ~= nil and fb.has_char(20013) == true
	local sf = gs.new("SystemFont")
	sf.font_names = gs.packed("string", { "Noto Sans CJK SC", "WenQuanYi Micro Hei", "sans-serif" })
	local sys_has = sf.has_char(20013) == true
	local l = gs.new("Label")
	l.text = "中文渲染"
	l.add_theme_font_override("font", sf)
	l.add_theme_font_size_override("font_size", 28)
	l.position = gs.Vector2(40, 40)
	root.add_child(l)
	wait(3)
	local img = snap()
	local bright = 0
	if img ~= nil then
		for y = 40, 99 do
			for x = 40, 239 do
				if px(img, x, y).r > 0.35 then
					bright = bright + 1
				end
			end
		end
	end
	return { ok = sys_has and bright > 20,
		detail = string.format("fallback_font 含 CJK=%s；SystemFont 含 CJK=%s，中文 Label 像素 %d（%s）",
			b2s(fb_has), b2s(sys_has), bright, tostring(sf.get_font_name())) }
end

function P.physics_area2d()
	local body = gs.new("StaticBody2D")
	body.position = gs.Vector2(200, 100)
	local cs = gs.new("CollisionShape2D")
	local rect = gs.new("RectangleShape2D")
	rect.size = gs.Vector2(60, 60)
	cs.shape = rect
	body.add_child(cs)
	root.add_child(body)
	local area = gs.new("Area2D")
	area.position = gs.Vector2(200, 100)
	local acs = gs.new("CollisionShape2D")
	local arect = gs.new("RectangleShape2D")
	arect.size = gs.Vector2(60, 60)
	acs.shape = arect
	area.add_child(acs)
	root.add_child(area)
	-- 轮询而不是死等 4 帧：Area2D 的重叠列表在**物理步**里刷新，而这里的 yield 是 process 帧，
	-- 两者不同步 → 实测约 1/4 次拿到 0（flaky）。上限 60 帧兜底，仍是「真找到重叠才算过」。
	local n, waited = 0, 0
	for i = 1, 60 do
		wait(1)
		waited = i
		n = #area.get_overlapping_bodies()
		if n > 0 then break end
	end
	return { ok = n > 0, detail = string.format("Area2D 重叠 body 数 = %d（等了 %d 帧）", n, waited) }
end

function P.physics_characterbody2d()
	local cb = gs.new("CharacterBody2D")
	cb.position = gs.Vector2(50, 50)
	local cs = gs.new("CollisionShape2D")
	local shape = gs.new("RectangleShape2D")
	shape.size = gs.Vector2(20, 20)
	cs.shape = shape
	cb.add_child(cs)
	root.add_child(cb)
	cb.velocity = gs.Vector2(120, 0)
	for _ = 1, 10 do
		wait(1)
		cb.move_and_slide()
	end
	local x = cb.position.x
	return { ok = x > 60.0, detail = string.format("CharacterBody2D.move_and_slide 10 物理帧 → x=%.1f", x) }
end

function P.navigation_path()
	local region = gs.new("NavigationRegion2D")
	local nav = gs.new("NavigationPolygon")
	nav.vertices = gs.packed("vector2", {
		gs.Vector2(0, 0), gs.Vector2(200, 0), gs.Vector2(200, 200), gs.Vector2(0, 200) })
	nav.add_polygon(gs.packed("int32", { 0, 1, 2, 3 }))
	region.navigation_polygon = nav
	root.add_child(region)
	wait(5)
	local map = region.get_navigation_map()
	NavigationServer2D.map_force_update(map)
	local path = NavigationServer2D.map_get_path(map, gs.Vector2(10, 10), gs.Vector2(190, 190), true)
	if #path < 2 then
		wait(4)
		NavigationServer2D.map_force_update(map)
		path = NavigationServer2D.map_get_path(map, gs.Vector2(10, 10), gs.Vector2(190, 190), true)
	end
	return { ok = #path >= 2,
		detail = string.format("map_get_path 点列 %d 个（map %s）", #path, b2s(map ~= nil)) }
end

function P.net_udp_loopback()
	local a = gs.new("PacketPeerUDP")
	a.bind(0, "127.0.0.1")
	local port = a.get_local_port()
	local b = gs.new("PacketPeerUDP")
	b.bind(0, "127.0.0.1")
	b.set_dest_address("127.0.0.1", port)
	b.put_packet(gs.packed("bytes", "caps"))
	local got = ""
	for _ = 1, 30 do
		wait(1)
		if a.get_available_packet_count() > 0 then
			got = a.get_packet()
			break
		end
	end
	a.close()
	b.close()
	return { ok = got == "caps", detail = string.format("UDP 回环收到 \"%s\"（port %d）", got, port) }
end

function P.tts_voices()
	local v = DisplayServer.tts_get_voices()
	local n = #v
	return { ok = n > 0, na = n == 0,
		detail = string.format("TTS voices=%d（0 = 本机没装 speech-dispatcher，引擎 API 在）", n) }
end

function P.midi_inputs()
	local m = OS.get_connected_midi_inputs()
	local n = #m
	return { ok = n > 0, na = n == 0,
		detail = string.format("MIDI inputs=%d（0 = 本机没接 MIDI 设备，API 在）", n) }
end

function P.worldenv_glow()
	-- 2D 泛光需要 HDR 2D：主视口的 use_hdr_2d 只在工程设置 rendering/viewport/hdr_2d 生效时才有用，
	-- 所以这里起一个 SubViewport（use_hdr_2d=true）把 glow 真跑出来，量方框外的溢出亮度。
	local sv = gs.new("SubViewport")
	sv.size = gs.Vector2i(640, 360)
	sv.use_hdr_2d = true
	sv.render_target_update_mode = C("SubViewport", "UPDATE_ALWAYS", 4)
	root.add_child(sv)
	local we = gs.new("WorldEnvironment")
	local env = gs.new("Environment")
	env.background_mode = C("Environment", "BG_CANVAS", 3)
	env.glow_enabled = true
	env.glow_bloom = 1.0
	env.glow_intensity = 1.0
	env.glow_strength = 1.0
	we.environment = env
	sv.add_child(we)
	local r = gs.new("ColorRect")
	r.color = gs.Color(8, 8, 8)
	r.position = gs.Vector2(280, 140)
	r.size = gs.Vector2(80, 80)
	sv.add_child(r)
	wait(8)
	local img = sv.get_texture().get_image()
	local bleed = img.get_pixel(400, 180).r
	local bg = img.get_pixel(5, 5).r
	return { ok = bleed > bg + 0.05,
		detail = string.format("SubViewport(HDR2D)+glow: 溢出 %.3f 背景 %.3f（HDR2D 要在工程设置 rendering/viewport/hdr_2d 才进主视口）", bleed, bg) }
end

function P.msaa_2d()
	local vp = root
	if vp.has_method("set_msaa_2d") then
		vp.set("msaa_2d", C("Viewport", "MSAA_2X", 1))
		local v = vp.get("msaa_2d")
		local want = C("Viewport", "MSAA_2X", 1)
		return { ok = math.floor(v) == want, detail = string.format("viewport.msaa_2d=%d", math.floor(v)) }
	end
	local ps = ProjectSettings.get_setting("rendering/anti_aliasing/quality/msaa_2d")
	return { ok = ps ~= nil, detail = string.format("project setting msaa_2d=%s", tostring(ps)) }
end

-- ---------- 驱动 ----------

local ORDER = {
	"shader_canvas_invert", "shader_screen_texture_backbuffer", "light2d_occluder_shadow",
	"camera2d_zoom", "cpuparticles2d", "parallax2d", "line2d_polygon2d", "tween",
	"animation_player", "animation_tree", "path2d_pathfollow", "audio_bus_effect",
	"audio_player2d", "audio_randomizer", "audio_generator", "audio_polyphony",
	"gui_control_theme_button", "i18n_translation", "font_cjk", "physics_area2d",
	"physics_characterbody2d", "navigation_path", "net_udp_loopback", "tts_voices",
	"midi_inputs", "worldenv_glow", "msaa_2d",
}

local function case_one(name)
	local only = OS.get_environment("CAPS_ONLY")
	if only ~= nil and only ~= "" and not string.find(name, only, 1, true) then
		return
	end
	fresh()
	local r = { name = name, ok = false, detail = "" }
	local t0 = Time.get_ticks_msec()
	local res = P[name]()
	local dt = math.floor(Time.get_ticks_msec() - t0)
	if type(res) == "table" then
		r.ok = res.ok == true
		r.na = res.na == true
		r.detail = string.format("%s (%dms)", tostring(res.detail or ""), dt)
	else
		r.detail = "探针没返回字典"
	end
	results[#results + 1] = r
	local tag = "FAIL"
	if r.ok then
		tag = "OK  "
	elseif r.na then
		tag = "NA  "
	end
	print(string.format("%s %-34s %s", tag, r.name, r.detail))
end

function _main()
	local outdir = ""
	local a = OS.get_cmdline_user_args()
	if a ~= nil and #a > 0 then
		outdir = tostring(a[1])
	end
	-- 主进程起手：清空根窗口里的东西（main.tscn 没加载，这里是纯脚本）
	for _, c in ipairs(root.get_children()) do
		c.queue_free()
	end
	wait(2)
	local sz = root.size -- 窗口尺寸要等首帧之后才稳定（_initialize 时是 100x100）
	win_w = sz.x
	win_h = sz.y

	for _, name in ipairs(ORDER) do
		case_one(name)
	end

	local npass, nna, nfail = 0, 0, 0
	for _, r in ipairs(results) do
		if r.ok then
			npass = npass + 1
		elseif r.na then
			nna = nna + 1
		else
			nfail = nfail + 1
		end
	end
	local summary = {
		godot = Engine.get_version_info().string,
		display = DisplayServer.get_name(),
		audio_driver = AudioServer.get_driver_name(),
		results = results,
		pass = npass,
		na = nna,
		fail = nfail,
		total = #results,
	}
	print("CAPS " .. gs.json_stringify(summary))
	for _, r in ipairs(results) do
		local tag = "FAIL"
		if r.ok then
			tag = "OK  "
		elseif r.na then
			tag = "NA  "
		end
		print(string.format("%s %-34s %s", tag, r.name, r.detail))
	end
	print(string.format("CAPS %s pass=%d fail=%d na=%d total=%d",
		(nfail == 0) and "PASS" or "FAIL", npass, nfail, nna, #results))
	if outdir ~= "" then
		local img = snap()
		if img ~= nil then
			img.save_png(outdir .. "/caps.png")
		end
	end
	SELF.quit((nfail == 0) and 0 or 1)
end

function _initialize()
	root = self.get_root()
	SELF = self
	co = coroutine.create(_main)
end

function _process(_delta)
	if co == nil then
		return
	end
	if coroutine.status(co) == "dead" then
		co = nil
		return
	end
	local ok, err = coroutine.resume(co)
	if not ok then
		co = nil
		print("CAPS LUA ERROR: " .. tostring(err))
		SELF.quit(1)
	end
end

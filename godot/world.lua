-- world.lua —— 「世界模型 → 真节点」的直接渲染器（ISO_WORLD=<world.json>）
--
-- 和 main.lua 的分工：
--   main.lua   读 trace（sim 逐 tick 的产出）→ 投影成画面，跟玩法绑在一起
--   world.lua  只读一份**纯数据的世界描述**（镜头/背景/格子/精灵/光/圆点/HUD）
--              → 建成真节点 → 出 png。不读 trace、不跑 sim、没有任何玩法规则。
--
-- 环境变量：ISO_WORLD=<abs world.json>   必填
--           WORLD_SHOT=<abs out.png>     给了就在第 capture_after 帧后截图并退出
--           WORLD_DUMP=<abs nodes.json>  给了就把建好的节点清单写出去（判据用）
--
-- 纪律与 main.lua 一致：素材尺度从帧图 alpha 包围盒现算（不读 manifest，单位不统一），
-- 素材缺失 → 跳过该图层（绝不崩）；没有 ffi / 拿不到 Image API → 退回兜底常量。
-- 世界模型里没有任何字段会影响玩法（这里根本没有 sim）。

local WORLD = nil

-- ---------- 素材：加载 + 度量（与 main.lua 同一套算法） ----------

local assets = {}          -- key -> { frames = {tex…}, scale, feet_dy, bbox_h }
local loaded_frames = 0

local function new_meas()
	return { y0 = math.huge, y1 = -math.huge, cell_h = 0, n = 0 }
end

local function feed_meas(m, img)
	if not m then return end
	local ok, r = pcall(function() return img.get_used_rect() end)
	if ok and type(r) == "table" and (r.w or 0) > 0 and (r.h or 0) > 0 then
		local sz = img.get_size()
		if type(sz) == "table" and (sz.y or 0) > 0 then m.cell_h = sz.y end
		if r.y < m.y0 then m.y0 = r.y end
		if r.y + r.h > m.y1 then m.y1 = r.y + r.h end
		m.n = m.n + 1
	end
end

-- 度量 → (scale, feet_dy)：最高的那一帧在屏幕上正好 visible_h px，脚底 = bbox 底边
local function meas_scale(m, visible_h, fb_bbox_h, fb_feet_dy)
	if not m or m.n == 0 or m.y1 <= m.y0 or m.cell_h <= 0 then
		return visible_h / fb_bbox_h, fb_feet_dy, fb_bbox_h
	end
	local bbox_h = m.y1 - m.y0
	return visible_h / bbox_h, m.y1 - m.cell_h * 0.5, bbox_h
end

local function load_asset(name, spec)
	if assets[name] then return assets[name] end
	local ps = gs.singleton("ProjectSettings")
	local pattern = spec.pattern or ("res://assets/" .. name .. "/" .. name .. "_%d.png")
	local count = tonumber(spec.count) or 1
	local into, m = {}, new_meas()
	for i = 0, count - 1 do
		local p = string.format(pattern, i)
		local img = gs.new("Image")
		local err = img.load(ps.globalize_path(p))
		if err == 0 then
			local t = gs.new("ImageTexture")
			t.set_image(img)
			into[#into + 1] = t
			loaded_frames = loaded_frames + 1
			feed_meas(m, img)
		end
	end
	local a = { frames = into, n = #into }
	if a.n > 0 then
		local vis = tonumber(spec.visible_h) or 96.0
		a.scale, a.feet_dy, a.bbox_h = meas_scale(m, vis,
			tonumber(spec.fallback_bbox_h) or 167.0, tonumber(spec.fallback_feet_dy) or 87.0)
	else
		a.scale = tonumber(spec.scale) or 1.0
		a.feet_dy = tonumber(spec.feet_dy) or 0.0
	end
	assets[name] = a
	return a
end

-- ---------- 小工具 ----------

local function make_frames(list, looped)
	local sf = gs.new("SpriteFrames")
	sf.set_animation_speed("default", 8.0)
	sf.set_animation_loop("default", looped == true)
	for i = 1, #list do
		sf.add_frame("default", list[i])
	end
	return sf
end

local function make_disc_tex(radius)
	local n = math.max(8, math.floor(radius * 2 + 2))
	local img = gs.static("Image", "create", n, n, false, 5) -- FORMAT_RGBA8
	img.fill(gs.Color(0, 0, 0, 0))
	local c = (n - 1) * 0.5
	for y = 0, n - 1 do
		for x = 0, n - 1 do
			local dx, dy = x - c, y - c
			local d = math.sqrt(dx * dx + dy * dy)
			if d <= radius then
				img.set_pixel(x, y, gs.Color(1, 1, 1, 1))
			end
		end
	end
	local t = gs.new("ImageTexture")
	t.set_image(img)
	return t, n
end

local function make_grid_tex(cell, bg, line)
	local img = gs.static("Image", "create", cell, cell, false, 5)
	img.fill(gs.Color(bg[1], bg[2], bg[3], bg[4] or 1.0))
	local lc = gs.Color(line[1], line[2], line[3], line[4] or 1.0)
	for x = 0, cell - 1 do
		img.set_pixel(x, 0, lc)
		img.set_pixel(x, cell - 1, lc)
	end
	for y = 0, cell - 1 do
		img.set_pixel(0, y, lc)
		img.set_pixel(cell - 1, y, lc)
	end
	local t = gs.new("ImageTexture")
	t.set_image(img)
	return t
end

local function make_glow_tex()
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

-- 浮点数组 → Vector2 / Color（世界模型里一律写成 [x, y] / [r,g,b,a]）
local function v2(a, dx, dy)
	return gs.Vector2(tonumber(a and a[1]) or dx or 0, tonumber(a and a[2]) or dy or 0)
end

local function col(a, dr, dg, db, da)
	a = a or {}
	return gs.Color(tonumber(a[1]) or dr or 1, tonumber(a[2]) or dg or 1,
		tonumber(a[3]) or db or 1, tonumber(a[4]) or da or 1)
end

-- ---------- 建场景 ----------

local built = {}          -- 记下建了什么（WORLD_DUMP 用）

local function build_world(root)
	local rs = gs.singleton("RenderingServer")
	local cc = WORLD.clear_color or { 0.07, 0.08, 0.11 }
	rs.set_default_clear_color(col(cc, 0.07, 0.08, 0.11, 1.0))

	-- 1) 相机
	local camspec = WORLD.camera or {}
	local cam = gs.new("Camera2D")
	cam.name = "Cam"
	cam.position = v2(camspec.position, 320, 180)
	local z = tonumber(camspec.zoom) or 1.0
	cam.zoom = gs.Vector2(z, z)
	cam.ignore_rotation = true
	root.add_child(cam)
	cam.make_current()
	built.camera = { pos = cam.position, zoom = z }
	built.cam_node = cam

	local nbg, ngrid, nspr, ndot, nlight, nhud = 0, 0, 0, 0, 0, 0

	-- 2) 背景（一张铺满的图，名字按 assets/<name>/<file> 找）
	if WORLD.background then
		local b = WORLD.background
		local ps = gs.singleton("ProjectSettings")
		-- 背景图：按 file 找；Image.load 认扩展名（JPEG 存成 .png 会加载失败），
		-- 所以找不到就按同名换 .png/.jpg/.jpeg 再试一次（图片模型吐什么格式不由我们定）。
		local base = "res://assets/" .. tostring(b.name) .. "/" .. tostring(b.file or "bmap.png")
		local cands = { b.path or base }
		local stem = base:gsub("%.%w+$", "")
		cands[#cands + 1] = stem .. ".png"
		cands[#cands + 1] = stem .. ".jpg"
		cands[#cands + 1] = stem .. ".jpeg"
		local img = gs.new("Image")
		local loaded = false
		for ci = 1, #cands do
			if img.load(ps.globalize_path(cands[ci])) == 0 then loaded = true break end
		end
		if loaded then
			local t = gs.new("ImageTexture")
			t.set_image(img)
			local bg = gs.new("Sprite2D")
			bg.name = "Background"
			bg.texture = t
			bg.centered = true
			local sz = WORLD.size or { 640, 360 }
			bg.position = v2(b.position, sz[1] * 0.5, sz[2] * 0.5)
			local sc = tonumber(b.scale) or (sz[1] / (img.get_width() or sz[1]))
			bg.scale = gs.Vector2(sc, sc)
			bg.z_index = tonumber(b.z) or -1
			root.add_child(bg)
			nbg = nbg + 1
		end
	end

	-- 3) 格子（TileMapLayer + 程序化 TileSet）
	if WORLD.grid then
		local gspec = WORLD.grid
		local cell = math.floor(tonumber(gspec.cell) or 40)
		local cols = math.floor(tonumber(gspec.cols) or 0)
		local rows = math.floor(tonumber(gspec.rows) or 0)
		if cols > 0 and rows > 0 then
			local tex_t = make_grid_tex(cell,
				gspec.bg or { 0.10, 0.11, 0.15, 1.0 },
				gspec.line or { 0.20, 0.22, 0.28, 1.0 })
			local ts = gs.new("TileSet")
			ts.tile_size = gs.Vector2i(cell, cell)
			local src = gs.new("TileSetAtlasSource")
			src.texture = tex_t
			src.texture_region_size = gs.Vector2i(cell, cell)
			src.create_tile(gs.Vector2i(0, 0))
			ts.add_source(src, 0)
			local board = gs.new("TileMapLayer")
			board.name = "Grid"
			board.position = v2(gspec.origin, 0, 0)
			board.tile_set = ts
			for cy = 0, rows - 1 do
				for cx = 0, cols - 1 do
					board.set_cell(gs.Vector2i(cx, cy), 0, gs.Vector2i(0, 0), 0)
				end
			end
			root.add_child(board)
			ngrid = 1
		end
	end

	-- 4) 精灵（世界里的实体：角色/道具/特效——纯静态，frame 由世界模型直接给）
	local sprites = WORLD.sprites or {}
	for i = 1, #sprites do
		local s = sprites[i]
		local a = load_asset(tostring(s.asset), s)
		if a.n > 0 then
			local sf_frames = make_frames(a.frames, s.looped == true)
			local spr = gs.new("AnimatedSprite2D")
			spr.name = tostring(s.id or ("spr" .. i))
			spr.sprite_frames = sf_frames
			spr.centered = true
			local sc = tonumber(s.scale) or a.scale
			spr.scale = gs.Vector2(sc * (tonumber(s.scale_x) or 1.0), sc * (tonumber(s.scale_y) or 1.0))
			local pos = v2(s.pos, 0, 0)
			-- pos 是「脚底」：sprite 中心相对脚底 = feet_dy * scale（和 main.lua 同一个公式）
			spr.position = gs.Vector2(pos.x, pos.y - a.feet_dy * sc)
			spr.flip_h = s.flip == true or s.flip_h == true
			local tint = s.tint or s.modulate
			if tint then spr.modulate = col(tint, 1, 1, 1, 1) end
			if s.z then spr.z_index = math.floor(tonumber(s.z) or 0) end
			spr.play("default")
			spr.pause()
			local fr = math.floor(tonumber(s.frame) or 0)
			if fr < 0 then fr = 0 end
			if fr > a.n - 1 then fr = a.n - 1 end
			spr.frame = fr
			root.add_child(spr)
			nspr = nspr + 1
		end
	end

	-- 5) 圆点（纯色圆片：没有美术资源时的占位实体 / 标记点）
	local dots = WORLD.dots or {}
	for i = 1, #dots do
		local d = dots[i]
		local r = tonumber(d.radius) or 5.0
		local tex, n = make_disc_tex(r)
		local spr = gs.new("Sprite2D")
		spr.name = tostring(d.id or ("dot" .. i))
		spr.texture = tex
		spr.centered = true
		spr.position = v2(d.pos, 0, 0)
		spr.modulate = col(d.color, 1, 1, 1, 1)
		if d.ring then
			-- 环：用一个稍大的圆做底、内层再盖一个背景色的圆
			local tex2, _ = make_disc_tex(r * 1.6)
			spr.ring_tex = tex2
		end
		if d.z then spr.z_index = math.floor(tonumber(d.z) or 0) end
		root.add_child(spr)
		ndot = ndot + 1
	end

	-- 6) 光（PointLight2D + 程序化径向渐变）
	local lights = WORLD.lights or {}
	for i = 1, #lights do
		local l = lights[i]
		local light = gs.new("PointLight2D")
		light.name = tostring(l.id or ("light" .. i))
		light.texture = make_glow_tex()
		light.position = v2(l.pos, 0, 0)
		light.texture_scale = tonumber(l.scale) or 1.0
		light.color = col(l.color, 1, 1, 1, 1)
		light.energy = tonumber(l.energy) or 1.0
		root.add_child(light)
		nlight = nlight + 1
	end

	-- 7) HUD（CanvasLayer + Label）
	if WORLD.hud then
		local h = WORLD.hud
		local layer = gs.new("CanvasLayer")
		layer.name = "Hud"
		layer.layer = 1
		root.add_child(layer)
		if h.bg then
			local bg = gs.new("ColorRect")
			bg.color = col(h.bg_color, 0.12, 0.14, 0.18, 1.0)
			bg.position = v2(h.bg_pos, 0, 0)
			bg.size = v2(h.bg_size, 640, 40)
			layer.add_child(bg)
		end
		if h.text and tostring(h.text) ~= "" then
			local label = gs.new("Label")
			label.name = "HudLabel"
			label.position = v2(h.pos, 8, 6)
			label.add_theme_font_size_override("font_size", math.floor(tonumber(h.font_size) or 14))
			label.add_theme_color_override("font_color", col(h.color, 0.9, 0.92, 0.96, 1.0))
			label.text = tostring(h.text)
			layer.add_child(label)
			nhud = 1
		end
	end

	built.counts = {
		background = nbg, grid = ngrid, sprites = nspr, dots = ndot,
		lights = nlight, hud = nhud, frames = loaded_frames,
	}
	return built
end

-- ---------- 8) chunks：分块世界（程序生成）+ 视锥流式 + LOD ----------
-- 世界切成 size 像素的 chunk，内容只由 (seed, cx, cy) 决定（纯函数，无 random/time）。
-- 只有相机周围 view_radius 圈内的 chunk 才建节点；距离决定 LOD：
--   d<=1 NEAR：地形贴图 + 每个道具一个 Sprite2D（可挂逻辑/动画）
--   d==2 MID ：地形 + 道具烘进同一张贴图（整个 chunk 1 个节点）
--   d>=3 FAR ：只有地形平均色（8x8 贴图）
-- 结果是「活着的 chunk 恒等于 (2r+1)^2、节点数不随世界总尺寸涨」。
local chunk = { root = nil, cam = nil, spec = nil, live = {}, tex = {}, cur = nil, counts = { chunks = 0, props = 0 } }

local function lcg(s) return (s * 48271) % 2147483647 end

local function chunk_seed(seed, cx, cy)
	local M = 2147483646
	local s = ((tonumber(seed) or 1) % M + M) % M + 1
	local ax = ((cx % M) + M) % M
	local ay = ((cy % M) + M) % M
	s = lcg((s + ax * 7919) % 2147483647)
	s = lcg((s + ay * 104729) % 2147483647)
	if s == 0 then s = 1 end
	return s
end

local CHUNK_BIOME = {
	{ 0.19, 0.29, 0.21 },
	{ 0.33, 0.27, 0.19 },
	{ 0.21, 0.23, 0.29 },
}

local function chunk_data(spec, cx, cy)
	local s = chunk_seed(spec.seed, cx, cy)
	local bi = (s % #CHUNK_BIOME) + 1
	local props = {}
	local n = 3 + (s % 4)
	for i = 1, n do
		s = lcg((s + i * 1013) % 2147483647)
		local px = (s % 1000) / 1000
		s = lcg((s + i * 3571) % 2147483647)
		local py = (s % 1000) / 1000
		s = lcg((s + i * 977) % 2147483647)
		props[i] = { x = px, y = py, r = 4 + (s % 5), kind = (s % 3) + 1 }
	end
	return { biome = bi, props = props }
end

local function chunk_tex(spec, cx, cy, lod)
	local key = cx .. "," .. cy .. "," .. lod
	local c = chunk.tex[key]
	if c then return c.tex, c.res end
	local data = chunk_data(spec, cx, cy)
	local b = CHUNK_BIOME[data.biome]
	local res = (lod == "far") and 8 or ((lod == "mid") and 64 or 32)
	local img = gs.static("Image", "create", res, res, false, 5)
	for y = 0, res - 1 do
		for x = 0, res - 1 do
			local h = ((x * 73856093) ~ (y * 19349663) ~ (data.biome * 83492791)) % 17
			local d = (h - 8) * 0.004
			img.set_pixel(x, y, gs.Color(b[1] + d, b[2] + d, b[3] + d, 1.0))
		end
	end
	if lod == "mid" then
		for i = 1, #data.props do
			local p = data.props[i]
			local px = math.floor(p.x * (res - 1) + 0.5)
			local py = math.floor(p.y * (res - 1) + 0.5)
			for dy = -1, 1 do
				for dx = -1, 1 do
					local xx, yy = px + dx, py + dy
					if xx >= 0 and yy >= 0 and xx < res and yy < res then
						img.set_pixel(xx, yy, gs.Color(0.62, 0.55, 0.36, 1.0))
					end
				end
			end
		end
	end
	local t = gs.new("ImageTexture")
	t.set_image(img)
	chunk.tex[key] = { tex = t, res = res }
	return t, res
end

local function chunk_lod(dist, spec)
	if dist <= math.floor(tonumber(spec.near) or 1) then return "near" end
	if dist <= math.floor(tonumber(spec.mid) or 2) then return "mid" end
	return "far"
end

local function build_chunk(spec, cx, cy, lod)
	local size = math.floor(tonumber(spec.size) or 256)
	local holder = gs.new("Node2D")
	holder.name = string.format("Chunk_%d_%d", cx, cy)
	holder.position = gs.Vector2(cx * size, cy * size)
	local t, res = chunk_tex(spec, cx, cy, lod)
	local bg = gs.new("Sprite2D")
	bg.name = "Terrain"
	bg.texture = t
	bg.centered = false
	local sc = size / res
	bg.scale = gs.Vector2(sc, sc)
	holder.add_child(bg)
	local n = 0
	if lod == "near" then
		local data = chunk_data(spec, cx, cy)
		for i = 1, #data.props do
			local p = data.props[i]
			local tex = make_disc_tex(p.r)
			local sp = gs.new("Sprite2D")
			sp.name = "prop" .. i
			sp.texture = tex
			sp.centered = true
			sp.position = gs.Vector2(p.x * size, p.y * size)
			sp.modulate = gs.Color(0.86, 0.78, 0.52, 1.0)
			holder.add_child(sp)
			n = n + 1
		end
	end
	return holder, n
end

function chunk.init(root, cam, spec)
	chunk.root = gs.new("Node2D")
	chunk.root.name = "Chunks"
	root.add_child(chunk.root)
	chunk.cam = cam
	chunk.spec = spec
	chunk.update(true)
end

function chunk.update(force)
	local spec = chunk.spec
	if not spec or not chunk.cam then return end
	local size = math.floor(tonumber(spec.size) or 256)
	local rad = math.floor(tonumber(spec.view_radius) or 2)
	local p = chunk.cam.position
	local ccx = math.floor(p.x / size)
	local ccy = math.floor(p.y / size)
	local sig = ccx .. ":" .. ccy .. ":" .. rad
	if not force and sig == chunk.cur then return end
	chunk.cur = sig

	-- 放掉视野外的
	for k, h in pairs(chunk.live) do
		local sx, sy = k:match("^(-?%d+):(-?%d+)$")
		sx, sy = tonumber(sx), tonumber(sy)
		local d = math.max(math.abs(sx - ccx), math.abs(sy - ccy))
		if d > rad then
			chunk.root.remove_child(h)
			h.queue_free()
			chunk.live[k] = nil
		end
	end
	-- 建视野内的
	for cy = ccy - rad, ccy + rad do
		for cx = ccx - rad, ccx + rad do
			local k = cx .. ":" .. cy
			if not chunk.live[k] then
				local d = math.max(math.abs(cx - ccx), math.abs(cy - ccy))
				local h, n = build_chunk(spec, cx, cy, chunk_lod(d, spec))
				chunk.root.add_child(h)
				chunk.live[k] = h
			end
		end
	end
	local nc, np = 0, 0
	for k, h in pairs(chunk.live) do
		nc = nc + 1
		np = np + (h.get_child_count() - 1)
	end
	chunk.counts.chunks = nc
	chunk.counts.props = np
end

-- ---------- 场景脚本回调 ----------

local shot_path = ""
local dump_path = ""
local capture_after = 3
local frames_drawn = 0
local shot_done = false
local shot_pending = false
local quit_pending = false

local function _capture(path)
	local img = self.get_viewport().get_texture().get_image()
	img.save_png(path)
	print(string.format("[world] shot %s %dx%d", path, img.get_width(), img.get_height()))
end

function _on_post_draw()
	if shot_pending then
		shot_pending = false
		_capture(shot_path)
		shot_done = true
		quit_pending = true
	end
end

function _ready()
	io.stdout:setvbuf("line")
	local os_env = gs.singleton("OS").get_environment
	local wpath = os_env("ISO_WORLD")
	if wpath == "" then
		gs.error("ISO_WORLD 未设置（world.lua 需要一份世界模型 json）")
		self.get_tree().quit(2)
		return
	end
	local f = io.open(wpath, "r")
	if not f then
		gs.error("打不开 ISO_WORLD: " .. wpath)
		self.get_tree().quit(2)
		return
	end
	local body = f:read("*a")
	f:close()
	local ok, tbl = pcall(gs.json_parse, body)
	if not ok or type(tbl) ~= "table" then
		gs.error("世界模型不是合法 JSON: " .. wpath)
		self.get_tree().quit(2)
		return
	end
	WORLD = tbl
	shot_path = os_env("WORLD_SHOT")
	dump_path = os_env("WORLD_DUMP")
	if WORLD.capture then
		capture_after = math.floor(tonumber(WORLD.capture.frame) or 3)
	end
	if WORLD.chunks then
		local camspec = WORLD.camera or {}
		local mid = WORLD.size or { 640, 360 }
		camspec.position = camspec.position or { mid[1] * 0.5, mid[2] * 0.5 }
		WORLD.camera = camspec
	end
	local info = build_world(self)
	-- chunks：分块世界（程序生成），相机位置可被 WORLD_CAM="x,y" 覆盖（流式测试用）
	if WORLD.chunks then
		local sp = WORLD.chunks
		local camov = os_env("WORLD_CAM")
		if camov ~= "" then
			local tx, ty = camov:match("^(-?[%d%.]+),(-?[%d%.]+)$")
			if tx then
				info.cam_node.position = gs.Vector2(tonumber(tx), tonumber(ty))
				info.camera = { pos = info.cam_node.position, zoom = info.camera.zoom, override = camov }
			end
		end
		chunk.init(self, info.cam_node, sp)
		info.counts.chunks = chunk.counts.chunks
		info.counts.chunkprops = chunk.counts.props
	end
	gs.connect(gs.singleton("RenderingServer"), "frame_post_draw", _on_post_draw)
	print(string.format("[world] %s schema=%s size=%s nodes: bg=%d grid=%d sprites=%d dots=%d lights=%d hud=%d frames=%d chunks=%d chunkprops=%d",
		wpath, tostring(WORLD.schema or "?"),
		tostring(WORLD.size and (WORLD.size[1] .. "x" .. WORLD.size[2]) or "?"),
		info.counts.background, info.counts.grid, info.counts.sprites, info.counts.dots,
		info.counts.lights, info.counts.hud, info.counts.frames,
		info.counts.chunks or 0, info.counts.chunkprops or 0))
	if dump_path ~= "" then
		local df = io.open(dump_path, "w")
		if df then
			df:write(gs.json_stringify({ schema = "world_nodes/v1", counts = info.counts, camera = info.camera }))
			df:close()
		end
	end
end

function _process(_delta)
	if quit_pending then
		quit_pending = false
		self.get_tree().quit(0)
		return
	end
	frames_drawn = frames_drawn + 1
	if chunk.root then chunk.update() end
	if shot_path ~= "" and not shot_done and not shot_pending and frames_drawn >= capture_after then
		shot_pending = true
	end
end

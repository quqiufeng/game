-- world3d.lua —— 「世界模型 → 真 3D 节点」的直接渲染器（ISO_WORLD3D=<world.json>）
--
-- 和 world.lua 的分工：
--   world.lua   2D 平面投影（Node2D / Sprite2D，没有角度）
--   world3d.lua 3D 透视（Node3D / Camera3D 俯角 / 光照 / 阴影 / 立体道具）
--               + 分块流式（只有视野内的 chunk 才建节点）+ 三档 LOD
--
-- 环境变量：ISO_WORLD3D=<abs world.json>  必填
--           WORLD_SHOT=<abs out.png>      第 capture_after 帧后截图并退出
--           WORLD_DUMP=<abs nodes.json>   节点清单（判据用）
--           WORLD_CAM="x,z"               覆盖相机注视点（流式判据用）
--
-- 纪律：chunk 内容只由 (seed, cx, cy) 的纯函数决定（lcg，无 random / 无时间），
-- 同 world 同相机 → 逐字节相同的 png；没有 ffi / 素材缺失 → 跳过该层，绝不崩。

local WORLD = nil
local assets = {}

-- ---------- 小工具 ----------

local function lcg(s) return (s * 48271) % 2147483647 end

local function rnd(state, mod)
	return lcg(state) % mod
end

local function make_patrol(seed, x, z, radius, count, area)
	local pts = {}
	local st = math.max(1, math.floor(seed or 1)) % 2147483646
	for i = 1, count do
		st = lcg((st + 1013) % 2147483647)
		if area then
			-- 「到处走」模式：路点在 area=[x0,z0,x1,z1] 整个矩形里撒（覆盖全图），不是绕某点的环
			local u = (st % 10000) / 10000
			st = lcg((st + 7919) % 2147483647)
			local v = (st % 10000) / 10000
			pts[#pts + 1] = { x = area[1] + (area[3] - area[1]) * u, z = area[2] + (area[4] - area[2]) * v }
		else
			local a = (st % 3600) / 3600 * 2 * math.pi
			st = lcg((st + 7919) % 2147483647)
			local r = radius * (0.45 + 0.55 * ((st % 1000) / 1000))
			pts[#pts + 1] = { x = x + math.cos(a) * r, z = z + math.sin(a) * r }
		end
	end
	return pts
end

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

local BIOME = {
	{ 0.20, 0.30, 0.18 },  -- grass
	{ 0.36, 0.30, 0.20 },  -- dirt
	{ 0.24, 0.26, 0.32 },  -- stone
}

-- 每个 chunk 的道具：只靠 lcg 派生，同 (seed,cx,cy) 恒定
local function chunk_data(spec, cx, cy)
	local s = chunk_seed(spec.seed, cx, cy)
	local biome = (s % #BIOME) + 1
	local props = {}
	local n = 4 + (s % 5)
	for i = 1, n do
		s = lcg((s + i * 1013) % 2147483647)
		local px = (s % 1000) / 1000
		s = lcg((s + i * 3571) % 2147483647)
		local pz = (s % 1000) / 1000
		s = lcg((s + i * 977) % 2147483647)
		local kind = (s % 3) + 1          -- 1 rock / 2 pillar / 3 tree
		s = lcg((s + i * 5501) % 2147483647)
		local hh = 0.6 + (s % 100) / 100 * 1.6   -- 高度倍率
		props[i] = { x = px, z = pz, kind = kind, h = hh }
	end
	return { biome = biome, props = props }
end

-- ---------- 贴图（程序化，纯函数） ----------

local function chunk_tex(spec, cx, cy, lod)
	local key = cx .. "," .. cy .. "," .. lod
	local c = spec._tex[key]
	if c then return c end
	local data = chunk_data(spec, cx, cy)
	local b = BIOME[data.biome]
	local res = (lod == "far") and 8 or ((lod == "mid") and 32 or 64)
	local img = gs.static("Image", "create", res, res, false, 5)
	for y = 0, res - 1 do
		for x = 0, res - 1 do
			local h = ((x * 73856093) ~ (y * 19349663) ~ (data.biome * 83492791)) % 23
			local d = (h - 11) * 0.0045
			img.set_pixel(x, y, gs.Color(b[1] + d, b[2] + d, b[3] + d, 1.0))
		end
	end
	local t = gs.new("ImageTexture")
	t.set_image(img)
	spec._tex[key] = t
	return t
end

-- ---------- 素材（Sprite3D 公告板用真帧图） ----------

local function load_sprite_tex(pattern, count)
	local key = pattern .. "#" .. tostring(count)
	local a = assets[key]
	if a then return a end
	local ps = gs.singleton("ProjectSettings")
	local list = {}
	for i = 0, count - 1 do
		local p = string.format(pattern, i)
		local img = gs.new("Image")
		if img.load(ps.globalize_path(p)) == 0 then
			-- mipmap：sprite 在俯视相机里被缩小 ~5 倍，没有 mipmap 边缘会闪 + 锯齿（看着像没融合）
			img.generate_mipmaps()
			local t = gs.new("ImageTexture")
			t.set_image(img)
			list[#list + 1] = t
		end
	end
	assets[key] = list
	return list
end

-- 接触阴影：脚下贴一片径向渐变黑洞（没有它 sprite 像贴纸浮在地上）
local shadow_tex = nil
local function get_shadow_tex()
	if shadow_tex then return shadow_tex end
	local n = 64
	local img = gs.static("Image", "create", n, n, false, 5)
	img.fill(gs.Color(1, 1, 1, 0))
	for y = 0, n - 1 do
		for x = 0, n - 1 do
			local dx = (x + 0.5) / n * 2 - 1
			local dy = (y + 0.5) / n * 2 - 1
			local d = math.sqrt(dx * dx + dy * dy)
			local a = 1 - d
			if a > 0 then
				a = a * a
				img.set_pixel(x, y, gs.Color(1, 1, 1, a))
			end
		end
	end
	local t = gs.new("ImageTexture")
	t.set_image(img)
	shadow_tex = t
	return t
end

-- ---------- 场景 ----------

local built = {}
local chunk = { root = nil, cam = nil, spec = nil, live = {}, cur = nil, counts = { chunks = 0, props = 0 } }

local function chunk_lod(dist, spec)
	if dist <= math.floor(tonumber(spec.near) or 1) then return "near" end
	if dist <= math.floor(tonumber(spec.mid) or 2) then return "mid" end
	return "far"
end

local mat_cache = {}

local function solid_mat(r, g, b, rough, metallic)
	local key = string.format("%.3f,%.3f,%.3f,%.2f,%.2f", r, g, b, rough or 1.0, metallic or 0.0)
	local m = mat_cache[key]
	if m then return m end
	m = gs.new("StandardMaterial3D")
	m.albedo_color = gs.Color(r, g, b, 1.0)
	m.roughness = rough or 1.0
	m.metallic = metallic or 0.0
	mat_cache[key] = m
	return m
end

local function make_prop(p, size, lod)
	-- near：立体道具（rock=压扁球 / pillar=方柱 / tree=树干+树冠 两节点合进一个 Node3D）
	if p.kind == 1 then
		local m = gs.new("SphereMesh")
		local r = 6 + p.h * 6
		m.radius = r
		m.height = r * 1.2
		local mi = gs.new("MeshInstance3D")
		mi.mesh = m
		mi.material_override = solid_mat(0.52, 0.50, 0.46, 0.95)
		mi.position = gs.Vector3(p.x * size, r * 0.5, p.z * size)
		mi.cast_shadow = 1
		return mi
	elseif p.kind == 2 then
		local h = 24 + p.h * 40
		local m = gs.new("BoxMesh")
		m.size = gs.Vector3(10, h, 10)
		local mi = gs.new("MeshInstance3D")
		mi.mesh = m
		mi.material_override = solid_mat(0.60, 0.56, 0.48, 0.9)
		mi.position = gs.Vector3(p.x * size, h * 0.5, p.z * size)
		mi.cast_shadow = 1
		return mi
	else
		local holder = gs.new("Node3D")
		holder.position = gs.Vector3(p.x * size, 0, p.z * size)
		local h = 26 + p.h * 26
		local trunk = gs.new("CylinderMesh")
		trunk.top_radius = 3
		trunk.bottom_radius = 4
		trunk.height = h
		local tm = gs.new("MeshInstance3D")
		tm.mesh = trunk
		tm.material_override = solid_mat(0.36, 0.26, 0.17, 1.0)
		tm.position = gs.Vector3(0, h * 0.5, 0)
		tm.cast_shadow = 1
		holder.add_child(tm)
		local crown = gs.new("SphereMesh")
		crown.radius = 16
		crown.height = 26
		local cm = gs.new("MeshInstance3D")
		cm.mesh = crown
		cm.material_override = solid_mat(0.20, 0.42, 0.20, 0.95)
		cm.position = gs.Vector3(0, h + 6, 0)
		cm.cast_shadow = 1
		holder.add_child(cm)
		return holder
	end
end

local function build_chunk(spec, cx, cy, lod)
	local size = math.floor(tonumber(spec.size) or 256)
	local holder = gs.new("Node3D")
	holder.name = string.format("C_%d_%d_%s", cx, cy, lod)
	local ox, oz = cx * size, cy * size
	holder.position = gs.Vector3(ox, 0, oz)

	-- 地形：PlaneMesh（XZ 平面）+ 程序化贴图
	local pm = gs.new("PlaneMesh")
	pm.size = gs.Vector2(size, size)
	local mi = gs.new("MeshInstance3D")
	mi.mesh = pm
	mi.position = gs.Vector3(size * 0.5, 0, size * 0.5)
	local mat = gs.new("StandardMaterial3D")
	mat.albedo_texture = chunk_tex(spec, cx, cy, lod)
	mat.roughness = 1.0
	mi.material_override = mat
	holder.add_child(mi)

	local nprops = 0
	if lod == "near" or lod == "mid" then
		local data = chunk_data(spec, cx, cy)
		local step = (lod == "near") and 1 or 2   -- mid 只留一半道具且用简单体
		for i = 1, #data.props, step do
			local pr = make_prop(data.props[i], size, lod)
			if pr then holder.add_child(pr); nprops = nprops + 1 end
		end
	end
	return holder, nprops
end


-- patrol 挂载（sprite 与 glb 模型共用）
local function attach_patrol(rec, s, px, pz, i)
	if not s.patrol then return end
	local pg = s.patrol
	local rad = tonumber(pg.radius) or 120
	local cnt = math.max(2, math.floor(tonumber(pg.points) or 5))
	local pseed = tonumber(pg.seed) or (i * 7919 + 13)
	-- patrol.area=[x0,z0,x1,z1] = 全图游走（世界坐标矩形）；否则是绕出生点的环
	local area = pg.area
	if type(area) == "table" and #area >= 4 then
		area = { tonumber(area[1]) or 0, tonumber(area[2]) or 0, tonumber(area[3]) or 0, tonumber(area[4]) or 0 }
	else
		area = nil
	end
	rec.patrol = make_patrol(pseed, px, pz, rad, cnt, area)
	rec.wp = math.floor(tonumber(pg.start) or 1)
	if rec.wp < 1 or rec.wp > #rec.patrol then rec.wp = 1 end
	rec.cx, rec.cz = px, pz
	rec.heading = tonumber(pg.heading) or 0
	rec.speed = tonumber(pg.speed) or 80
	rec.turn_rate = tonumber(pg.turn_rate) or 360
	rec.stride = tonumber(pg.stride) or (tonumber(s.visible_h) and tonumber(s.visible_h) * 0.28) or 22
	rec.moving = false
end


-- ---------- toon / cel 着色器（GLB 模型用；world3d 的 Sprite3D 不走这里） ----------
-- 纪律：只用 sun_dir（由相机参数的 sun_pitch/sun_yaw 算出的**常量**）+ 世界法线，
-- 不读时间、不读噪声 → 同 tick 同相机逐字节相同（world3d 判据）。
-- 光照直接做在 unshaded 里（banded lambert：3 档 + rim），不依赖 light() 回调。
local TOON_SHADER = [[
shader_type spatial;
render_mode unshaded, cull_back;

uniform sampler2D albedo_tex : source_color, filter_linear_mipmap;
uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);
uniform vec3 sun_col : source_color = vec3(1.0, 0.96, 0.89);
uniform vec3 amb_col : source_color = vec3(0.52, 0.58, 0.72);
uniform vec3 rim_col : source_color = vec3(0.70, 0.80, 1.0);
uniform float rim_gain = 0.22;

varying vec3 wn;
varying vec3 wp;

void vertex() {
	// NORMAL 在这里已被骨骼蒙皮过（Godot 4 的 vertex() 在 skinning 之后调）
	wn = normalize((MODEL_MATRIX * vec4(NORMAL, 0.0)).xyz);
	wp = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	vec3 alb = texture(albedo_tex, UV).rgb;
	vec3 n = normalize(wn);
	float ndl = dot(n, normalize(sun_dir));
	float lit = ndl > 0.55 ? 1.0 : (ndl > 0.05 ? 0.68 : 0.48);
	vec3 col = alb * (amb_col * 0.55 + sun_col * lit);
	vec3 v = normalize(CAMERA_POSITION_WORLD - wp);
	float rim = pow(1.0 - clamp(dot(n, v), 0.0, 1.0), 3.0);
	ALBEDO = col + rim_col * rim * rim_gain;
}
]]

-- 描边：反面剔除 + 沿法线外扩（next_pass，画在 toon 之前）
--   width 是**模型空间**单位（模型高 2.0）→ 缩放后自动等比
local OUTLINE_SHADER = [[
shader_type spatial;
render_mode unshaded, cull_front;

uniform float width = 0.022;
uniform vec3 col : source_color = vec3(0.05, 0.07, 0.13);

void vertex() {
	VERTEX += NORMAL * width;
}

void fragment() {
	ALBEDO = col;
}
]]

-- 太阳方向（朝光源）：sun.rotation_degrees = (pitch, yaw, 0)（Godot 欧拉序 YXZ）
--   朝光源 = basis * (0,0,1) = (cos(p)*sin(y), -sin(p), cos(p)*cos(y))
local function sun_dir_of(cs)
	local p = math.rad(tonumber(cs.sun_pitch) or -52)
	local y = math.rad(tonumber(cs.sun_yaw) or -38)
	return { math.cos(p) * math.sin(y), -math.sin(p), math.cos(p) * math.cos(y) }
end

-- 递归找 MeshInstance3D（glb 的网格挂在 Rig 下面）
local function collect_meshes(n, out)
	if n.__class == "MeshInstance3D" then out[#out + 1] = n end
	local cc = n.get_child_count and n.get_child_count() or 0
	for i = 0, cc - 1 do collect_meshes(n.get_child(i), out) end
end

-- 给一个 glb 实例套 toon 材质（每个 surface 各自留贴图）
local function apply_toon(inst, sun, opts)
	local meshes = {}
	collect_meshes(inst, meshes)
	local toon_sh = gs.new("Shader")
	toon_sh.code = TOON_SHADER
	local out_sh = gs.new("Shader")
	out_sh.code = OUTLINE_SHADER
	local out_mat = gs.new("ShaderMaterial")
	out_mat.shader = out_sh
	out_mat.set_shader_parameter("width", tonumber(opts.outline) or 0.022)
	for i = 1, #meshes do
		local mi = meshes[i]
		local m = mi.mesh
		local ns = m and m.get_surface_count and m.get_surface_count() or 0
		for j = 0, ns - 1 do
			local src = m.surface_get_material(j)
			local mat = gs.new("ShaderMaterial")
			mat.shader = toon_sh
			if src and src.albedo_texture then
				mat.set_shader_parameter("albedo_tex", src.albedo_texture)
			end
			mat.set_shader_parameter("sun_dir", gs.Vector3(sun[1], sun[2], sun[3]))
			mat.next_pass = out_mat
			mi.set_surface_override_material(j, mat)
		end
	end
	return #meshes
end

local function build_world(root)
	local rs = gs.singleton("RenderingServer")
	built.counts = { chunks = 0, props = 0, sprites = 0, terrain = 0 }
	local bg = WORLD.clear_color or { 0.07, 0.08, 0.11 }
	rs.set_default_clear_color(gs.Color(bg[1], bg[2], bg[3], bg[4] or 1.0))

	-- 1) 世界根（Node3D）
	local w3 = gs.new("Node3D")
	w3.name = "World3D"
	root.add_child(w3)
	built.world = w3

	-- 2) 相机（透视 + 俯角）
	local cs = WORLD.camera or {}
	local tgt = cs.target or { 0, 0, 0 }
	local dist = tonumber(cs.distance) or 420
	local pitch = math.rad(tonumber(cs.pitch_deg) or 55)
	local cam = gs.new("Camera3D")
	cam.name = "Cam3D"
	cam.fov = tonumber(cs.fov) or 42
	cam.near = 1.0
	cam.far = tonumber(cs.far) or 4000
	local tx, ty, tz = tonumber(tgt[1]) or 0, tonumber(tgt[2]) or 0, tonumber(tgt[3]) or 0
	local px = tx
	local py = ty + math.sin(pitch) * dist
	local pz = tz + math.cos(pitch) * dist
	cam.position = gs.Vector3(px, py, pz)
	w3.add_child(cam)
	cam.look_at(gs.Vector3(tx, ty, tz), gs.Vector3(0, 1, 0))
	cam.current = true
	built.cam_dist = dist
	built.cam_pitch = pitch
	built.target = { tx, ty, tz }
	built.cam_node = cam
	built.camera = { pos = cam.position, target = gs.Vector3(tx, ty, tz),
		pitch_deg = tonumber(cs.pitch_deg) or 55, fov = cam.fov }

	-- 3) 光（方向光 + 阴影）
	local sun = gs.new("DirectionalLight3D")
	sun.name = "Sun"
	sun.rotation_degrees = gs.Vector3(tonumber(cs.sun_pitch) or -52, tonumber(cs.sun_yaw) or -38, 0)
	sun.light_energy = tonumber(cs.sun_energy) or 1.25
	sun.shadow_enabled = true
	w3.add_child(sun)
	built.sun_dir = sun_dir_of(cs)

	-- 4) 环境（环境光让背光面不发黑）
	local env = gs.new("Environment")
	env.background_mode = 1                      -- BG_COLOR
	env.background_color = gs.Color(bg[1], bg[2], bg[3], 1.0)
	env.ambient_light_source = 2                 -- AMBIENT_SOURCE_COLOR
	env.ambient_light_color = gs.Color(0.55, 0.62, 0.78, 1.0)
	env.ambient_light_energy = tonumber(cs.ambient) or 0.55
	local we = gs.new("WorldEnvironment")
	we.name = "Env"
	we.environment = env
	w3.add_child(we)

	-- 5) 精灵（Sprite3D 公告板：真帧图，站在 3D 世界里；可播帧动画 + 沿直线往返走）
	local nsprites = 0
	local sprites = WORLD.sprites or {}
	built.live_sprites = {}
	for i = 1, #sprites do
		local s = sprites[i]
		if s.asset and s.pattern then
			local texs = load_sprite_tex(s.pattern, math.floor(tonumber(s.count) or 1))
			local fr = math.floor(tonumber(s.frame) or 0)
			local t = texs[(fr % math.max(1, #texs)) + 1]
			if t then
				local sp = gs.new("Sprite3D")
				sp.name = tostring(s.id or ("spr" .. i))
				sp.texture = t
				sp.pixel_size = tonumber(s.pixel_size) or 1.0
				sp.billboard = 1              -- BILLBOARD_ENABLED
				sp.shaded = (s.shaded == true)
				sp.centered = true
				local pos = s.pos or { 0, 0, 0 }
				local px = tonumber(pos[1]) or 0
				local py = tonumber(pos[2]) or 30
				local pz = tonumber(pos[3]) or 0
				sp.position = gs.Vector3(px, py, pz)
				if s.visible_h then
					local th = t.get_height()
					local sc = tonumber(s.visible_h) / th
					sp.scale = gs.Vector3(sc, sc, sc)
				end
				-- 剪影硬边：默认 alpha 混合 + 无抗锯齿会让边缘发灰（像贴纸）；OPAQUE_PREPASS 先写深度再混合
				pcall(function() sp.alpha_cut = 2 end)
				w3.add_child(sp)
				nsprites = nsprites + 1
				-- 脚下接触阴影（贴地的一片径向黑洞，跟着身体走）
				local sh = not s.no_shadow and gs.new("Sprite3D") or nil
				if sh then
					sh.name = tostring(s.id or ("spr" .. i)) .. "_sh"
					sh.texture = get_shadow_tex()
					sh.billboard = 0
					sh.shaded = false
					sh.centered = true
					sh.rotation_degrees = gs.Vector3(-90, 0, 0)
					local sw = math.max(30, (tonumber(s.visible_h) or 64) * 1.0)
					sh.pixel_size = sw / 64
					sh.modulate = gs.Color(0.03, 0.025, 0.02, 0.9)
					sh.position = gs.Vector3(px, 0.6, pz)
					w3.add_child(sh)
				end
				-- 转身帧集（360° 原地转身素材）：给了 turn_pattern 就「转身用转身帧、走路用走路帧」
				local turn_frames, turn_n = nil, 0
				if s.turn_pattern then
					turn_frames = load_sprite_tex(s.turn_pattern, math.floor(tonumber(s.turn_count) or 24))
					turn_n = math.max(1, #turn_frames)
				end
				-- 四向走路帧集：pattern=侧面(+X)；front_pattern=正面(朝镜头)；back_pattern=背面(背对镜头)
				local front_frames, back_frames = nil, nil
				if s.front_pattern then
					front_frames = load_sprite_tex(s.front_pattern, math.floor(tonumber(s.front_count) or 16))
				end
				if s.back_pattern then
					back_frames = load_sprite_tex(s.back_pattern, math.floor(tonumber(s.back_count) or 16))
				end
				built.live_sprites[#built.live_sprites + 1] = {
					id = s.id,
					node = sp, shadow = sh, frames = texs, n = math.max(1, #texs),
					fps = tonumber(s.fps) or 10,
					frame0 = fr % math.max(1, #texs),
					cur = fr % math.max(1, #texs),
					x = px, y = py, z = pz,
					speed = tonumber(s.walk_speed) or 0,
					range = math.max(1, tonumber(s.walk_range) or 60),
					dx = tonumber(s.walk_dx) or 1,
					dz = tonumber(s.walk_dz) or 0,
					turn_frames = turn_frames, turn_n = turn_n,
					front_frames = front_frames, back_frames = back_frames,
					vis_h = tonumber(s.visible_h),
					flip = false,
					-- 只有 turn360 帧集、没给 turn_pattern 时：帧号 = 朝向角（老行为）
					turn360 = (s.turn360 == true) and (turn_frames == nil),
					face_deg = tonumber(s.face_deg),
					phase = tonumber(s.phase),
				}
				local rec = built.live_sprites[#built.live_sprites]
				attach_patrol(rec, s, px, pz, i)
			end
		elseif s.glb then
			-- 5b) 真 3D 模型（GLB，带骨骼动画）：resources 里已导入的 PackedScene
			local ps = gs.load(s.glb)
			local inst = nil
			if ps then
				local ok, o = pcall(function() return ps.instantiate() end)
				if ok then inst = o end
			end
			if inst then
				inst.name = tostring(s.id or ("mdl" .. i))
				local pos = s.pos or { 0, 0, 0 }
				local px = tonumber(pos[1]) or 0
				local py = tonumber(pos[2]) or 0
				local pz = tonumber(pos[3]) or 0
				inst.position = gs.Vector3(px, py, pz)
				local vh = tonumber(s.visible_h)
				if vh then
					-- 模型自身高 2.0（z -1..0.99）→ scale = visible_h / 2.0
					local sc = vh / 2.0
					inst.scale = gs.Vector3(sc, sc, sc)
				end
				-- 骨骼动画必须**确定性**：不靠 delta 自动播（那样同 tick 画面会漂）；
				-- 用 play()+pause() 定住，之后每 tick 用 seek(tick/60, true) 手工摆姿势
				local ap = inst.find_child("AnimationPlayer", true, false)
				local anim_len = 0
				local anim = tostring(s.anim or "walk")
				if ap and ap.has_animation(anim) then
					ap.play(anim)
					ap.pause()
					local an = ap.get_animation(anim)
					if an then anim_len = tonumber(an.length) or 0 end
				else
					ap = nil
				end
				if ap and anim_len <= 0 then anim_len = 1.0 end
				w3.add_child(inst)
				if s.toon ~= false then
					apply_toon(inst, built.sun_dir or { 0, 1, 0 }, s)
				end
				nsprites = nsprites + 1
				local hd = tonumber(s.face_deg) or 90
				inst.rotation_degrees = gs.Vector3(0, 90 - hd, 0)
				local rec = {
					id = s.id,
					node = inst, model = true, ap = ap, anim = anim, anim_len = anim_len,
					frames = {}, n = 1,
					fps = tonumber(s.fps) or 12, frame0 = 0, cur = 0,
					x = px, y = py, z = pz, speed = 0, range = 1, dx = 1, dz = 0,
					vis_h = vh, flip = false, face_deg = hd,
				}
				built.live_sprites[#built.live_sprites + 1] = rec
				attach_patrol(rec, s, px, pz, i)
			end
		end
	end
	built.counts.sprites = nsprites
	return built
end

-- 换贴图：按 visible_h 重算 scale（转身素材 240x400 / 走路素材 96x160 尺寸不同，要靠它等高）
local function set_sprite_tex(s, tex)
	if tex == nil then return end
	s.node.texture = tex
	if s.vis_h then
		local th = tex.get_height()
		if th and th > 0 then
			local sc = s.vis_h / th
			s.node.scale = gs.Vector3(sc, sc, sc)
		end
	end
end

-- 四向走路：把 heading 量化到最近的 90°，选对应帧集
--   0°=+X 侧面(原图)  90°=+Z 正面(朝镜头)  180°=-X 侧面(flip_h)  270°=-Z 背面
-- 没有对应帧集时回退到侧面（180° 用 flip_h 镜像）
local function pick_walk_set(s, heading, f)
	local a = heading % 360
	if a < 0 then a = a + 360 end
	local q = math.floor(a / 90 + 0.5) % 4
	local set, flip
	if q == 1 and s.front_frames then set, flip = s.front_frames, false
	elseif q == 3 and s.back_frames then set, flip = s.back_frames, false
	elseif q == 2 then set, flip = s.frames, true
	else set, flip = s.frames, false end
	local n = math.max(1, #set)
	return set[(f % n) + 1], flip
end

-- 朝向角 → 360° 素材帧号：素材 0=+X(右) 6=面向镜头(+Z) 12=-X 18=背向(-Z)
-- 24 帧分一圈 → 每帧 15°；给负角也能算（取模）。
local function heading_frame(deg, n)
	local per = 360 / n
	local f = math.floor(deg / per + 0.5) % n
	if f < 0 then f = f + n end
	return f
end

-- ---------- 小兵 AI：巡逻路点 → 平滑转身 → 走路（纯 tick 函数，同帧数同画面） ----------
-- 每只小兵有一圈路点（lcg 从 seed 派生，纯函数）；状态机每次 tick 走固定步长 dt=1/60：
--   · 还没朝向下一个路点 → 原地转身（turn360 帧按 heading 取帧，角速度 turn_rate deg/s）
--   · 朝向误差 < 3°      → 迈步走（walk 帧按**位移**推进，脚步不滑）
-- 朝向角约定：0=+X(右) 90=+Z(朝镜头/画面下) 180=-X 270=-Z(背向)

local patrol_seed = 1

local function wrap180(a)
	a = (a + 180) % 360
	if a < 0 then a = a + 360 end
	return a - 180
end

-- 巡逻状态机：每只小兵一个 s.state（纯 tick 派生，固定 dt，无随机/无时钟）
function apply_sprite_tick(tick)
	local live = built.live_sprites
	if not live then return end
	local dt = 1 / 60
	for i = 1, #live do
		local s = live[i]
		if s.patrol then
			-- ---- 巡逻模式（demo 用的就是这个）----
			local wp = s.patrol[s.wp]
			local dx, dz = wp.x - s.cx, wp.z - s.cz
			local dist = math.sqrt(dx * dx + dz * dz)
			local want = math.deg(math.atan2(dz, dx))
			local diff = wrap180(want - s.heading)
			local maxstep = s.turn_rate * dt
			local tex, flip
			if math.abs(diff) > 3 then
				-- 原地转身：位置不动，朝向一点点转过去
				s.heading = s.heading + math.max(-maxstep, math.min(maxstep, diff))
				s.moving = false
				if s.turn_frames and s.turn_n > 0 then
					tex = s.turn_frames[heading_frame(s.heading, s.turn_n) + 1]
					flip = false
				else
					tex = s.frames[s.cur + 1]
					flip = math.cos(math.rad(s.heading)) < 0
				end
			else
				s.heading = want
				if dist <= 0.5 then
					-- 到点：下一个路点（回绕）
					s.wp = s.wp % #s.patrol + 1
					s.moving = false
					tex, flip = pick_walk_set(s, s.heading, s.cur)
				else
					local move = math.min(dist, s.speed * dt)
					s.cx = s.cx + dx / dist * move
					s.cz = s.cz + dz / dist * move
					s.trav = (s.trav or 0) + move
					-- 走路帧由**位移**推进：每步 s.stride px、walk16 的 n 帧 = 2 步 → 脚不滑
					local f = math.floor(s.trav / s.stride * (s.n * 0.5)) % s.n
					s.cur = f
					-- 四向：按朝向选 侧面/正面/背面 帧集（同一 f，换向时步态相位不跳）
					tex, flip = pick_walk_set(s, s.heading, f)
					s.moving = true
				end
			end
			s.node.position = gs.Vector3(s.cx, s.y, s.cz)
			if s.model then
				-- 3D 模型：朝向用 rotation_y（模型默认朝 +Z，heading 90=+Z → 旋转 90-heading）
				s.node.rotation_degrees = gs.Vector3(0, 90 - s.heading, 0)
				if s.ap then
					-- 走路相位由**位移**推进（同 sprite 的 stride 语义）：trav/stride 步 → 一个 1s 循环
					local t = (s.moving and (s.trav or 0) / (s.stride * 2) or 0) % s.anim_len
					s.ap.seek(t, true)
				end
			else
				if tex and tex ~= s.node.texture then set_sprite_tex(s, tex) end
				if flip ~= nil and flip ~= s.flip then s.node.flip_h = flip; s.flip = flip end
			end
		else
			-- ---- 老的线性往返模式（兼容 world.json 没写 patrol 的 demo）----
			local t = tick * dt
			local f
			if s.turn_frames and s.turn_n > 0 then
				local h1 = math.deg(math.atan2(s.dz, s.dx))
				local heading, walking, along
				if s.speed > 0 then
					local tt = 180 / TURN_RATE
					local wt = s.range / s.speed
					local cyc = 2 * (tt + wt)
					local u = (t + (s.phase or 0)) % cyc
					if u < tt then heading, walking, along = h1 - 180 + 180 * (u / tt), false, 0
					elseif u < tt + wt then heading, walking, along = h1, true, s.range * ((u - tt) / wt)
					elseif u < 2 * tt + wt then heading, walking, along = h1 + 180 * ((u - tt - wt) / tt), false, s.range
					else heading, walking, along = h1 + 180, true, s.range * (1 - ((u - 2 * tt - wt) / wt)) end
				else
					heading, walking, along = s.face_deg or math.deg(math.atan2(s.dz, s.dx)), false, 0
				end
				s.node.position = gs.Vector3(s.x + s.dx * along, s.y, s.z + s.dz * along)
				local tex, flip
				if walking then
					f = (s.frame0 + math.floor(t * s.fps)) % s.n
					tex = s.frames[f + 1]
					flip = math.cos(math.rad(heading)) < 0
				else
					tex = s.turn_frames[heading_frame(heading, s.turn_n) + 1]
					flip = false
				end
				if tex and tex ~= s.node.texture then set_sprite_tex(s, tex) end
				if flip ~= s.flip then s.node.flip_h = flip; s.flip = flip end
			else
				local along = 0
				if s.speed > 0 then
					along = (t * s.speed) % (s.range * 2)
					if along > s.range then along = s.range * 2 - along end
					s.node.position = gs.Vector3(s.x + s.dx * along, s.y, s.z + s.dz * along)
				end
				f = (s.frame0 + math.floor(tick * s.fps / 60)) % s.n
				if f ~= s.cur then
					local tx = s.frames[(f or 0) + 1]
					if tx then set_sprite_tex(s, tx) end
					s.cur = f
				end
			end
		end
		-- 接触阴影跟着身体走（贴地，只跟 x/z）
		if s.shadow then
			local p = s.node.position
			s.shadow.position = gs.Vector3(p.x, 0.6, p.z)
		end
	end
end

-- ---------- 分块流式（相机注视点滑窗） ----------

local chunk_update

local function chunk_init(world, cam, cam_base, spec)
	chunk.root = gs.new("Node3D")
	chunk.root.name = "Chunks"
	world.add_child(chunk.root)
	chunk.cam = cam
	chunk.cam_base = cam_base or { 0, 0, 0 }
	chunk.spec = spec
	spec._tex = spec._tex or {}
	chunk_update(true)
end

chunk_update = function(force)
	local spec = chunk.spec
	if not spec or not chunk.cam then return end
	local size = math.floor(tonumber(spec.size) or 256)
	local rad = math.floor(tonumber(spec.view_radius) or 2)
	local cps = chunk.cam.position
	local ccx = math.floor(cps.x / size)
	local ccz = math.floor(cps.z / size)
	local sig = ccx .. ":" .. ccz .. ":" .. rad
	if not force and sig == chunk.cur then return end
	chunk.cur = sig

	for k, h in pairs(chunk.live) do
		local sx, sz = k:match("^(-?%d+):(-?%d+)$")
		sx, sz = tonumber(sx), tonumber(sz)
		local d = math.max(math.abs(sx - ccx), math.abs(sz - ccz))
		if d > rad then
			chunk.root.remove_child(h)
			h.queue_free()
			chunk.live[k] = nil
		end
	end
	for cz = ccz - rad, ccz + rad do
		for cx = ccx - rad, ccx + rad do
			local k = cx .. ":" .. cz
			if not chunk.live[k] then
				local d = math.max(math.abs(cx - ccx), math.abs(cz - ccz))
				local h = build_chunk(spec, cx, cz, chunk_lod(d, spec))
				chunk.root.add_child(h)
				chunk.live[k] = h
			end
		end
	end
	local nc, np = 0, 0
	for k, h in pairs(chunk.live) do
		nc = nc + 1
		if h.get_child_count then np = np + (h.get_child_count() - 1) end
	end
	chunk.counts.chunks = nc
	chunk.counts.props = np
end

-- ---------- 场景脚本回调 ----------

local shot_path, dump_path = "", ""
local capture_after = 4
local frames_drawn = 0
local shot_done = false
local shot_pending = false
local quit_pending = false

local function _capture(path)
	local img = self.get_viewport().get_texture().get_image()
	img.save_png(path)
	print(string.format("[world3d] shot %s %dx%d", path, img.get_width(), img.get_height()))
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
	local wpath = os_env("ISO_WORLD3D")
	if wpath == "" then
		gs.error("ISO_WORLD3D 未设置（world3d.lua 需要一份世界模型 json）")
		self.get_tree().quit(2)
		return
	end
	local f = io.open(wpath, "r")
	if not f then
		gs.error("打不开 ISO_WORLD3D: " .. wpath)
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
		capture_after = math.floor(tonumber(WORLD.capture.frame) or 4)
	end

	-- 相机注视点：WORLD_CAM="x,z" 覆盖（流式判据用）
	local cs = WORLD.camera or {}
	local tgt = cs.target or { 0, 0, 0 }
	local t = { tonumber(tgt[1]) or 0, tonumber(tgt[2]) or 0, tonumber(tgt[3]) or 0 }
	local camov = os_env("WORLD_CAM")
	if camov ~= "" then
		local ox, oz = camov:match("^(-?[%d%.]+),(-?[%d%.]+)$")
		if ox then
			t = { tonumber(ox), tonumber(t[2]), tonumber(oz) }
			cs.target = t
			WORLD.camera = cs
		end
	end

	local info = build_world(self)
	if WORLD.chunks then
		chunk_init(info.world, info.cam_node, t, WORLD.chunks)
		info.counts.chunks = chunk.counts.chunks
		info.counts.chunkprops = chunk.counts.props
	end
	gs.connect(gs.singleton("RenderingServer"), "frame_post_draw", _on_post_draw)
	print(string.format("[world3d] %s nodes: chunks=%d props=%d sprites=%d pitch=%s fov=%s",
		wpath, info.counts.chunks or 0, info.counts.chunkprops or 0, info.counts.sprites,
		tostring(info.camera.pitch_deg), tostring(info.camera.fov)))
	if dump_path ~= "" then
		local df = io.open(dump_path, "w")
		if df then
			df:write(gs.json_stringify({ schema = "world3d_nodes/v1", counts = info.counts,
				camera = { pitch_deg = info.camera.pitch_deg, fov = info.camera.fov } }))
			df:close()
		end
	end
end

-- 相机跟拍：WORLD.camera.follow="<sprite id>" → 注视点每 tick 贴到那只单位身上
-- （确定性：target 由 tick 状态算出，不读 delta/随机；四元没写 follow 时老行为不变）
local function follow_camera()
	local cs = WORLD and WORLD.camera
	local id = cs and cs.follow
	if not id then return end
	local live = built.live_sprites
	if not live then return end
	local gx, gy, gz, n = 0, 0, 0, 0
	for i = 1, #live do
		local s = live[i]
		if s.id == id then gx, gy, gz, n = gx + s.cx, gy + s.y, gz + s.cz, n + 1 end
	end
	if n == 0 then return end
	local t = built.target
	t[1], t[2], t[3] = gx / n, gy / n, gz / n
	local cam = built.cam_node
	local dist, pitch = built.cam_dist, built.cam_pitch
	cam.position = gs.Vector3(t[1], t[2] + math.sin(pitch) * dist, t[3] + math.cos(pitch) * dist)
	cam.look_at(gs.Vector3(t[1], t[2], t[3]), gs.Vector3(0, 1, 0))
end

-- 方向键 / WASD 平移注视点（demo 用：飞起来能看见 chunk 流式加载）
local function pan_camera(dt)
	local inp = gs.singleton("Input")
	if not inp then return end
	local sp = 420.0 * dt
	local dx, dz = 0, 0
	if inp.is_action_pressed("ui_right") then dx = dx + sp end
	if inp.is_key_pressed and inp.is_key_pressed(68) then dx = dx + sp end   -- D
	if inp.is_action_pressed("ui_left") then dx = dx - sp end
	if inp.is_key_pressed and inp.is_key_pressed(65) then dx = dx - sp end    -- A
	if inp.is_action_pressed("ui_down") then dz = dz + sp end
	if inp.is_key_pressed and inp.is_key_pressed(83) then dz = dz + sp end    -- S
	if inp.is_action_pressed("ui_up") then dz = dz - sp end
	if inp.is_key_pressed and inp.is_key_pressed(87) then dz = dz - sp end    -- W
	if dx == 0 and dz == 0 then return end
	local t = built.target
	t[1] = t[1] + dx
	t[3] = t[3] + dz
	local cam = built.cam_node
	local dist, pitch = built.cam_dist, built.cam_pitch
	cam.position = gs.Vector3(t[1], t[2] + math.sin(pitch) * dist, t[3] + math.cos(pitch) * dist)
	cam.look_at(gs.Vector3(t[1], t[2], t[3]), gs.Vector3(0, 1, 0))
end

function _process(_delta)
	if quit_pending then
		quit_pending = false
		self.get_tree().quit(0)
		return
	end
	if not shot_path or shot_path == "" then pan_camera(_delta or 0.016) end
	frames_drawn = frames_drawn + 1
	apply_sprite_tick(frames_drawn)
	follow_camera()
	if chunk.root then
		-- 相机/注视点不变时 chunk_update 早退（dirty 判断）
		chunk_update()
	end
	if shot_path ~= "" and not shot_done and not shot_pending and frames_drawn >= capture_after then
		shot_pending = true
	end
end

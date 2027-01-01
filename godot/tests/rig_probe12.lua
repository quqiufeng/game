--@base SceneTree
-- 骨骼 cutout rig v2 —— 12 块拆件（按 Gemini 的标准做法：上臂/前臂分开、肘球、肩甲片、完整胸甲）
-- 见 design.md §12.15.4
-- 运行：RIG_PARTS=<12 块 parts 目录> RIG_OUT=<输出目录> godot --path godot --script res://tests/rig_probe12.lua
local PARTS = os.getenv("RIG_PARTS") or "/home/quqiufeng/Desktop/game/out/rig_probe/v2/parts"
local OUT = os.getenv("RIG_OUT") or "/home/quqiufeng/Desktop/game/out/rig_probe/v2/swing16"
local W, H = 640, 360
local N = 16

local root2d, bones = nil, {}
local frames, tick = 0, 0

-- 每块：{ 骨名, 部件文件名, 枢轴分数 {fx,fy}, 控制维度 "h"|"w", 目标尺寸（单位 = 躯干高 T）, 相对骨的位置 }
--   枢轴 = 关节几何中心（不是部件边缘）；重叠由 12.15.4 的 15–25% 出血靠图本身带
local RIG = {
  -- 每块：{ 骨名, 部件名, 枢轴分数, 高度 h（单位 = 躯干高 T）, [rot 静止朝向] }
  -- **宽一律按部件原图宽高比自动算**（不拉伸）：参考单腿 aspect 0.54 = 素材 0.52；头盔 1.24 ≈ 参考 1.43
  -- 参考精灵 godot/assets/knight_walk16/knight_0.png（body 142px，躯干带 48px = T）：
  --   头(含羽饰) 1.17T / 躯干 1.00T / 腿 0.77T(大腿 0.34 + 小腿 0.43)
  -- 远侧（先画）
  { bone = "t_far",   part = "thigh_b",      piv = { 0.50, 0.10 }, h = 0.34, w = 0.56 },
  { bone = "s_far",   part = "shin_b",       piv = { 0.50, 0.06 }, h = 0.43, w = 0.62 },
  { bone = "u_far",   part = "upper_b",      piv = { 0.50, 0.30 }, h = 0.30 },
  { bone = "f_far",   part = "forearm_b",    piv = { 0.16, 0.50 }, h = 0.26, rot = 1.5708 },
  -- 躯干 / 头
  { bone = "torso",   part = "torso",        piv = { 0.50, 1.00 }, h = 1.00 },
  { bone = "head",    part = "helmet",       piv = { 0.72, 0.96 }, h = 1.17 },
  -- 近侧（后画，z_index 大）
  { bone = "t_near",  part = "thigh_a",      piv = { 0.50, 0.10 }, h = 0.34, w = 0.56 },
  { bone = "s_near",  part = "shin_a",       piv = { 0.50, 0.06 }, h = 0.43, w = 0.62 },
  { bone = "hip",     part = "belt_skirt",   piv = { 0.50, 0.06 }, h = 0.38 },
  { bone = "cap",     part = "shoulder_cap", piv = { 0.50, 0.50 }, h = 0.32 },
  { bone = "u_near",  part = "upper_a",      piv = { 0.50, 0.30 }, h = 0.30 },
  { bone = "f_near",  part = "forearm_a",    piv = { 0.16, 0.50 }, h = 0.26, rot = 1.5708 },
}

local T = 100          -- 躯干高的屏幕像素（在 _initialize 里按 H 反算）
local poly, part_wh = {}, {}
local seq = 0          -- RIG 表下标 → polygon 的 z_index（显式叠放顺序，别指望树顺序）

local function load_tex(name)
  local img = gs.new("Image")
  if img.load(PARTS .. "/" .. name .. ".png") ~= 0 then
    print("RIG_ERR load " .. name)
    return nil
  end
  local t = gs.new("ImageTexture")
  t.set_image(img)
  return t, img.get_width(), img.get_height()
end

local function add_part(bone, spec)
  local tex, tw, th = load_tex(spec.part)
  if not tex then return end
  local h = spec.h * T
  local w = spec.w and (spec.w * T) or (h * tw / th)   -- 不给 w 就按部件原图宽高比算（不拉伸）
  -- spec.rot：部件源图的静止朝向修正（前臂是横着画的，静止要转 90° 朝下）
  local kx, ky = w / tw, h / th
  local ox, oy = w * spec.piv[1], h * spec.piv[2]
  seq = seq + 1
  local pg = gs.new("Polygon2D")
  pg.name = spec.part
  pg.texture = tex
  pg.texture_filter = 1
  pg.z_index = seq          -- 后画的在上面（躯干盖不住肩甲片/近臂）
  pg.rotation = spec.rot or 0
  pg.polygon = gs.packed("vector2", {
    gs.Vector2(-ox, -oy), gs.Vector2(-ox + w, -oy),
    gs.Vector2(-ox + w, -oy + h), gs.Vector2(-ox, -oy + h),
  })
  pg.uv = gs.packed("vector2", {      -- 坑：uv 是**纹理像素坐标**
    gs.Vector2(0, 0), gs.Vector2(tw, 0), gs.Vector2(tw, th), gs.Vector2(0, th),
  })
  bone.add_child(pg)
  poly[spec.part] = pg
  part_wh[spec.part] = { w = w, h = h }
end

function _initialize()
  local bg = gs.new("ColorRect")
  bg.color = gs.Color(0.12, 0.13, 0.16)
  bg.size = gs.Vector2(W, H)
  self.root.add_child(bg)

  -- 整身 ≈ torso(1.0) + helmet(0.76) + thigh(0.52) + shin(0.62) = 2.90 T  → 占画面 84%
  T = (H * 0.84) / 2.94
  local leg_h = (0.34 + 0.43) * T

  root2d = gs.new("Node2D")
  root2d.position = gs.Vector2(W * 0.5, H * 0.96 - leg_h)
  self.root.add_child(root2d)

  -- 骨：先把所有骨建到它父骨的坐标下（root 原点 = 髋）
  local function mkbone(name, parent, x, y)
    local b = gs.new("Bone2D")
    b.name = name
    b.position = gs.Vector2(x, y)
    parent.add_child(b)
    b.rest = b.transform
    bones[name] = b
    return b
  end
  local hipbone = mkbone("hip", root2d, 0, 0)
  local torso = mkbone("torso", hipbone, 0, 0)
  mkbone("head", torso, 0.06 * T, -0.94 * T)
  mkbone("cap", torso, -0.22 * T, -0.66 * T)
  mkbone("u_near", torso, 0.22 * T, -0.80 * T)
  mkbone("f_near", bones.u_near, 0.0, 0.26 * T)
  mkbone("u_far", torso, -0.22 * T, -0.80 * T)
  mkbone("f_far", bones.u_far, 0.0, 0.26 * T)
  mkbone("t_near", hipbone, 0.18 * T, 0)
  mkbone("s_near", bones.t_near, 0, 0.30 * T)
  mkbone("t_far", hipbone, -0.18 * T, 0)
  mkbone("s_far", bones.t_far, 0, 0.30 * T)

  -- 按 RIG 表的顺序挂部件（表顺序 = 叠放顺序）
  for _, spec in ipairs(RIG) do add_part(bones[spec.bone], spec) end

  os.execute(string.format("mkdir -p %q", OUT))
  print(string.format("RIG v2 T=%.0fpx body=%.0fpx (head1.17 torso1.0 legs0.77) parts=%d out=%s", T, 2.94 * T, #RIG, OUT))
end

-- 动作 = 纯数据：12 tick 起手抬臂 + 弯肘 + 劈下
local function pose_at(t)
  local p = t / (N - 1)
  local s = math.sin(p * math.pi)
  local e = 0.5 - 0.5 * math.cos(p * 2 * math.pi)   -- 0→1→0
  return {
    u_near = -1.45 * s,                 -- 抬上臂
    f_near = -1.25 * e,                 -- 弯肘（现在能弯了）
    u_far = 0.35 * s,
    f_far = 0.45 * e,
    torso = -0.12 * s,
    head = 0.08 * s,
    cap = -0.55 * s,                    -- 肩甲片跟着抬
    t_near = 0.16 * s,
    t_far = -0.16 * s,
    s_near = -0.30 * e,
    s_far = 0.30 * e,
  }
end

function _process()
  frames = frames + 1
  if frames < 3 then return end
  frames = 0
  if tick >= N then return end
  local p = pose_at(tick)
  for name, b in pairs(bones) do b.rotation = p[name] or 0 end
  local img = self.root.get_viewport().get_texture().get_image()
  img.save_png(string.format("%s/t%02d.png", OUT, tick))
  tick = tick + 1
  if tick >= N then
    print("RIG saved " .. N .. " frames to " .. OUT)
    self.quit(0)
  end
end

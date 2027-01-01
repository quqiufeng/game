--@base SceneTree
-- 骨骼 cutout rig 探针（design.md §12.15.1）
-- 运行：RIG_PARTS=<parts 目录> RIG_OUT=<输出目录> godot --path godot --script res://tests/rig_probe.lua
--
-- 六块部件（Nano 出的拆件图，out/rig_probe/parts/）按几何关系拼成 rig：
--   hip ─ torso ─ head
--        │       ├ arm_far / arm_near
--        ├ leg_far / leg_near
-- **不用 Skeleton2D + 权重**：Bone2D 当普通 Node2D 套娃、每个部件是该骨的一个子 Polygon2D（硬绑定）。
-- 关节位置**从部件尺寸算**（不手填比例）：腿顶接髋、躯干底=髋、头盔底=颈、肩在躯干上部。
-- 姿势 = 纯数据（每根骨一个 rotation），按 tick 直接设 → 确定性（不 play()、不读 delta）。
local PARTS = os.getenv("RIG_PARTS") or "/home/quqiufeng/Desktop/game/out/rig_probe/parts"
local OUT = os.getenv("RIG_OUT") or "/home/quqiufeng/Desktop/game/out/rig_probe/swing16"
local W, H = 640, 360
-- S 不再写死：按「整身占画面高度 84%」反算（整身在原图像素里 = 躯干 + 头 + 腿）
local S = 0.156
local FIT = true            -- true=按画面自适应（演示用）；false=用上面的固定 S
local N = 16                -- 一个动作 16 tick（与帧动画同节拍）

local root2d, bones, mode = nil, {}, "swing"
local frames, tick = 0, 0

-- 每块部件：哪根骨、关节点在自身图的相对位置、绘制顺序（靠后的画在上面）
local ORDER = {
  { "leg_far",   "leg_a" },
  { "leg_near",  "leg_b" },
  { "arm_far",   "arm_b" },   -- 远臂在躯干后面
  { "torso",     "torso" },
  { "head",      "helmet" },
  { "arm_near",  "arm_a" },   -- 近臂最后画 → 肩球盖住躯干的**肩洞**
}
-- 关节点（相对该部件图的分数）：接头的那一点对齐到骨的 origin
local PIVOT_FRAC = {
  helmet = { 0.50, 1.00 },   -- 底边中点 = 颈
  torso  = { 0.50, 1.00 },   -- 底边中点 = 腰/髋
  arm_a  = { 0.50, 0.15 },   -- 肩球圆心（垂臂，球在上）
  arm_b  = { 0.15, 0.44 },   -- 肩球圆心（横臂，球在左）
  leg_a  = { 0.45, 0.02 },   -- 上端 = 髋
  leg_b  = { 0.50, 0.02 },   -- 上端 = 髋
}

local dims = {}

local function load_part(name)
  local img = gs.new("Image")
  if img.load(PARTS .. "/" .. name .. ".png") ~= 0 then
    print("RIG_ERR load " .. name)
    return nil
  end
  local t = gs.new("ImageTexture")
  t.set_image(img)
  return t, img.get_width(), img.get_height()
end

local function add_poly(bone, part, tw, th)
  local fr = PIVOT_FRAC[part] or { 0.5, 0.5 }
  local ox, oy = tw * fr[1] * S, th * fr[2] * S
  local w, h = tw * S, th * S
  local pg = gs.new("Polygon2D")
  pg.name = part
  pg.texture = load_part(part)
  pg.texture_filter = 1
  pg.polygon = gs.packed("vector2", {
    gs.Vector2(-ox, -oy), gs.Vector2(-ox + w, -oy),
    gs.Vector2(-ox + w, -oy + h), gs.Vector2(-ox, -oy + h),
  })
  -- 坑：Polygon2D.uv 是**纹理像素坐标**，不是 0..1（写 0..1 只采到 1 个像素）
  pg.uv = gs.packed("vector2", {
    gs.Vector2(0, 0), gs.Vector2(tw, 0), gs.Vector2(tw, th), gs.Vector2(0, th),
  })
  bone.add_child(pg)
  return pg
end

local function mkbone(name, parent, x, y)
  local b = gs.new("Bone2D")
  b.name = name
  b.position = gs.Vector2(x, y)
  parent.add_child(b)
  b.rest = b.transform
  bones[name] = b
  return b
end

function _initialize()
  local bg = gs.new("ColorRect")
  bg.color = gs.Color(0.12, 0.13, 0.16)
  bg.size = gs.Vector2(W, H)
  self.root.add_child(bg)

  for _, e in ipairs(ORDER) do
    local _, tw, th = load_part(e[2])
    dims[e[1]] = { tw = tw or 1, th = th or 1 }
  end
  if FIT then
    local full_px = dims.torso.th + dims.head.th + dims.leg_near.th
    S = (H * 0.84) / full_px
  end
  local torso_w, torso_h = dims.torso.tw * S, dims.torso.th * S
  local leg_h = dims.leg_near.th * S * 0.98

  root2d = gs.new("Node2D")
  -- root = 髋：**脚踩地面**（腿从髋往下长 ~leg_h，所以髋要从地面往上抬 leg_h）
  root2d.position = gs.Vector2(W * 0.5, H * 0.96 - leg_h)
  self.root.add_child(root2d)

  -- 肩洞位置：从 torso.png 里量出来的（左下角那块近黑圆孔：x 0.050..0.291 / y 0.126..0.358）
  local SOCKET_X, SOCKET_Y = 0.167, 0.243
  local sock_x = (SOCKET_X - 0.5) * torso_w
  local sock_y = (SOCKET_Y - 1.0) * torso_h

  -- 髋 = root 原点（腿顶在此）；躯干从这里往上长；肩在躯干上部、颈在躯干顶
  local hip = mkbone("hip", root2d, 0, 0)
  local leg_far = mkbone("leg_far", hip, -torso_w * 0.22, 0)
  local leg_near = mkbone("leg_near", hip, torso_w * 0.20, 0)
  local torso = mkbone("torso", hip, 0, 0)
  local arm_far = mkbone("arm_far", torso, sock_x + 4, sock_y + 3)
  local head = mkbone("head", torso, 0, -torso_h)
  local arm_near = mkbone("arm_near", torso, sock_x, sock_y)

  -- 挂部件（顺序决定叠放：靠后画的在上面）
  add_poly(leg_far, "leg_a", dims.leg_far.tw, dims.leg_far.th)
  add_poly(leg_near, "leg_b", dims.leg_near.tw, dims.leg_near.th)
  add_poly(torso, "torso", dims.torso.tw, dims.torso.th)
  add_poly(arm_far, "arm_b", dims.arm_far.tw, dims.arm_far.th)
  add_poly(head, "helmet", dims.head.tw, dims.head.th)
  add_poly(arm_near, "arm_a", dims.arm_near.tw, dims.arm_near.th)

  os.execute(string.format("mkdir -p %q", OUT))
  print(string.format("RIG rig S=%.4f h=%.0fpx torso=%.0fx%.0f out=%s", S, (torso_h + dims.head.th * S + dims.leg_near.th * S), torso_w, torso_h, OUT))
end

-- 一个动作 = 每根骨在 tick 的 rotation（纯数据；将来就是 rig/actions/*.json）
local function pose_at(t)
  local p = t / (N - 1)               -- 0..1
  local s = math.sin(p * math.pi)     -- 0→1→0
  local swing = 1.0 - math.cos(p * 2 * math.pi) -- 0→1→0 但更快
  if mode == "swing" then
    return {
      -- 抬臂 → 劈下：臂从垂下转 -2.1rad（举到右上方），再回到 0.3
      arm_near = -2.15 * s + 0.25 * swing,
      arm_far = 0.35 * s,
      torso = -0.14 * s,
      head = 0.10 * s,
      leg_far = 0.16 * s,
      leg_near = -0.16 * s,
    }
  end
  return {}                           -- idle
end

local function apply(p)
  for name, b in pairs(bones) do
    b.rotation = p[name] or 0
  end
end

function _process()
  frames = frames + 1
  if frames < 3 then return end
  frames = 0
  if tick >= N then
    self.quit(0)
    return
  end
  apply(pose_at(tick))
  local img = self.root.get_viewport().get_texture().get_image()
  img.save_png(string.format("%s/t%02d.png", OUT, tick))
  tick = tick + 1
  if tick >= N then
    print("RIG saved " .. N .. " frames to " .. OUT)
    self.quit(0)
  end
end

--@base SceneTree
-- 路线① 2.5D 视差探针：一张精灵 + 一张深度图 → canvas_item shader 按深度位移 UV → 多角度渲染
-- 见 design.md §12.15.11
--
-- 运行：
--   PARALLAX_IMG=godot/assets/knight_walk16/knight_0.png \
--   PARALLAX_DEPTH=out/depth_probe/knight0_depth.png \
--   PARALLAX_OUT=out/parallax_probe \
--   godot --path godot --script res://tests/parallax_probe.lua
--
-- 输出：<OUT>/y<i>.png（默认 5 帧线性 yaw -1..1）+ 一行 `PARALLAX {…}`
--   PARALLAX_N=16       帧数
--   PARALLAX_WAVE=1     来回摆动 yaw=sin(2πi/N)（做 demo/gif 用；不设 = -1→1 线性）
--   PARALLAX_STRENGTH   位移量，实测 0.10~0.12 合适
-- 注意：画布固定 640x360 = project.godot 的 viewport（写小了 get_image() 边上会有灰块）
-- 判据：极角帧与 0 帧**必须有像素差**（不然就是 shader 没生效/深度图全平）。

local SHADER = [[
shader_type canvas_item;
// 深度图：白=近，黑=远（Depth Anything 的输出，已归一）
uniform sampler2D depth_tex : filter_linear, repeat_disable;
uniform float yaw = 0.0;          // -1..1（转头的幅度）
uniform float strength = 0.06;    // 位移量（UV 单位）
uniform float depth_bias = 0.5;   // 0.5 = 深度归一化的中线当轴

void fragment() {
	// 反查：目标 UV 处的深度决定这个像素"应该"来自原图的哪里
	vec2 uv = UV;
	float d = texture(depth_tex, uv).r - depth_bias;
	vec2 src = vec2(uv.x - d * yaw * strength, uv.y);
	// 越界就淡掉（不做补边，先看效果）
	float fade = smoothstep(0.0, 0.02, src.x) * smoothstep(0.0, 0.02, 1.0 - src.x);
	vec4 c = texture(TEXTURE, clamp(src, vec2(0.0), vec2(1.0)));
	// 顺带用深度做一点假明暗（近亮远暗），转头时才看得出体积
	c.rgb *= mix(0.82, 1.12, texture(depth_tex, uv).r);
	COLOR = vec4(c.rgb, c.a * fade) * COLOR;
}
]]

local W, H = 640, 360   -- 和 project.godot 的 viewport 一致（不一致会留一块灰边）
local OUT = os.getenv("PARALLAX_OUT") or "/home/quqiufeng/Desktop/game/out/parallax_probe"
local IMG = os.getenv("PARALLAX_IMG") or "/home/quqiufeng/Desktop/game/godot/assets/knight_walk16/knight_0.png"
local DEPTH = os.getenv("PARALLAX_DEPTH") or ""
local N = tonumber(os.getenv("PARALLAX_N") or "5")     -- yaw 帧数（-1..1 等距）
local WAVE = os.getenv("PARALLAX_WAVE") == "1"         -- 1 = 来回摆动（做动画用）：yaw = sin(2πi/N)
local SETTLE = 3

local mat, frames, tick = nil, 0, 0

local function load_tex(path)
  local img = gs.new("Image")
  if img.load(path) ~= 0 then return nil end
  local t = gs.new("ImageTexture")
  t.set_image(img)
  return t, img.get_width(), img.get_height()
end

function _initialize()
  if DEPTH == "" then
    print("PARALLAX_ERR 没给 PARALLAX_DEPTH")
    self.quit(2)
    return
  end
  local spr_tex, sw, sh = load_tex(IMG)
  local d_tex = load_tex(DEPTH)
  if not spr_tex or not d_tex then
    print("PARALLAX_ERR 读不了图: img=" .. IMG .. " depth=" .. DEPTH)
    self.quit(2)
    return
  end

  local bg = gs.new("ColorRect")
  bg.color = gs.Color(0.12, 0.13, 0.16)
  bg.size = gs.Vector2(W, H)
  self.root.add_child(bg)

  local shd = gs.new("Shader")
  shd.code = SHADER
  mat = gs.new("ShaderMaterial")
  mat.shader = shd
  mat.set_shader_parameter("depth_tex", d_tex)
  mat.set_shader_parameter("yaw", 0.0)
  mat.set_shader_parameter("strength", tonumber(os.getenv("PARALLAX_STRENGTH") or "0.10"))
  mat.set_shader_parameter("depth_bias", 0.5)

  local spr = gs.new("Sprite2D")
  spr.texture = spr_tex
  spr.texture_filter = 1     -- NEAREST
  -- 放大到占画面 80%
  local k = (H * 0.8) / sh
  spr.scale = gs.Vector2(k, k)
  spr.position = gs.Vector2(W * 0.5, H * 0.5)
  spr.material = mat
  self.root.add_child(spr)

  os.execute(string.format("mkdir -p %q", OUT))
  print(string.format("PARALLAX init img=%s depth=%s size=%dx%d canvas=%dx%d frames=%d",
    IMG, DEPTH, sw, sh, W, H, N))
end

function _process()
  frames = frames + 1
  if frames < SETTLE then return end
  frames = 0
  if tick >= N then return end
  local yaw
  if WAVE then
    yaw = math.sin(2.0 * math.pi * tick / N)
  else
    yaw = -1.0 + 2.0 * tick / (N - 1)
  end
  mat.set_shader_parameter("yaw", yaw)
  -- 等一帧让 shader 生效再截
  frames = SETTLE - 1
  local img = self.root.get_viewport().get_texture().get_image()
  img.save_png(string.format("%s/y%d.png", OUT, tick))
  print(string.format("PARALLAX frame tick=%d yaw=%.2f", tick, yaw))
  tick = tick + 1
  if tick >= N then
    print(string.format('PARALLAX {"ok":true,"out":"%s","frames":%d,"img":"%s","depth":"%s"}',
      OUT, N, IMG, DEPTH))
    self.quit(0)
  end
end

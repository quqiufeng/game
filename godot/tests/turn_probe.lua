--@base SceneTree
-- 路线② 多视角关键帧「假转身」探针（design.md §12.15.16）
--
-- 为什么：单图深度 + shader 横移 UV（路线①）信息论上不可能长出侧脸/背面 → 效果差。
-- 这条改成「多视角素材 + 关键帧切视角 + 2 帧挤压过渡」：
--   同一角色出 3 个视角的 16 帧行走表（侧面 / 3/4 正面 / 正面），按 yaw 切视角组，
--   切换瞬间 2 帧 scale.x 挤压（1.0 → 0.62 → 1.0）当「转身过渡」。
--
-- 运行：
--   TURN_OUT=out/turn_probe godot --path godot --script res://tests/turn_probe.lua
-- 环境变量：
--   TURN_SIDE / TURN_34 / TURN_FRONT   三个视角的帧目录（默认 godot/assets/knight_walk*
--                                      下 knight_%d.png / knt34_%d.png / kntfr_%d.png）
--   TURN_N=16      帧数（16 tick 一轮：侧面走 5 → 转 3/4 → 走 4 → 转正面 → 走 4）
--   TURN_OUT       输出目录（t_<i>.png）
-- 输出：<OUT>/t<i>.png + 一行 `TURN {"ok":true,"out":…,"frames":N,"views":3}`
-- 判据：三个视角的帧**必须有像素差**（同图就是没切过去）。

local W, H = 640, 360        -- 与 project.godot 的 viewport 一致（不然边上留灰块）
local OUT = os.getenv("TURN_OUT") or "/home/quqiufeng/Desktop/game/out/turn_probe"
local N = tonumber(os.getenv("TURN_N") or "16")
local SETTLE = 2
local ZOOM = 1.9             -- 96x160 cell → 画面里约 182x304（占高 84%）

local VIEWS = {
  { dir = os.getenv("TURN_SIDE")  or "/home/quqiufeng/Desktop/game/godot/assets/knight_walk16",        pre = "knight" },
  { dir = os.getenv("TURN_34")    or "/home/quqiufeng/Desktop/game/godot/assets/knight_walk16_34",     pre = "knt34"  },
  { dir = os.getenv("TURN_FRONT") or "/home/quqiufeng/Desktop/game/godot/assets/knight_walk16_front",  pre = "kntfr"  },
}

-- 逐帧脚本：view=1..3；sx=水平挤压（转身过渡）；frame=该视角第几帧行走
local PLAN = {
  { view = 1, sx = 1.00 }, { view = 1, sx = 1.00 }, { view = 1, sx = 1.00 },
  { view = 1, sx = 0.80 }, { view = 2, sx = 0.66 },
  { view = 2, sx = 0.82 }, { view = 2, sx = 1.00 }, { view = 2, sx = 1.00 },
  { view = 2, sx = 1.00 }, { view = 2, sx = 1.00 },
  { view = 2, sx = 0.82 }, { view = 3, sx = 0.66 },
  { view = 3, sx = 0.80 }, { view = 3, sx = 1.00 }, { view = 3, sx = 1.00 },
  { view = 3, sx = 1.00 },
}

local tex = {}            -- tex[view][frame 0..15]
local spr, frames, tick = nil, 0, 0

local function load_view(v)
  local t = {}
  for i = 0, 15 do
    local path = string.format("%s/%s_%d.png", v.dir, v.pre, i)
    local img = gs.new("Image")
    if img.load(path) ~= 0 then
      print("TURN_ERR 读不了 " .. path)
      return nil
    end
    local it = gs.new("ImageTexture")
    it.set_image(img)
    t[i] = it
  end
  return t
end

function _initialize()
  for i, v in ipairs(VIEWS) do
    tex[i] = load_view(v)
    if not tex[i] then self.quit(2); return end
  end

  local bg = gs.new("ColorRect")
  bg.color = gs.Color(0.12, 0.13, 0.16)
  bg.size = gs.Vector2(W, H)
  self.root.add_child(bg)

  spr = gs.new("Sprite2D")
  spr.texture = tex[1][0]
  spr.texture_filter = 1        -- NEAREST（像素风）
  spr.position = gs.Vector2(W * 0.5, H * 0.5)
  self.root.add_child(spr)

  os.execute(string.format("mkdir -p %q", OUT))
  print(string.format("TURN init views=3 canvas=%dx%d frames=%d out=%s", W, H, N, OUT))
end

-- 贴图/scale 设完要等一帧才真的画上（否则截到的是上一帧 = 首帧精灵还在默认 scale 1 上）
local pending = nil
function _process()
  frames = frames + 1
  if frames < SETTLE then return end
  frames = 0
  if tick >= N then return end
  if pending ~= nil then
    pending = nil
  else
    local p = PLAN[(tick % #PLAN) + 1]
    spr.texture = tex[p.view][tick % 16]
    spr.scale = gs.Vector2(ZOOM * p.sx, ZOOM)
    pending = tick
    return
  end

  local img = self.root.get_viewport().get_texture().get_image()
  img.save_png(string.format("%s/t%d.png", OUT, tick))
  tick = tick + 1
  if tick >= N then
    print(string.format('TURN {"ok":true,"out":"%s","frames":%d,"views":3}', OUT, N))
    self.quit(0)
  end
end

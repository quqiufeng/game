--@base SceneTree
-- 路线② 多视角关键帧「假转身」探针（design.md §12.15.16）
--
-- 为什么：单图深度 + shader 横移 UV（路线①）信息论上不可能长出侧脸/背面 → 效果差。
-- 这条改成「多视角素材（0°/22°/45°/67°/90° 五档）+ 切视角」。
--
-- **不要用 scale.x 挤压当过渡**（实测很假：角色被压扁变形，腿和头都糊）。
-- 过渡 = 视角档位多（22/67 两档）→ 换视角时腿的相位由全局 tick 决定，切割瞬间不跳拍。
--
-- 运行：
--   TURN_OUT=out/turn_probe godot --path godot --script res://tests/turn_probe.lua
-- 环境变量：
--   TURN_DIRS  逗号分隔的 view 目录列表（每个目录下 <pre>_<0..15>.png）
--   TURN_PRES  逗号分隔的帧名前缀（与 TURN_DIRS 一一对应）
--   TURN_N=40  总帧数（每档视角停 TURN_HOLD=8 tick）
-- 输出：<OUT>/t<i>.png + 一行 `TURN {"ok":true,"out":…,"frames":N,"views":V}`

local W, H = 640, 360        -- 与 project.godot 的 viewport 一致（不然边上留灰块）
local OUT = os.getenv("TURN_OUT") or "/home/quqiufeng/Desktop/game/out/turn_probe"
local N = tonumber(os.getenv("TURN_N") or "40")
local HOLD = tonumber(os.getenv("TURN_HOLD") or "8")   -- 每档停多少 tick（8 = 半圈走路）
local SETTLE = 2
local ZOOM = 1.9             -- 96x160 cell → 画面里约 182x304（占高 84%）

local ASSETS = "/home/quqiufeng/Desktop/game/godot/assets"
local DIRS = os.getenv("TURN_DIRS")
local PRES = os.getenv("TURN_PRES")

local function split(s)
  local t = {}
  for w in s:gmatch("[^,]+") do t[#t + 1] = w end
  return t
end

local VIEWS = {}
if DIRS and PRES then
  local d, p = split(DIRS), split(PRES)
  for i = 1, #d do VIEWS[i] = { dir = d[i], pre = p[i] } end
else
  -- 默认五档视角（0°/22°/34°/67°/90°）——档位越多转身越连续，**不要用 scale.x 挤压**
  VIEWS = {
    { dir = ASSETS .. "/knight_walk16",       pre = "knight" },
    { dir = ASSETS .. "/knight_walk16_22",    pre = "knt22"  },
    { dir = ASSETS .. "/knight_walk16_34",    pre = "knt34"  },
    { dir = ASSETS .. "/knight_walk16_67",    pre = "knt67"  },
    { dir = ASSETS .. "/knight_walk16_front", pre = "kntfr"  },
  }
end

local tex = {}
local spr, frames, tick = nil, 0, 0
local pending = nil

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
  spr.scale = gs.Vector2(ZOOM, ZOOM)
  self.root.add_child(spr)

  os.execute(string.format("mkdir -p %q", OUT))
  print(string.format("TURN init views=%d canvas=%dx%d frames=%d hold=%d out=%s",
    #VIEWS, W, H, N, HOLD, OUT))
end

-- 贴图设完要等一帧才真的画上（否则截到的是上一帧）
function _process()
  frames = frames + 1
  if frames < SETTLE then return end
  frames = 0
  if tick >= N then return end
  if pending ~= nil then
    pending = nil
  else
    -- 视角档位：每 HOLD tick 换一档（来回走：0..V-1 再 V-2..1），腿的相位 = 全局 tick
    local vc = #VIEWS
    local seg = math.floor(tick / HOLD)
    local period = (vc - 1) * 2
    local k = seg % period
    local v = k < vc and (k + 1) or (vc - (k - vc + 1))
    if v < 1 then v = 1 end
    spr.texture = tex[v][tick % 16]
    pending = tick
    return
  end

  local img = self.root.get_viewport().get_texture().get_image()
  img.save_png(string.format("%s/t%d.png", OUT, tick))
  tick = tick + 1
  if tick >= N then
    print(string.format('TURN {"ok":true,"out":"%s","frames":%d,"views":%d}', OUT, N, #VIEWS))
    self.quit(0)
  end
end

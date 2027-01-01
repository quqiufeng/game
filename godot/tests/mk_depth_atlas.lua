--@base SceneTree
-- 深度图 atlas 构建（一次性素材步骤）：knight_walk16/depth/knight_{0..15}.png → depth_atlas.png
-- 4x4 网格（每格 96x160 → 384x640），shader 里按 dframe 选格。
-- 运行：godot --headless --path godot --script res://tests/mk_depth_atlas.lua
-- 坑：Image 是 refcounted，**不能**用 gs.new("Image") + atlas.create(...)（create 是静态工厂，
--      实例上调用不生效 → 尺寸 0 → blit_rect "dsize == 0"）；必须 gs.static("Image","create",…)。
local DIR = "res://assets/knight_walk16/depth"
local OUT = "res://assets/knight_walk16/depth_atlas.png"
local COLS, ROWS = 4, 4

function _initialize()
  local PS = gs.singleton("ProjectSettings")
  local first = gs.new("Image")
  if first.load(PS.globalize_path(DIR .. "/knight_0.png")) ~= 0 then
    print("ATLAS_ERR 读不了 knight_0.png"); self.quit(2); return
  end
  local cw, ch, fmt = first.get_width(), first.get_height(), first.get_format()
  local atlas = gs.static("Image", "create", cw * COLS, ch * ROWS, false, fmt)
  local n = 0
  for i = 0, COLS * ROWS - 1 do
    local img = gs.new("Image")
    if img.load(PS.globalize_path(string.format("%s/knight_%d.png", DIR, i))) == 0
        and img.get_width() == cw and img.get_height() == ch then
      atlas.blit_rect(img, gs.Rect2i(0, 0, cw, ch),
        gs.Vector2i((i % COLS) * cw, math.floor(i / COLS) * ch))
      n = n + 1
    end
  end
  local err = atlas.save_png(PS.globalize_path(OUT))
  print(string.format('ATLAS {"ok":%s,"n":%d,"cell":[%d,%d],"grid":[%d,%d],"size":[%d,%d],"out":"%s"}',
    err == 0 and "true" or "false", n, cw, ch, COLS, ROWS,
    atlas.get_width(), atlas.get_height(), OUT))
  self.quit(err == 0 and n == COLS * ROWS and 0 or 3)
end

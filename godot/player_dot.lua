-- 玩家圆点 + 选中环（LuaJIT 脚本，挂在 Node2D 上）
-- 位置/选中都由 main.lua 从 trace 的 sim_state 投影进来，不在这里算逻辑。
local TAU = math.pi * 2

has_sel = false
sel_pos = gs.Vector2(0, 0)

function _draw()
	self.draw_circle(gs.Vector2(0, 0), 13.0, gs.Color(0.28, 0.55, 0.95))
	self.draw_arc(gs.Vector2(0, 0), 13.0, 0.0, TAU, 20, gs.Color(0.85, 0.92, 1.0), 2.0)
	if has_sel then
		local p = self.position
		self.draw_arc(gs.Vector2(sel_pos.x - p.x, sel_pos.y - p.y), 20.0, 0.0, TAU, 24, gs.Color(1.0, 0.85, 0.3), 2.0)
	end
end

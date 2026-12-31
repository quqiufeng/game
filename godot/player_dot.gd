extends Node2D
# 玩家圆点 + 选中环（一个独立子节点：父节点的 _draw 会被 TileMapLayer 盖住，所以放成子节点）
# 位置/选中都由 main.gd 从 trace 的 sim_state 投影进来，不在这里算逻辑。
var has_sel := false
var sel_pos := Vector2.ZERO

func _draw() -> void:
	draw_circle(Vector2.ZERO, 13.0, Color(0.28, 0.55, 0.95))
	draw_arc(Vector2.ZERO, 13.0, 0.0, TAU, 20, Color(0.85, 0.92, 1.0), 2.0)
	if has_sel:
		draw_arc(sel_pos - position, 20.0, 0.0, TAU, 24, Color(1.0, 0.85, 0.3), 2.0)

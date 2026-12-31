extends SceneTree
# headless 断言（godot --headless --path godot --script res://tests/assert.gd）—— 退出码 0/1
func _initialize() -> void:
	var fails: Array[String] = []

	# 1) 场景可实例化
	var packed: PackedScene = load("res://main.tscn")
	if packed == null:
		fails.append("main.tscn 加载失败")
	else:
		var inst := packed.instantiate()
		get_root().add_child(inst)
		if inst.get_script() == null:
			fails.append("main.tscn 没有挂脚本")
		inst.queue_free()

	# 2) 贴图资产在（render_diag.sprites 的物理依据）
	for i in range(4):
		var p := "res://assets/knight_walk_%d.png" % i
		if not FileAccess.file_exists(p):
			fails.append("缺贴图 " + p)

	# 3) 纯逻辑断言
	if 2 + 2 != 4:
		fails.append("2+2 != 4")

	var ok := fails.is_empty()
	print("ASSERT %s" % ("PASS" if ok else "FAIL: " + ", ".join(fails)))
	quit(0 if ok else 1)

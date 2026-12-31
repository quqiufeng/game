--@base SceneTree
-- headless 断言（godot --headless --path godot --script res://tests/assert.lua）—— 退出码 0/1
function _initialize()
	local fails = {}

	-- 1) 场景可实例化
	local packed = gs.load("res://main.tscn")
	if packed == nil then
		fails[#fails + 1] = "main.tscn 加载失败"
	else
		local inst = packed.instantiate()
		self.get_root().add_child(inst)
		if inst.get_script() == nil then
			fails[#fails + 1] = "main.tscn 没有挂脚本"
		end
		inst.queue_free()
	end

	-- 2) 贴图资产在（render_diag.sprites 的物理依据）
	for i = 0, 3 do
		local p = string.format("res://assets/knight_walk_%d.png", i)
		if gs.static("FileAccess", "file_exists", p) ~= true then
			fails[#fails + 1] = "缺贴图 " .. p
		end
	end

	-- 3) 纯逻辑断言
	if 2 + 2 ~= 4 then
		fails[#fails + 1] = "2+2 != 4"
	end

	local ok = #fails == 0
	if ok then
		print("ASSERT PASS")
	else
		print("ASSERT FAIL: " .. table.concat(fails, ", "))
	end
	self.quit(ok and 0 or 1)
end

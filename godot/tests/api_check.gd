extends SceneTree
# API 存在性静态检查：环境变量 TOKENS="Class.method,Class2.prop,..."
# 只在 ClassDB 认识的类上校验（引擎类）；方法/属性/整数常量任一存在即通过。
func _initialize() -> void:
	var toks := OS.get_environment("TOKENS")
	if toks == "":
		print("API PASS (no tokens)")
		quit(0)
		return
	var bad: Array[String] = []
	var checked := 0
	for t in toks.split(","):
		if t == "":
			continue
		var parts := t.split(".")
		if parts.size() != 2:
			continue
		var cls: String = parts[0]
		var name: String = parts[1]
		if name == "new":
			continue     # 构造器/对象内建方法不在 ClassDB 里
		if not ClassDB.class_exists(cls):
			continue      # 不是引擎类（局部变量/自定义类）→ 跳过
		checked += 1
		var found := ClassDB.class_has_method(cls, name)
		if not found:
			for p in ClassDB.class_get_property_list(cls, false):
				if String(p.get("name", "")) == name:
					found = true
					break
		if not found:
			for s in ClassDB.class_get_signal_list(cls, false):
				if String(s.get("name", "")) == name:
					found = true
					break
		if not found:
			for e in ClassDB.class_get_enum_list(cls, false):
				for c in ClassDB.class_get_enum_constants(cls, e, false):
					if String(c) == name:
						found = true
						break
				if found:
					break
		if not found:
			for c in ClassDB.class_get_integer_constant_list(cls, false):
				if String(c) == name:
					found = true
					break
		if not found:
			bad.append("%s.%s" % [cls, name])
	if bad.is_empty():
		print("API PASS checked=%d" % checked)
		quit(0)
	else:
		print("API FAIL " + ", ".join(bad))
		quit(1)

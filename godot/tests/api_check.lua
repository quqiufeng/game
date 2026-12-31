--@base SceneTree
-- API 存在性静态检查：环境变量 TOKENS="Class.method,Class2.prop,..."
-- 只在 ClassDB 认识的类上校验（引擎类）；方法/属性/信号/整数常量任一存在即通过。
local OS = gs.singleton("OS")

local function list_has_name(list, name, field)
	for _, e in ipairs(list) do
		local v = e[field or "name"]
		if v ~= nil and tostring(v) == name then
			return true
		end
	end
	return false
end

function _initialize()
	local toks = OS.get_environment("TOKENS")
	if toks == "" then
		print("API PASS (no tokens)")
		self.quit(0)
		return
	end
	local bad = {}
	local checked = 0
	for t in toks:gmatch("[^,]+") do
		local cls, name = t:match("^([^%.]+)%.(.+)$")
		if cls and name and name ~= "new" then
			if gs.static("ClassDB", "class_exists", cls) == true then
				checked = checked + 1
				local found = gs.static("ClassDB", "class_has_method", cls, name) == true
				if not found then
					found = list_has_name(gs.static("ClassDB", "class_get_property_list", cls, false) or {}, name)
				end
				if not found then
					found = list_has_name(gs.static("ClassDB", "class_get_signal_list", cls, false) or {}, name)
				end
				if not found then
					for _, e in ipairs(gs.static("ClassDB", "class_get_enum_list", cls, false) or {}) do
						local consts = gs.static("ClassDB", "class_get_enum_constants", cls, e, false) or {}
						for _, c in ipairs(consts) do
							if tostring(c) == name then found = true break end
						end
						if found then break end
					end
				end
				if not found then
					for _, c in ipairs(gs.static("ClassDB", "class_get_integer_constant_list", cls, false) or {}) do
						if tostring(c) == name then found = true break end
					end
				end
				if not found then
					bad[#bad + 1] = cls .. "." .. name
				end
			end
		end
	end
	if #bad == 0 then
		print(string.format("API PASS checked=%d", checked))
		self.quit(0)
	else
		print("API FAIL " .. table.concat(bad, ", "))
		self.quit(1)
	end
end

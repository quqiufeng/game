--@tool
--@base SceneTree
-- 编辑器 agent：在 Godot 编辑器进程里用 LuaJIT 模拟人去操作编辑器。
-- 用法（headless 编辑器 + 本脚本当主循环）：
--   ED_OPS="open:main.tscn;tree;get:Root:position" ED_OUT=out/ed/r.json \
--     godot --headless --path godot --editor --script res://tests/editor_agent.lua
-- 输出：一行 `ED {json}`（{ok, ops, results:[{op, ok, ...}]}），并写进 ED_OUT（给了的话）。
--
-- 词表（分号分隔，`:` 分字段）：
--   open:<res path>                 编辑器打开场景（EditorInterface.open_scene_from_path）
--   tree                            节点树：每条 = 相对路径 [Class] script=…
--   get:<node path>:<prop>          读属性（"" = 场景根）
--   set:<node path>:<prop>=<value>  写属性（number/bool/true/false/vec2:x,y/字符串）
--   add:<parent>:<Class>:<name>     加节点（add_child + set owner，从而能存盘）
--   del:<node path>                 删节点
--   save                            存盘（save_scene，写回场景自己的文件）
--   save:<res path>                 另存（save_scene_as）
--   uset:<node path>:<prop>=<value> 同 set，但走 EditorUndoRedoManager（进撤销栈，可 undo）
--   undo                            撤销（编辑器同一个 UndoRedo 历史）
--   redo                            重做
--   select:<node path>              选中节点（EditorSelection，等价于在场景树里点它）
--   sel                             列出当前选中（相对路径）
--   inspect:<node path>             在 Inspector 里打开（edit_node）
--   shot:<abs png>                  截编辑器窗口（要 DISPLAY，--headless 下返回失败）
--   quit                            立刻收工
--
-- 为什么需要 `--@tool`：LuaScript::can_instantiate 在编辑器里只放行 tool 脚本，
-- 否则打开 main.tscn 会把游戏脚本的 _ready 跑起来（实测 gs.error + quit(2)）。

local EI = nil
local co = nil
local SELF = nil
local results = {}

local function wait(n)
	for _ = 1, (n or 1) do
		coroutine.yield()
	end
end

local function split(s, sep)
	local out, pos = {}, 1
	while true do
		local i = s:find(sep, pos, true)
		if i == nil then
			out[#out + 1] = s:sub(pos)
			break
		end
		out[#out + 1] = s:sub(pos, i - 1)
		pos = i + 1
	end
	return out
end

local function escape(s)
	s = tostring(s)
	s = s:gsub("\\", "\\\\"):gsub("\"", "\\\""):gsub("\n", "\\n"):gsub("\t", "\\t")
	return s
end

local function json(v)
	local t = type(v)
	if v == nil then
		return "null"
	elseif t == "boolean" then
		return tostring(v)
	elseif t == "number" then
		if v == math.floor(v) and math.abs(v) < 1e15 then
			return string.format("%d", v)
		end
		return string.format("%.6g", v)
	elseif t == "table" then
		local is_arr = (#v > 0)
		if is_arr then
			local parts = {}
			for i = 1, #v do
				parts[i] = json(v[i])
			end
			return "[" .. table.concat(parts, ",") .. "]"
		end
		local parts = {}
		for k, x in pairs(v) do
			parts[#parts + 1] = "\"" .. escape(k) .. "\":" .. json(x)
		end
		return "{" .. table.concat(parts, ",") .. "}"
	end
	return "\"" .. escape(v) .. "\""
end

-- 相对路径（相对被编辑场景的根）→ Node。"" 或 nil = 根
local function node_at(root, path)
	if path == nil or path == "" or path == "." then
		return root
	end
	path = path:gsub("^%./", ""):gsub("^/", "")
	local n = root
	for _, seg in ipairs(split(path, "/")) do
		if seg ~= "" then
			n = n.get_node_or_null(gs.NodePath(seg))
			if n == nil then
				return nil
			end
		end
	end
	return n
end

local function walk(n, out, acc)
	local here = (acc == nil or acc == "") and "." or (acc .. "/" .. tostring(n.name))
	local sc = n.get("script")
	local tag = sc ~= nil and (" script=" .. tostring(sc.resource_path or sc)) or ""
	out[#out + 1] = here .. " [" .. tostring(n.get_class()) .. "]" .. tag
	for i = 0, n.get_child_count() - 1 do
		walk(n.get_child(i), out, here)
	end
end

local function parse_value(s)
	if s == nil then
		return nil
	end
	if s == "true" then return true end
	if s == "false" then return false end
	local vx, vy = s:match("^vec2:([%-%d%.]+),([%-%d%.]+)$")
	if vx then
		return gs.Vector2(tonumber(vx), tonumber(vy))
	end
	local num = tonumber(s)
	if num ~= nil then
		return num
	end
	return s -- 字符串（"res://…" 之类）
end

local function show_value(v)
	local t = type(v)
	if t == "table" then
		if v.__t == "Vector2" then
			return "vec2:" .. tostring(v.x) .. "," .. tostring(v.y)
		end
		if v.__t == "Color" then
			return "color:" .. tostring(v.r) .. "," .. tostring(v.g) .. "," .. tostring(v.b) .. "," .. tostring(v.a)
		end
		return v
	end
	if t == "number" then
		return v
	end
	if v == nil then
		return nil
	end
	return tostring(v)
end

-- 词表解析：按 verb 切，不按 ':' 切（值里可能有 ':'，如 vec2:1,2 / res://…）
local function do_op(op, root)
	local verb, rest = op:match("^(%a+):?(.*)$")
	if verb == "tree" then
		local out = {}
		walk(root, out, "")
		return { op = op, ok = true, tree = out }
	elseif verb == "get" then
		local path, prop = rest:match("^(.-):([^:]+)$")
		local n = node_at(root, path)
		if n == nil then
			return { op = op, ok = false, error = "node not found" }
		end
		local v = n.get(prop)
		return { op = op, ok = true, prop = prop, value = show_value(v) }
	elseif verb == "set" then
		local left, raw = rest:match("^([^=]+)=(.*)$")
		if left == nil then
			return { op = op, ok = false, error = "bad set syntax (need <path>:<prop>=<value>)" }
		end
		local path, prop = left:match("^(.-):([^:]+)$")
		local n = node_at(root, path)
		if n == nil then
			return { op = op, ok = false, error = "node not found" }
		end
		n.set(prop, parse_value(raw))
		return { op = op, ok = true, prop = prop, value = show_value(n.get(prop)) }
	elseif verb == "add" then
		local parent_path, cls, name = rest:match("^(.-):([^:]+):([^:]+)$")
		local parent = node_at(root, parent_path)
		if parent == nil then
			return { op = op, ok = false, error = "parent not found" }
		end
		if cls == nil or name == nil then
			return { op = op, ok = false, error = "bad add syntax (need <parent>:<Class>:<name>)" }
		end
		local n = gs.new(cls)
		n.name = name
		parent.add_child(n)
		n.set("owner", root)
		return { op = op, ok = true, class = cls, name = name }
	elseif verb == "del" then
		local n = node_at(root, rest)
		if n == nil then
			return { op = op, ok = false, error = "node not found" }
		end
		local nm = tostring(n.name)
		n.get_parent().remove_child(n)
		n.free()
		return { op = op, ok = true, name = nm }
	elseif verb == "uset" then
		local left, raw = rest:match("^([^=]+)=(.*)$")
		if left == nil then
			return { op = op, ok = false, error = "bad uset syntax (need <path>:<prop>=<value>)" }
		end
		local path, prop = left:match("^(.-):([^:]+)$")
		local n = node_at(root, path)
		if n == nil then
			return { op = op, ok = false, error = "node not found" }
		end
		local old = n.get(prop)
		local nv = parse_value(raw)
		local ur = EI.get_editor_undo_redo()
		ur.create_action("agent: set " .. prop, 0, nil, false, true) -- MERGE_DISABLE
		ur.add_do_property(n, prop, nv)
		ur.add_undo_property(n, prop, old)
		ur.commit_action(true)
		return { op = op, ok = true, prop = prop, value = show_value(n.get(prop)) }
	elseif verb == "undo" or verb == "redo" then
		local ur = EI.get_editor_undo_redo()
		local id = ur.get_object_history_id(root)
		local hist = ur.get_history_undo_redo(id)
		if hist == nil then
			return { op = op, ok = false, error = "no history for edited scene" }
		end
		local did = false
		if verb == "undo" then
			did = hist.has_undo()
			if did then hist.undo() end
		else
			did = hist.has_redo()
			if did then hist.redo() end
		end
		local nm = tostring(hist.get_current_action_name())
		return { op = op, ok = true, did = did, action = nm }
	elseif verb == "select" then
		local n = node_at(root, rest)
		if n == nil then
			return { op = op, ok = false, error = "node not found" }
		end
		local sel = EI.get_selection()
		sel.clear()
		sel.add_node(n)
		return { op = op, ok = true, selected = tostring(n.name) }
	elseif verb == "sel" then
		local sel = EI.get_selection()
		local out = {}
		for _, n in ipairs(sel.get_selected_nodes()) do
			local np = root.get_path_to(n)
			-- get_path_to 返回 NodePath（带 __t 的标记表，真值是 .path 字段）
			out[#out + 1] = (type(np) == "table" and np.path) and tostring(np.path) or tostring(np)
		end
		return { op = op, ok = true, selected = out }
	elseif verb == "inspect" then
		local n = node_at(root, rest)
		if n == nil then
			return { op = op, ok = false, error = "node not found" }
		end
		EI.edit_node(n)
		return { op = op, ok = true, inspecting = tostring(n.name) }
	elseif verb == "shot" then
		local img = SELF.get_root().get_texture()
		local tex = img and img.get_image() or nil
		if tex == nil then
			return { op = op, ok = false, error = "no viewport image (headless?)" }
		end
		local err = tex.save_png(rest)
		return { op = op, ok = err == nil or err == 0, path = rest, size = tostring(tex.get_width()) .. "x" .. tostring(tex.get_height()), err = err and tostring(err) or nil }
	elseif verb == "save" then
		if rest ~= "" then
			EI.save_scene_as(rest)
			return { op = op, ok = true, to = rest }
		end
		local err = EI.save_scene()
		return { op = op, ok = true, to = "(self)", err = err and tostring(err) or nil }
	end
	return { op = op, ok = false, error = "unknown op" }
end

local function main()
	EI = gs.singleton("EditorInterface")
	local ops_raw = gs.singleton("OS").get_environment("ED_OPS")
	local out_path = gs.singleton("OS").get_environment("ED_OUT")
	local ops = {}
	for _, s in ipairs(split(ops_raw or "", ";")) do
		s = s:gsub("^%s+", ""):gsub("%s+$", "")
		if s ~= "" then
			ops[#ops + 1] = s
		end
	end
	wait(3) -- 编辑器要几帧才把 EditorNode 挂稳

	local root = nil
	for _, op in ipairs(ops) do
		local verb, rest = op:match("^(%a+):?(.*)$")
		if verb == "open" then
			local path = rest
			EI.open_scene_from_path(path)
			-- 等场景真的进编辑器（最多 300 帧）
			for _ = 1, 300 do
				root = EI.get_edited_scene_root()
				if root ~= nil then break end
				wait(1)
			end
			results[#results + 1] = { op = op, ok = root ~= nil, root = root ~= nil and tostring(root.name) or nil,
				error = root == nil and "scene did not open" or nil }
		elseif verb == "quit" then
			break
		else
			if root == nil then
				root = EI.get_edited_scene_root()
			end
			if root == nil then
				results[#results + 1] = { op = op, ok = false, error = "no edited scene (did you open:?)" }
			else
				results[#results + 1] = do_op(op, root)
			end
		end
	end

	local nok, nfail = 0, 0
	for _, r in ipairs(results) do
		if r.ok then nok = nok + 1 else nfail = nfail + 1 end
	end
	local payload = { ok = (nfail == 0), ops = #ops, pass = nok, fail = nfail, results = results }
	local line = "ED " .. json(payload)
	if out_path ~= nil and out_path ~= "" then
		local fp = gs.static("FileAccess", "open", out_path, 2) -- WRITE
		if fp ~= nil then
			fp.store_string(json(payload))
			fp.close()
		end
	end
	print(line)
	SELF.quit((nfail == 0) and 0 or 1)
end

function _initialize()
	SELF = self
	co = coroutine.create(main)
end

function _process(_delta)
	if co == nil then
		return
	end
	if coroutine.status(co) == "dead" then
		co = nil
		return
	end
	local ok, err = coroutine.resume(co)
	if not ok then
		co = nil
		print("ED {\"ok\":false,\"error\":\"" .. escape(err) .. "\"}")
		SELF.quit(1)
	end
end

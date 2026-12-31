--@base SceneTree
-- 坏夹具生成器（给素材门禁做判别器自证用，和 tests/selftest.lua 一个思路）
-- 用法：godot --headless --path godot --script res://tests/asset_mutate.lua -- <dir> <mode> [n [m]]
--   blank:<n>     把第 n 帧整帧变透明（「白底没抠掉 / 这格是空的」）
--   freeze:<n>:<m>  把第 m 帧原样拷进第 n 帧（「16 帧其实一样」）
-- 输出：一行 `MUTATE ok <dir> <mode>`；失败 `MUTATE_ERR …` + 退出码 2/3
local OS = gs.singleton("OS")

local function die(msg, code)
	print("MUTATE_ERR " .. msg)
	self.quit(code or 2)
end

local function read_file(p)
	local f = gs.static("FileAccess", "open", p, 1)
	if f == nil then return nil end
	local s = f.get_as_text(); f.close()
	return s
end

function _initialize()
	local a = OS.get_cmdline_user_args()
	if a == nil or #a < 2 then
		die("用法: -- <dir> <blank:n|freeze:n:m>", 2)
		return
	end
	local dir, mode = a[1], a[2]
	local mf = read_file(dir .. "/manifest.json")
	if mf == nil then die("读不了 manifest.json", 3); return end
	local man = gs.json_parse(mf)
	local cw, ch = man.cell[1], man.cell[2]
	-- manifest 的 file 是 basename → 按调用方给的 dir 拼（拷贝目录后不会改到原目录）
	local function frame_path(i)
		local f = man.frames[i].file
		if f:sub(1, 1) == "/" then return f end
		return dir .. "/" .. f
	end

	local kind, n1, n2 = mode:match("^(%a+):?(%d*):?(%d*)$")
	n1 = tonumber(n1)
	if kind == "blank" then
		if n1 == nil then die("blank:<n>", 2); return end
		-- 把那一帧整帧填全透明后存回去
		local zeros = string.rep("\0", cw * ch * 4)
		local img = gs.static("Image", "create_from_data", cw, ch, false, 5, gs.packed("bytes", zeros))
		local err = img.save_png(frame_path(n1 + 1))
		if err ~= 0 then die("save_png 失败", 3); return end
		print(string.format("MUTATE ok %s blank:%d", dir, n1))
		self.quit(0)
		return
	elseif kind == "freeze" then
		n2 = tonumber(n2)
		if n1 == nil or n2 == nil then die("freeze:<n>:<m>", 2); return end
		local src = gs.new("Image")
		if src.load(frame_path(n2 + 1)) ~= 0 then die("读不了源帧", 3); return end
		if src.save_png(frame_path(n1 + 1)) ~= 0 then die("save_png 失败", 3); return end
		print(string.format("MUTATE ok %s freeze:%d:%d", dir, n1, n2))
		self.quit(0)
		return
	end
	die("未知 mode: " .. tostring(mode), 2)
end

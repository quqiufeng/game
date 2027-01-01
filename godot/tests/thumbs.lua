--@base SceneTree
-- 缩略图网格：把 --write-movie 出的一堆 frame*.png 等距抽 N 张拼成一张网格图（M6）
-- 用法：godot --headless --path godot --script res://tests/thumbs.lua -- <dir> <n> [out.png]
local OS = gs.singleton("OS")

local function join(dir, f)
	if dir:sub(-1) == "/" then return dir .. f end
	return dir .. "/" .. f
end

function _initialize()
	local a = OS.get_cmdline_user_args()
	-- 引擎侧 `--agent-op thumbs` 走内嵌 VM（没有命令行 user args）→ 用环境变量兜底
	if #a < 1 then
		local d = OS.get_environment("AGENT_THUMBS_DIR")
		if d ~= "" then
			a = { d, OS.get_environment("AGENT_THUMBS_N") }
		end
	end
	if #a < 1 then
		print("THUMBS_ERR 用法: -- <dir> <n> [out.png]")
		self.quit(2)
		return
	end
	local dir = a[1]
	local n = (#a > 1) and math.floor(tonumber(a[2]) or 12) or 12
	local outp = (#a > 2) and a[3] or join(dir, "thumbs.png")
	local d = gs.static("DirAccess", "open", dir)
	if d == nil then
		print("THUMBS_ERR 打不开目录 " .. dir)
		self.quit(2)
		return
	end
	local files = {}
	for _, f in ipairs(d.get_files()) do
		if f:sub(1, 5) == "frame" and f:sub(-4) == ".png" then
			files[#files + 1] = f
		end
	end
	table.sort(files)
	if #files == 0 then
		print("THUMBS_ERR 目录里没有 frame*.png: " .. dir)
		self.quit(3)
		return
	end
	local k = math.min(n, #files)
	local cols = math.ceil(math.sqrt(k))
	local rows = math.ceil(k / cols)
	local first = gs.static("Image", "load_from_file", join(dir, files[1]))
	if first == nil then
		print("THUMBS_ERR 读不了帧图")
		self.quit(3)
		return
	end
	local tw = 320
	local th = math.floor(0.5 + tw * first.get_height() / first.get_width())
	local grid = gs.static("Image", "create", cols * tw, rows * th, false, 5) -- FORMAT_RGBA8
	grid.fill(gs.Color(0, 0, 0, 1))
	for i = 0, k - 1 do
		local idx = math.floor(0.5 + i * (#files - 1) / math.max(1, k - 1)) + 1
		local img = gs.static("Image", "load_from_file", join(dir, files[idx]))
		if img ~= nil then
			img.convert(5)
			img.resize(tw, th, 1)   -- INTERPOLATE_BILINEAR
			local cx = (i % cols) * tw
			local cy = math.floor(i / cols) * th
			grid.blit_rect(img, gs.Rect2i(0, 0, tw, th), gs.Vector2i(cx, cy))
		end
	end
	local err = grid.save_png(outp)
	if err ~= 0 then
		print("THUMBS_ERR save_png 失败 " .. outp)
		self.quit(4)
		return
	end
	print(string.format("THUMBS OK %s  frames=%d picked=%d grid=%dx%d (%d x %d cells)",
		outp, #files, k, grid.get_width(), grid.get_height(), cols, rows))
	self.quit(0)
end

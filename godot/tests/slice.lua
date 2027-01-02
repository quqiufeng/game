--@base SceneTree
-- 精灵表切片：4x4 角色表 → 逐帧游戏素材（白底抠透明、统一缩放、脚底对齐、水平居中）
-- 用法：godot --headless --path godot --script res://tests/slice.lua -- \
--          <sheet.png> <cols> <rows> <outdir> <name> [cell_w cell_h [bottom_pad [bg_thresh]]]
-- 输出：<outdir>/<name>_0.png … <name>_15.png + <outdir>/manifest.json
--       一行 `SLICE OK …`（frames=16 尺寸 scale 每帧 bbox）；失败 `SLICE_ERR …` + 退出码 2/3/4
--
-- 为什么走 C（native/slice.c + godot/ffi_native.lua）：4096x4096 = 16M 像素，逐像素抠白底
-- 在 Lua 里要几秒，C 里 60ms 级。PNG 编解码仍交给引擎的 Image，不引第三方解码器。
local OS = gs.singleton("OS")
local PS = gs.singleton("ProjectSettings")

local function die(msg, code)
	print("SLICE_ERR " .. msg)
	self.quit(code or 2)
end

function _initialize()
	local a = OS.get_cmdline_user_args()
	if a == nil or #a < 5 then
		print("SLICE_ERR 用法: -- <sheet.png> <cols> <rows> <outdir> <name> [cell_w cell_h [bottom_pad [bg_thresh]]]")
		self.quit(2)
		return
	end
	local sheet = a[1]
	local cols = tonumber(a[2]) or 4
	local rows = tonumber(a[3]) or 4
	local outdir = a[4]
	local name = a[5]
	local cell_w = tonumber(a[6]) or 96
	local cell_h = tonumber(a[7]) or 160
	local bottom_pad = tonumber(a[8]) or 4
	local bg_thresh = tonumber(a[9]) or 238

	local nat = require("ffi_native")
	if not nat.available then
		die("ffi_native 不可用: " .. tostring(nat.err) .. "（先 ./native/build.sh 编 native/libgame_native.so）", 2)
		return
	end

	-- 引擎的 res:// 拼绝对路径：给绝对路径就原样用
	local path = sheet
	if sheet:sub(1, 6) == "res://" then
		path = PS.globalize_path(sheet)
	end
	local img = gs.new("Image")
	local err = img.load(path)
	if err ~= 0 then
		die("读不了图: " .. path .. " err=" .. tostring(err), 3)
		return
	end
	img.convert(5) -- FORMAT_RGBA8（统一成 4 字节/像素，C 侧才好切）
	local sw, sh = img.get_width(), img.get_height()
	local src = img.get_data()

	local ncells = cols * rows
	local bboxes, opaque = {}, 0
	local maxbw, maxbh = 1, 1
	-- 先按「内容分带」切（Nano 的 4x4 表不等分：人物会越过 1/4 格线，等分硬切会把上一行的脚
	-- 切进下一格顶部、同时削掉本行脚底）；带数对不上（==cols*rows）才回退等分网格。
	local cells = nat.slice_cells and nat.slice_cells(src, sw, sh, cols, rows, bg_thresh) or nil
	if cells == nil then
		cells = {}
		for i = 0, ncells - 1 do
			local b = nat.slice_bbox(src, sw, sh, cols, rows, i, bg_thresh)
			if b == nil then
				die(string.format("第 %d 格是空的（白底？cols/rows 数错了？）", i), 3)
				return
			end
			cells[i + 1] = b
		end
	end
	for i = 0, ncells - 1 do
		local b = cells[i + 1]
		bboxes[i] = b
		opaque = opaque + b[5]
		if b[3] - b[1] > maxbw then maxbw = b[3] - b[1] end
		if b[4] - b[2] > maxbh then maxbh = b[4] - b[2] end
	end
	-- 上面 cells 里 1-based；后面用 bboxes[0..ncells-1]（0-based），保持原约定

	-- 统一缩放（所有帧同一个 scale，走路才不会一帧大、一帧小）
	local avail_h = cell_h - bottom_pad
	local scale = math.min(cell_w / maxbw, avail_h / maxbh)

	os.execute(string.format("mkdir -p %q", outdir))
	local frames = {}
	for i = 0, ncells - 1 do
		local b = bboxes[i]
		local bytes = nat.slice_frame(src, sw, sh, bg_thresh, b[1], b[2], b[3], b[4],
			cell_w, cell_h, scale, bottom_pad)
		if bytes == nil then
			die("slice_frame 失败 @" .. i, 4)
			return
		end
		-- 必须走 gs.packed("bytes", …)：光给 Lua 字符串会当 String（create_from_data 收到 0 字节）
		local out = gs.static("Image", "create_from_data", cell_w, cell_h, false, 5, gs.packed("bytes", bytes))
		local outp = string.format("%s/%s_%d.png", outdir, name, i)
		local e2 = out.save_png(outp)
		if e2 ~= 0 then
			die("save_png 失败: " .. outp, 4)
			return
		end
		frames[#frames + 1] = {
			file = string.format("%s_%d.png", name, i), -- basename：目录由调用方给，别写死绝对路径
			bbox = { b[1], b[2], b[3], b[4] },
			opaque = b[5],
		}
	end

	local manifest = {
		name = name,
		sheet = path,
		sheet_size = { sw, sh },
		grid = { cols, rows },
		cell = { cell_w, cell_h },
		bg_thresh = bg_thresh,
		bottom_pad = bottom_pad,
		scale = scale,
		frames = frames,
		frame_count = #frames,
	}
	local mf = gs.static("FileAccess", "open", string.format("%s/manifest.json", outdir), 2)
	if mf ~= nil then
		mf.store_string(gs.json_stringify(manifest))
		mf.close()
	end

	print(string.format("SLICE OK %s/%s_<0..%d>.png  cells=%dx%d cell=%dx%d scale=%.4f bbox=%dx%d opaque=%d",
		outdir, name, #frames - 1, cols, rows, cell_w, cell_h, scale, maxbw, maxbh, opaque))
	self.quit(0)
end

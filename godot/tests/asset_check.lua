--@base SceneTree
-- 素材门禁：判「素材对不对」，不是「加载了没有」
-- 用法：godot --headless --path godot --script res://tests/asset_check.lua -- <dir>
-- 输出：一行 `ASSETCHK {json}`（{ok, frames, cell, opaque_min, motion, failures:[…]}）
--
-- 判据（每条都能抓住一种真实失误）：
--   1. manifest.json 能读、frame_count == 磁盘上的帧数
--   2. 每帧 PNG 能读、尺寸 == cell（不一致 = 裁格参数错/表不是 4x4）
--   3. 每帧非空白（不透明像素占比 >= 1%）= 白底没抠掉 / 某格是空的
--   4. 相邻帧必须有变化（平均差 >= 0.5）= 生成出来的 16 帧其实一样（「静止帧」）
--   5. 脚底对齐（各帧最低不透明行极差 <= 1px）= 走路一帧高一帧矮（会看到抖）
local OS = gs.singleton("OS")

local function die(msg, code)
	print("ASSETCHK_ERR " .. msg)
	self.quit(code or 2)
end

local function read_file(p)
	local f = gs.static("FileAccess", "open", p, 1) -- READ
	if f == nil then return nil end
	local s = f.get_as_text()
	f.close()
	return s
end

function _initialize()
	local a = OS.get_cmdline_user_args()
	if a == nil or #a < 1 then
		die("用法: -- <dir>", 2)
		return
	end
	local dir = a[1]
	local mf = read_file(dir .. "/manifest.json")
	if mf == nil then
		die("读不了 " .. dir .. "/manifest.json", 3)
		return
	end
	local man = gs.json_parse(mf)
	if man == nil or man.frames == nil then
		die("manifest.json 解码失败 / 没有 frames", 3)
		return
	end
	local cw, ch = man.cell[1], man.cell[2]
	local failures = {}
	local function fail(msg) failures[#failures + 1] = msg end

	local n = #man.frames
	if man.frame_count ~= n then
		fail(string.format("manifest frame_count=%s 但 frames 有 %d 条", tostring(man.frame_count), n))
	end

	local px = {}          -- 每帧 RGBA8 字节
	local opacity = {}     -- 不透明占比
	local foot = {}        -- 最低不透明行
	local opaque_min = 1.0
	for i = 1, n do
		local f = man.frames[i].file
		local path = (f:sub(1, 1) == "/" or f:sub(1, 2) == "res") and f or (dir .. "/" .. f)
		local img = gs.new("Image")
		local err = img.load(path)
		if err ~= 0 then
			fail(string.format("第 %d 帧读不了: %s (err=%d)", i - 1, tostring(path), err))
		else
			if img.get_width() ~= cw or img.get_height() ~= ch then
				fail(string.format("第 %d 帧尺寸 %dx%d != cell %dx%d", i - 1, img.get_width(), img.get_height(), cw, ch))
			else
				img.convert(5)
				local data = img.get_data()
				px[i] = data
				local cnt, low = 0, -1
				local total = cw * ch
				for y = 0, ch - 1 do
					for x = 0, cw - 1 do
						local idx = (y * cw + x) * 4
						if string.byte(data, idx + 4) > 8 then
							cnt = cnt + 1
							low = y
						end
					end
				end
				opacity[i] = cnt / total
				foot[i] = low
				if opacity[i] < opaque_min then opaque_min = opacity[i] end
				if opacity[i] < 0.01 and not (man.kind == "fx") then
					fail(string.format("第 %d 帧是空白（不透明占比 %.4f）", i - 1, opacity[i]))
				end
			end
		end
	end

	-- 4) 相邻帧变化
	local motion_sum, motion_n, motion_min = 0.0, 0, 1e9
	for i = 2, n do
		if px[i - 1] and px[i] then
			local da, db = px[i - 1], px[i]
			local sum = 0
			local len = #da
			-- 每 4 字节一个像素：拿 RGB 的差 + alpha 差（两步走，字节循环快）
			local a1, a2 = {}, {}
			for k = 1, len do
				local c = string.byte(da, k)
				local d = string.byte(db, k)
				if c ~= d then sum = sum + math.abs(c - d) end
			end
			local mean = sum / len
			motion_sum = motion_sum + mean
			motion_n = motion_n + 1
			if mean < motion_min then motion_min = mean end
			if mean < 0.5 then
				fail(string.format("第 %d→%d 帧几乎没变化（平均差 %.3f < 0.5）", i - 1, i - 2 + 1, mean))
			end
		end
	end
	local motion = motion_n > 0 and (motion_sum / motion_n) or 0.0

	-- kind=fx（爆炸/烟花这类特效素材）：没有「脚」，也不需要每帧都不透明（尾帧会散光）
	local is_fx = (man.kind == "fx")
	-- 5) 脚底对齐（特效豁免）
	local lo, hi = 1e9, -1
	for i = 1, n do
		if foot[i] and foot[i] >= 0 then
			if foot[i] < lo then lo = foot[i] end
			if foot[i] > hi then hi = foot[i] end
		end
	end
	if (not is_fx) and hi - lo > 1 then
		fail(string.format("脚底没对齐：最低不透明行在 %d..%d（极差 %d > 1）", lo, hi, hi - lo))
	end

	-- 4.5) 中位数占比：「某几帧人没了」这种坏要靠中位数抓（最小值只会掉一点，不会掉到 0）
	local sorted = {}
	for i = 1, n do
		if opacity[i] then sorted[#sorted + 1] = opacity[i] end
	end
	table.sort(sorted)
	local opaque_median = (#sorted > 0) and sorted[math.floor((#sorted + 1) / 2)] or 0.0
	if #sorted > 0 and opaque_median < 0.10 then
		fail(string.format("中位不透明占比 %.4f < 0.10（整张表都是空的/白底没抠掉）", opaque_median))
	end

	local ok = (#failures == 0)
	local payload = {
		ok = ok,
		dir = dir,
		frames = n,
		cell = { cw, ch },
		opaque_min = opaque_min,
		opaque_median = opaque_median,
		motion = motion,
		motion_min = motion_min,
		foot_range = { lo, hi },
		failures = failures,
	}
	print("ASSETCHK " .. gs.json_stringify(payload))
	self.quit(ok and 0 or 1)
end

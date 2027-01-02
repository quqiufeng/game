--@base SceneTree
-- 两图对比 → 一行 PIXDIFF {json}（mean/peak/changed_frac/ssim/phash/roi）—— Lua 版（原 pixdiff.gd）
--   phash: dHash 9x8 灰度 → 64 bit → hex 串（hamming 距离由 gate.lua 算）
--   roi  : HUD 带（顶部 40px）与棋盘各算一份 ssim/changed_frac/mean
-- 用法：A=x.png B=y.png godot --headless --path godot --script res://tests/pixdiff.lua

local OS = gs.singleton("OS")
-- 纯计算走 C 内核（native/pixdiff.c，FFI 见 godot/ffi_native.lua）；拿不到 .so 就回退纯 Lua
local okn, nat = pcall(require, "ffi_native")
if not okn then nat = nil end
local C1 = 6.5025   -- (0.01*255)^2
local C2 = 58.5225  -- (0.03*255)^2

local function img_load(p)
	return gs.static("Image", "load_from_file", p)
end

-- 图片像素字节：get_data() 现在在 Lua 侧是 raw string（每像素 4 字节 RGBA）
local function dhash(img)
	local g = img.duplicate()
	g.resize(9, 8, 1)          -- INTERPOLATE_BILINEAR
	g.convert(0)               -- FORMAT_L8
	local bits = {}
	for y = 0, 7 do
		for x = 0, 7 do
			local a = g.get_pixel(x, y).r
			local b = g.get_pixel(x + 1, y).r
			bits[#bits + 1] = (b > a) and "1" or "0"
		end
	end
	local hexchars = "0123456789abcdef"
	local hexs = {}
	for i = 0, 63, 4 do
		local v = 0
		for k = 0, 3 do
			v = v * 2 + (bits[i + k + 1] == "1" and 1 or 0)
		end
		hexs[#hexs + 1] = hexchars:sub(v + 1, v + 1)
	end
	return table.concat(hexs)
end

local function roi(da, db, w, x0, y0, x1, y1)
	if nat and nat.available then
		-- 纯计算进 C（native/pixdiff.c）：几十万像素的循环，C 里 <1ms，Lua 里要几十 ms
		local r = nat.pixdiff_stats(da, db, w, y1, x0, y0, x1, y1)
		if r then
			return { mean = r.mean, changed_frac = r.changed_frac, ssim = r.ssim }
		end
	end
	local sum, changed, n = 0.0, 0, 0
	for y = y0, y1 - 1 do
		for x = x0, x1 - 1 do
			local idx = (y * w + x) * 4 + 1
			local a0, a1, a2 = da:byte(idx, idx + 2)
			local b0, b1, b2 = db:byte(idx, idx + 2)
			local d = (math.abs(a0 - b0) + math.abs(a1 - b1) + math.abs(a2 - b2))
			d = math.floor(d / 3)
			sum = sum + d
			if d > 2 then changed = changed + 1 end
			n = n + 1
		end
	end
	local bs = 8
	local ssim_sum, nb = 0.0, 0
	for by = y0, y1 - bs, bs do
		for bx = x0, x1 - bs, bs do
			local m1, m2, s1, s2, s12 = 0.0, 0.0, 0.0, 0.0, 0.0
			for y = by, by + bs - 1 do
				for x = bx, bx + bs - 1 do
					local idx = (y * w + x) * 4 + 1
					local a0, a1, a2 = da:byte(idx, idx + 2)
					local b0, b1, b2 = db:byte(idx, idx + 2)
					local v1 = 0.299 * a0 + 0.587 * a1 + 0.114 * a2
					local v2 = 0.299 * b0 + 0.587 * b1 + 0.114 * b2
					m1 = m1 + v1; m2 = m2 + v2
					s1 = s1 + v1 * v1; s2 = s2 + v2 * v2; s12 = s12 + v1 * v2
				end
			end
			local cnt = bs * bs
			m1 = m1 / cnt; m2 = m2 / cnt
			local cv = s12 / cnt - m1 * m2
			local vv1 = s1 / cnt - m1 * m1
			local vv2 = s2 / cnt - m2 * m2
			ssim_sum = ssim_sum + ((2.0 * m1 * m2 + C1) * (2.0 * cv + C2)) / ((m1 * m1 + m2 * m2 + C1) * (vv1 + vv2 + C2))
			nb = nb + 1
		end
	end
	return {
		mean = sum / math.max(1, n),
		changed_frac = changed / math.max(1, n),
		ssim = ssim_sum / math.max(1, nb),
	}
end

function _initialize()
	local pa = OS.get_environment("A")
	local pb = OS.get_environment("B")
	local ia = img_load(pa)
	local ib = img_load(pb)
	if ia == nil or ib == nil then
		print(string.format("PIXDIFF_ERR 打开失败 %s / %s", pa, pb))
		self.quit(2)
		return
	end
	if ia.get_width() ~= ib.get_width() or ia.get_height() ~= ib.get_height() then
		print(string.format("PIXDIFF_ERR 尺寸不同 %dx%d vs %dx%d",
			ia.get_width(), ia.get_height(), ib.get_width(), ib.get_height()))
		self.quit(2)
		return
	end
	ia.convert(5) -- Image.FORMAT_RGBA8
	ib.convert(5)
	local w = ia.get_width()
	local h = ia.get_height()
	local da = ia.get_data()
	local db = ib.get_data()
	local total = w * h
	local sum, peak, changed = 0.0, 0, 0
	local ssim_sum, nblocks = 0.0, 0
	local cstat = nat and nat.pixdiff_stats(da, db, w, h, 0, 0, w, h) or nil
	if cstat then
		-- 全图统计也在 C 里（与上面 roi 同一内核；累加顺序与 Lua 版一致 → 结果逐位相同）
		sum = cstat.mean * total
		changed = cstat.changed_frac * total
		ssim_sum = cstat.ssim
		nblocks = 1
		peak = cstat.peak
	else
		for i = 1, total * 4, 4 do
			local a0, a1, a2 = da:byte(i, i + 2)
			local b0, b1, b2 = db:byte(i, i + 2)
			local d = math.floor((math.abs(a0 - b0) + math.abs(a1 - b1) + math.abs(a2 - b2)) / 3)
			sum = sum + d
			if d > peak then peak = d end
			if d > 2 then changed = changed + 1 end
		end
		local bs = 8
		for by = 0, h - bs, bs do
			for bx = 0, w - bs, bs do
				local m1, m2, s1, s2, s12 = 0.0, 0.0, 0.0, 0.0, 0.0
				for y = by, by + bs - 1 do
					for x = bx, bx + bs - 1 do
						local idx = (y * w + x) * 4 + 1
						local a0, a1, a2 = da:byte(idx, idx + 2)
						local b0, b1, b2 = db:byte(idx, idx + 2)
						local v1 = 0.299 * a0 + 0.587 * a1 + 0.114 * a2
						local v2 = 0.299 * b0 + 0.587 * b1 + 0.114 * b2
						m1 = m1 + v1; m2 = m2 + v2
						s1 = s1 + v1 * v1; s2 = s2 + v2 * v2; s12 = s12 + v1 * v2
					end
				end
				local n = bs * bs
				m1 = m1 / n; m2 = m2 / n
				local v1v = s1 / n - m1 * m1
				local v2v = s2 / n - m2 * m2
				local cv = s12 / n - m1 * m2
				ssim_sum = ssim_sum + ((2.0 * m1 * m2 + C1) * (2.0 * cv + C2)) / ((m1 * m1 + m2 * m2 + C1) * (v1v + v2v + C2))
				nblocks = nblocks + 1
			end
		end
	end
	local phash = dhash(ia)
	local phash_b = dhash(ib)
	local res = {
		w = w, h = h,
		mean = sum / total,
		peak = peak,
		changed_frac = changed / total,
		ssim = ssim_sum / math.max(1, nblocks),
		phash = phash,
		phash_a = phash,
		phash_b = phash_b,
		roi = {
			hud = roi(da, db, w, 0, 0, w, 40),
			board = roi(da, db, w, 0, 40, w, h),
		},
	}
	print("PIXDIFF " .. gs.json_stringify(res))
	self.quit(0)
end

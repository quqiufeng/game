-- FFI 封装：game 的 C 热计算内核（native/*.c → native/libgame_native.so）
--
-- 约定（项目里「大量纯计算」一律走这条路）：
--   * C 代码放 native/，`./native/build.sh` 编成 native/libgame_native.so
--   * 这个文件是唯一的 ffi.cdef + ffi.load 点；调用方 require("ffi_native")
--   * 拿不到 .so / 没有 ffi（别的 lua、别的架构）→ load() 返回 nil，调用方回退纯 Lua
--   * C 里**不许碰 Godot 对象**（那是引擎内 C++，FFI 摸不到，只能走 modules/luajit 的 bridge）
--   * C 里**不许** -ffast-math / rand / 时间 —— 结果必须只随输入变（sim_hash、golden 要对齐）
--
-- 用法：
--   local nat = require("ffi_native")
--   local r = nat and nat.pixdiff_stats(da, db, w, h, x0, y0, x1, y1)
--   -- r = { mean=…, changed_frac=…, ssim=…, peak=… } 或 nil（回退纯 Lua）
--
-- 测试：luajit -e 'package.path="godot/?.lua;"..package.path; print(require("ffi_native") ~= nil)'

local M = {}

local function candidates()
	local list = {}
	-- 1) 引擎里：res:// 是 <repo>/godot，native/ 在它旁边
	local ok, ps = pcall(function()
		return gs.singleton("ProjectSettings")
	end)
	if ok and ps then
		local base = ps.globalize_path("res://")
		if base and base ~= "" then
			list[#list + 1] = base .. "../native/libgame_native.so"
			list[#list + 1] = base .. "native/libgame_native.so"
		end
	end
	-- 2) 环境变量（部署/调试时显式指定）
	local env = os.getenv("GAME_NATIVE_LIB")
	if env and env ~= "" then
		list[#list + 1] = env
	end
	-- 3) 纯 luajit（cwd = 仓库根）
	list[#list + 1] = "native/libgame_native.so"
	list[#list + 1] = "./native/libgame_native.so"
	return list
end

local function try_load()
	local ok, ffi = pcall(require, "ffi")
	if not ok or type(ffi) ~= "table" then
		return nil, "no ffi"
	end
	local lib, err
	for _, p in ipairs(candidates()) do
		local ok2, l = pcall(ffi.load, p)
		if ok2 then
			lib = l
			break
		end
		err = l
	end
	if not lib then
		return nil, "load failed: " .. tostring(err)
	end
	ffi.cdef [[
		int game_native_version(void);
		int game_pixdiff_stats(const uint8_t *da, const uint8_t *db, int w, int h,
			int x0, int y0, int x1, int y1, double *out);
		double *game_pixdiff_buf(void);
		int game_slice_bbox(const uint8_t *src, int sw, int sh, int cols, int rows, int idx,
			int bg_thresh, int *out);
		int game_slice_frame(const uint8_t *src, int sw, int sh, int bg_thresh,
			int bx0, int by0, int bx1, int by1,
			int out_w, int out_h, double scale, int bottom_pad, uint8_t *dst);
		int game_vid2sprite(const char *frames_dir, const char *out_dir, const char *name,
			int want, int cw, int ch, int cols, int rows,
			double min_diff, double seg_thresh, int pad,
			int *out_i, double *out_d);
	]]
	-- ABI 版本对不上就当没加载（宁可用慢的 Lua，也不要错的结果）
	local ver = lib.game_native_version()
	if ver ~= 3 then
		return nil, "abi mismatch: " .. tostring(ver)
	end
	return { ffi = ffi, lib = lib }
end

-- 一次性加载（失败就整模块置 nil，调用方每次只判一次 nil）
local loaded, lerr = try_load()
if not loaded then
	M.err = lerr
	return nil
end

local ffi = loaded.ffi
local lib = loaded.lib

-- 统计结果的复用缓冲（4 个 double：mean/changed_frac/ssim/peak）——别改它的内容，只读
local out = ffi.new("double[4]")

-- da/db 是 RGBA8 裸字节（Lua 字符串或 cdata 都行）
function M.pixdiff_stats(da, db, w, h, x0, y0, x1, y1)
	local pa = ffi.cast("const uint8_t *", da)
	local pb = ffi.cast("const uint8_t *", db)
	local rc = lib.game_pixdiff_stats(pa, pb, w, h, x0, y0, x1, y1, out)
	-- 注意：pa/pb 是对 Lua 字符串的裸指针，这个函数只在这里用、不返回、不缓存 —— gc 安全
	ffi.gc(pa, nil)
	if rc == 0 then
		return nil
	end
	return { mean = out[0], changed_frac = out[1], ssim = out[2], peak = out[3] }
end

-- 精灵表切片：一格的白底抠掉后的包围盒 {x0,y0,x1,y1,opaque}；空/非法返回 nil
local bbox_out = ffi.new("int[5]")
function M.slice_bbox(src, sw, sh, cols, rows, idx, bg_thresh)
	local p = ffi.cast("const uint8_t *", src)
	local rc = lib.game_slice_bbox(p, sw, sh, cols, rows, idx, bg_thresh or 238, bbox_out)
	ffi.gc(p, nil)
	if rc == 0 then
		return nil
	end
	return { bbox_out[0], bbox_out[1], bbox_out[2], bbox_out[3], bbox_out[4] }
end

-- 把一格按包围盒缩进 out_w x out_h（统一 scale，脚底对齐，水平居中）→ 返回 RGBA8 Lua 字符串
function M.slice_frame(src, sw, sh, bg_thresh, bx0, by0, bx1, by1, out_w, out_h, scale, bottom_pad)
	local n = out_w * out_h * 4
	local dst = ffi.new("uint8_t[?]", n)
	local p = ffi.cast("const uint8_t *", src)
	local rc = lib.game_slice_frame(p, sw, sh, bg_thresh or 238, bx0, by0, bx1, by1,
		out_w, out_h, scale, bottom_pad or 0, dst)
	ffi.gc(p, nil)
	if rc == 0 then
		return nil
	end
	return ffi.string(dst, n)
end

-- AI 视频 → 精灵表（native/vidsprite.c）：读 frames_dir 的全帧 PNG → 抠绿幕 → 缩 cell
-- → 脚底对齐 → 挑动作段 → 写 <name>_k.png / sheet.png / manifest.json。
-- 返回 { nframes, seg_a, seg_b, picks={…}, min_adj_diff, keyed } 或 nil+rc（rc: 1 读不了 2 全空帧 3 帧不够 4 写失败）
local v2s_i = ffi.new("int[?]", 4 + 64)
local v2s_d = ffi.new("double[2]")
function M.vid2sprite(frames_dir, out_dir, name, want, cw, ch, cols, rows, min_diff, seg_thresh, pad)
	local rc = lib.game_vid2sprite(frames_dir, out_dir, name, want, cw, ch, cols, rows,
		min_diff, seg_thresh, pad, v2s_i, v2s_d)
	if rc ~= 0 then
		return nil, rc
	end
	local picks = {}
	for k = 0, v2s_i[3] - 1 do picks[#picks + 1] = v2s_i[4 + k] end
	return { nframes = v2s_i[0], seg_a = v2s_i[1], seg_b = v2s_i[2],
		picks = picks, min_adj_diff = v2s_d[0], keyed = v2s_d[1] ~= 0 }
end

M.version = lib.game_native_version()

return M

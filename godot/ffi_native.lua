-- FFI 封装：game 的 C 热计算内核（native/*.c → native/libgame_native.so）
--
-- 约定（项目里「大量纯计算」一律走这条路）：
--   * C 代码放 native/，`./native/build.sh` 编成 native/libgame_native.so
--   * 这个文件是唯一的 ffi.cdef + ffi.load 点；调用方 require("ffi_native")
--   * 拿不到 .so / 没有 ffi / 符号缺 / ABI 不符 → 返回**全桩表**（`nat.available=false`，
--     每个包装函数返回 nil），调用方按约定回退纯 Lua；原因在 `nat.err` + 一行 stderr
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

-- ABI = native/libgame_native.so 的 game_native_version() 期望值；
-- REQUIRED_SYMS = cdef 里声明的**全部**导出符号，加载时逐个摸一遍（少一个就整模块判失败）。
-- 加新 C 内核的流程：cdef 加声明 → 这里加符号名 → 下面加包装函数（别让调用方碰 nat.lib）。
local ABI = 4
local REQUIRED_SYMS = {
	"game_native_version", "game_pixdiff_stats", "game_slice_bbox", "game_slice_frame", "game_slice_cells",
	"game_norm_scan", "game_norm_frame", "game_vid2sprite",
}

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
		int game_slice_bbox(const uint8_t *src, int sw, int sh, int cols, int rows, int idx,
			int bg_thresh, int *out);
		int game_slice_cells(const uint8_t *src, int sw, int sh, int cols, int rows,
			int bg_thresh, int *out);
		int game_slice_frame(const uint8_t *src, int sw, int sh, int bg_thresh,
			int bx0, int by0, int bx1, int by1,
			int out_w, int out_h, double scale, int bottom_pad, uint8_t *dst);
		int game_norm_scan(const char *path, int thresh, int *out);
		int game_norm_frame(const char *in_path, const char *out_path, double k,
			int cw, int ch, int foot_row, int *o);
		int game_vid2sprite(const char *frames_dir, const char *out_dir, const char *name,
			int want, int cw, int ch, int cols, int rows,
			double min_diff, double seg_thresh, int pad,
			int *out_i, double *out_d);
	]]
	-- 符号全解析才算加载成功：ffi.load 是惰性绑定的，少一个符号只会在**调用时**炸，
	-- 所以这里把 cdef 里声明的每个 game_* 都 pcall 摸一遍（老 .so 少 norm_* 也能当场发现）
	local missing = {}
	for _, name in ipairs(REQUIRED_SYMS) do
		if not pcall(function() return lib[name] end) then missing[#missing + 1] = name end
	end
	if #missing > 0 then
		return nil, "missing symbol(s): " .. table.concat(missing, ", ")
	end
	-- ABI 版本对不上就当没加载（宁可用慢的 Lua，也不要错的结果）
	local ver = lib.game_native_version()
	if ver ~= ABI then
		return nil, "abi mismatch: got " .. tostring(ver) .. ", want " .. ABI
	end
	return { ffi = ffi, lib = lib }
end

-- 加载一次。**无论成败都返回同一张表 M**（`M.available` 表成败）——
-- 坑：LuaJIT 的 require 在 loader 返回 nil 时会把 package.loaded[name] 置成 true，
--     于是 `local nat = require("ffi_native"); if nat then …` 假阳性，拿到的是 boolean true，
--     一调就 "attempt to index a boolean"。所以失败时给的是「全桩表」，不是 nil。
local loaded, lerr = try_load()
if not loaded then
	M.available = false
	M.err = lerr
	io.stderr:write("[ffi_native] " .. tostring(lerr) .. "\n")
	-- 桩：一律返回 nil（调用方按约定回退纯 Lua），vid2sprite 的 rc 给 5=内核不可用
	local function noop() return nil end
	for _, n in ipairs({ "pixdiff_stats", "slice_bbox", "slice_cells", "slice_frame", "norm_scan", "norm_frame" }) do
		M[n] = noop
	end
	M.vid2sprite = function() return nil, 5 end
	return M
end
M.available = true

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

-- 内容分带切格：按白色间隙切出 cols x rows 个内容带（Nano 的 4x4 表不等分，等分硬切会把上一行
-- 的脚切进下一格顶部）。返回 { {x0,y0,x1,y1,opaque}, ... }；带数对不上返回 nil（调用方回退等分网格）
local cells_out = ffi.new("int[?]", 5 * 64)
function M.slice_cells(src, sw, sh, cols, rows, bg_thresh)
	local p = ffi.cast("const uint8_t *", src)
	local n = lib.game_slice_cells(p, sw, sh, cols, rows, bg_thresh or 238, cells_out)
	ffi.gc(p, nil)
	if n <= 0 then
		return nil
	end
	local t = {}
	for i = 0, n - 1 do
		t[#t + 1] = { cells_out[i * 5 + 0], cells_out[i * 5 + 1],
			cells_out[i * 5 + 2], cells_out[i * 5 + 3], cells_out[i * 5 + 4] }
	end
	return t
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

-- 正面走帧归一化（native/normfront.c）：
--   norm_scan(path, thresh) → { w, h, x0, y0, x1, y1 }（闭区间，alpha>thresh 的包围盒）或 nil
--   norm_frame(in, out, k, cw, ch, foot_row) → { bbox={x0,y0,x1,y1}, opaque } 或 nil
local norm_scan_out = ffi.new("int[6]")
function M.norm_scan(path, thresh)
	local rc = lib.game_norm_scan(path, thresh or 8, norm_scan_out)
	if rc ~= 1 then return nil end
	return { w = norm_scan_out[0], h = norm_scan_out[1], x0 = norm_scan_out[2],
		y0 = norm_scan_out[3], x1 = norm_scan_out[4], y1 = norm_scan_out[5] }
end

local norm_frame_out = ffi.new("int[5]")
function M.norm_frame(in_path, out_path, k, cw, ch, foot_row)
	local rc = lib.game_norm_frame(in_path, out_path, k, cw, ch, foot_row, norm_frame_out)
	if rc ~= 1 then return nil end
	return { bbox = { norm_frame_out[0], norm_frame_out[1], norm_frame_out[2], norm_frame_out[3] },
		opaque = norm_frame_out[4] }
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

-- escape hatch：真需要直接调 C 时用 nat.lib.<symbol>（cdef 里的签名已声明）；
-- 常规一律走上面的包装函数（缓冲复用 / nil 约定 / rc 翻译都在这儿）。
M.ffi = ffi
M.lib = lib
M.abi = ABI
M.version = lib.game_native_version()
M.syms = REQUIRED_SYMS

return M

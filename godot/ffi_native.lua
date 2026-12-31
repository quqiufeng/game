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
	]]
	-- ABI 版本对不上就当没加载（宁可用慢的 Lua，也不要错的结果）
	local ver = lib.game_native_version()
	if ver ~= 1 then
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

M.version = lib.game_native_version()

return M

-- tools/norm_front.lua —— 正面走帧集归一化：cell 280x420、人物高 300、脚底恒在 371 行
--
-- 用法：luajit tools/norm_front.lua <dir> <prefix> [--cw 280] [--ch 420] [--target-h 300] [--foot 371]
--       就地改写 <dir>/<prefix>_*.png + <dir>/manifest.json
--
-- 数值活全在 C：native/normfront.c（game_norm_scan / game_norm_frame）→ 走 godot/ffi_native.lua。
-- 这里只做：列文件 / 求中位高度 / 算 k / 调 C / 写 manifest。
-- 判据：输出一行 `NORM {dir, k, n, h_min, h_max, foot_min, foot_max}`；
--       之后 `luajit tests/asset.lua check <dir>` 应为 SLICE CHECK PASS。
-- 退出码：0 成功 / 2 用法错 / 3 读不到帧或 C 内核缺失。

local ROOT = io.popen("pwd"):read("*l")
package.path = ROOT .. "/godot/?.lua;" .. ROOT .. "/sim/game/?.lua;" .. package.path
local json = require("json")
local nat = require("ffi_native")

local function bail(msg, code)
  print("NORM_ERR " .. tostring(msg))
  os.exit(code or 3)
end

-- ---------- 参数 ----------
local argv = { ... }
local dir, prefix
local cw, ch, target_h, foot_row = 280, 420, 300, 371
local i = 1
while i <= #argv do
  local a = argv[i]
  if a == "--cw" then cw = tonumber(argv[i + 1]); i = i + 2
  elseif a == "--ch" then ch = tonumber(argv[i + 1]); i = i + 2
  elseif a == "--target-h" then target_h = tonumber(argv[i + 1]); i = i + 2
  elseif a == "--foot" then foot_row = tonumber(argv[i + 1]); i = i + 2
  elseif not dir then dir = a; i = i + 1
  elseif not prefix then prefix = a; i = i + 1
  else bail("未知参数 " .. tostring(a), 2) end
end
if not dir or not prefix then
  bail("用法: luajit tools/norm_front.lua <dir> <prefix> [--cw 280 --ch 420 --target-h 300 --foot 371]", 2)
end
dir = dir:gsub("/+$", "")
if not nat.available then bail("ffi_native 不可用: " .. tostring(nat.err) .. "（./native/build.sh）") end

-- ---------- 列帧：<prefix>_<n>.png 按 n 排序 ----------
local files = {}
do
  local p = io.popen(string.format("ls -1 %q 2>/dev/null", dir))
  for line in p:lines() do
    local n = line:match("^" .. prefix:gsub("%p", "%%%0") .. "_(%d+)%.png$")
    if n then files[#files + 1] = { n = tonumber(n), name = line } end
  end
  p:close()
  table.sort(files, function(a, b) return a.n < b.n end)
end
if #files == 0 then bail("在 " .. dir .. " 里没找到 " .. prefix .. "_*.png") end

-- ---------- 扫包围盒 → 中位高度 → k ----------
local heights = {}
for _, f in ipairs(files) do
  local s = nat.norm_scan(dir .. "/" .. f.name, 8)
  if not s then bail("norm_scan 失败: " .. f.name) end
  heights[#heights + 1] = s.y1 - s.y0 + 1
end
table.sort(heights)
local n = #heights
local med
if n % 2 == 1 then med = heights[(n + 1) / 2]
else med = (heights[n / 2] + heights[n / 2 + 1]) / 2 end
local k = target_h / med

-- ---------- 逐帧归一化（就地改写） ----------
-- k == 1：帧已经是归一化后的尺度 → **一个字节都不动**（重裁一次 bbox 会漂 1px、
-- 让 motion 从 8.36 掉到 8.20），只按现有内容报数。重复跑 = 严格的 no-op（幂等）。
local frames, hmin, hmax, fmin, fmax = {}, math.huge, -math.huge, math.huge, -math.huge
local noop = math.abs(k - 1.0) < 1e-9
for _, f in ipairs(files) do
  if noop then
    local s = nat.norm_scan(dir .. "/" .. f.name, 8)
    local h = s.y1 - s.y0 + 1
    if h < hmin then hmin = h end
    if h > hmax then hmax = h end
    if s.y1 < fmin then fmin = s.y1 end
    if s.y1 > fmax then fmax = s.y1 end
    goto continue
  end
  local path = dir .. "/" .. f.name
  local r = nat.norm_frame(path, path, k, cw, ch, foot_row)
  if not r then bail("norm_frame 失败: " .. f.name) end
  local bb = r.bbox
  frames[#frames + 1] = { file = f.name, bbox = bb, opaque = r.opaque }
  local h = bb[4] - bb[2] + 1
  if h < hmin then hmin = h end
  if h > hmax then hmax = h end
  if bb[4] < fmin then fmin = bb[4] end
  if bb[4] > fmax then fmax = bb[4] end
  ::continue::
end

if noop then
  print(json.encode({ dir = dir, k = k, n = #files, name = prefix, noop = true,
    h_min = hmin, h_max = hmax, foot_min = fmin, foot_max = fmax }))
  return
end

-- ---------- 写 manifest.json ----------
local mf = dir .. "/manifest.json"
local man = {}
do
  local fh = io.open(mf, "r")
  if fh then
    local txt = fh:read("*a"); fh:close()
    local ok, t = pcall(json.decode, txt)
    if ok and type(t) == "table" then man = t end
  end
end
man.frames = json.array(frames)
man.norm = { from_h = med, to_h = target_h, k = k, foot = foot_row }
man.cell = json.array({ cw, ch })
man.frame_count = #frames
man.name = prefix
local out = io.open(mf, "w")
out:write(json.encode(man))
out:close()

print(json.encode({
  dir = dir, k = k, n = #frames, name = prefix,
  h_min = hmin, h_max = hmax, foot_min = fmin, foot_max = fmax,
}))

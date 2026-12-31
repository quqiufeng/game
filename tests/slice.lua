-- tests/slice.lua —— 精灵表切片 + 素材门禁入口（LuaJIT 直调，不用 sh 包装）
--   luajit tests/slice.lua <sheet.png> [--cols 4 --rows 4 --cell 96x160 --pad 4 --bg 238 --out DIR --name NAME]
--   luajit tests/slice.lua --check <dir>            # 只跑素材门禁
--   luajit tests/slice.lua --selftest               # 判别器自证（2 个坏夹具：空白帧 / 静止帧）
-- 退出码：0 全部通过 / 1 门禁红 / 2 用法错 / 3 godot 侧失败
--
-- 门禁判据（素材「对不对」而不是「加载了没有」）：
--   manifest.json 存在且 frame_count == 文件数；每帧 PNG 能读、尺寸 == cell；
--   每帧非空白（不透明像素占比 > 1%）；相邻帧必须有变化（平均差 > 阈，防 4 帧一样）；
--   脚底对齐（各帧最低不透明行一致，±1px）。
local ROOT = io.popen("pwd"):read("*l")
local GODOT = os.getenv("ISO_GODOT") or (os.getenv("HOME") .. "/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64")
package.path = ROOT .. "/sim/game/?.lua;" .. package.path
local json = require("json")

local function run_godot(script, args)
  local cmd = string.format("%q --headless --path %q --script res://tests/%s -- %s 2>&1",
    GODOT, ROOT .. "/godot", script, args or "")
  local p = io.popen(cmd, "r")
  local out = p:read("*a") or ""
  p:close()
  return out
end

local function has(t, s) return t:find(s, 1, true) ~= nil end

local function read_manifest(dir)
  local f = io.open(dir .. "/manifest.json", "rb")
  if not f then return nil end
  local s = f:read("*a"); f:close()
  return json.decode(s)
end

-- 素材门禁：用 godot 侧一张小脚本读 PNG 像素统计（引擎 Image 才认得 PNG，别在 Lua 里手解）
local function asset_check(dir)
  -- 引擎里的 FileAccess 会按 res:// 解析相对路径 → 一律给绝对路径
  if dir:sub(1, 1) ~= "/" then dir = ROOT .. "/" .. dir end
  local out = run_godot("asset_check.lua", string.format("%q", dir))
  local line = out:match("ASSETCHK (%b{})")
  if not line then
    io.stderr:write("slice: asset_check.lua 没吐出 ASSETCHK 行\n" .. out:sub(-1500) .. "\n")
    return nil, 3
  end
  local res = json.decode(line)
  if res.ok then
    io.write(string.format("SLICE CHECK PASS frames=%d cell=%dx%d opaque_med=%.1f%% opaque_min=%.1f%% motion=%.2f\n",
      res.frames, res.cell[1], res.cell[2], (res.opaque_median or 0) * 100, res.opaque_min * 100, res.motion))
    return res, 0
  end
  for _, f in ipairs(res.failures or {}) do io.write("SLICE CHECK FAIL " .. tostring(f) .. "\n") end
  io.write(string.format("SLICE CHECK FAIL (%d 项)\n", #(res.failures or {})))
  return res, 1
end

local sheet, outdir, name, cols, rows, cw, ch, pad, bg
local mode = "slice"
local i = 1
while i <= #arg do
  local a = arg[i]
  if a == "--check" then mode = "check"; i = i + 1; outdir = arg[i]
  elseif a == "--selftest" then mode = "selftest"
  elseif a == "--cols" then i = i + 1; cols = tonumber(arg[i])
  elseif a == "--rows" then i = i + 1; rows = tonumber(arg[i])
  elseif a == "--cell" then i = i + 1; cw, ch = tostring(arg[i]):match("^(%d+)x(%d+)$"); cw, ch = tonumber(cw), tonumber(ch)
  elseif a == "--pad" then i = i + 1; pad = tonumber(arg[i])
  elseif a == "--bg" then i = i + 1; bg = tonumber(arg[i])
  elseif a == "--out" then i = i + 1; outdir = arg[i]
  elseif a == "--name" then i = i + 1; name = arg[i]
  elseif a:sub(1, 2) == "--" then io.stderr:write("slice.lua: 未知参数 " .. a .. "\n"); os.exit(2)
  elseif sheet == nil then sheet = a
  else io.stderr:write("slice.lua: 多余参数 " .. a .. "\n"); os.exit(2)
  end
  i = i + 1
end

if mode == "check" then
  if not outdir then io.stderr:write("slice.lua: --check 需要目录\n"); os.exit(2) end
  local _, rc = asset_check(outdir)
  os.exit(rc or 1)
end

if mode == "selftest" then
  -- 判别器自证：好目录必须 PASS，两个坏夹具各自红在预期那条
  local src = ROOT .. "/godot/assets/knight_walk16"
  local work = ROOT .. "/out/slice_selftest"
  os.execute(string.format("rm -rf %q && mkdir -p %q", work, work))
  local function godot_mutate(dir, spec)
    local o = run_godot("asset_mutate.lua", string.format("%q %s", dir, spec))
    return (o:find("MUTATE ok", 1, true) ~= nil), o
  end
  local function check(dir)
    local p = io.popen(string.format("luajit tests/slice.lua --check %q 2>&1", dir))
    local o = p:read("*a") or ""; p:close()
    local pass = o:find("SLICE CHECK PASS", 1, true) ~= nil
    return pass, o
  end

  local pass_good, out_good = check(src)
  local fails, total = 0, 0
  local function judge(name, ok, detail)
    total = total + 1
    if not ok then fails = fails + 1 end
    io.write(string.format("  %s %s %s\n", ok and "ok  " or "FAIL", name, detail or ""))
  end

  judge("good → PASS", pass_good, pass_good and "" or out_good:sub(-200))

  -- 坏夹具 1：第 3 帧整帧透明（「白底没抠掉 / 这格是空的」）
  os.execute(string.format("cp -r %q %q", src, work .. "/blank"))
  local m1 = godot_mutate(work .. "/blank", "blank:3")
  local p1, o1 = check(work .. "/blank")
  judge("blank:3 → 红在「第 3 帧是空白」", m1 and (not p1) and o1:find("第 3 帧是空白", 1, true) ~= nil,
    (not p1) and "" or "没红")

  -- 坏夹具 2：第 4 帧拷成与第 3 帧一样（「16 帧其实一样」）
  os.execute(string.format("cp -r %q %q", src, work .. "/freeze"))
  local m2 = godot_mutate(work .. "/freeze", "freeze:4:3")
  local p2, o2 = check(work .. "/freeze")
  judge("freeze:4:3 → 红在「第 4→4 帧几乎没变化」", m2 and (not p2) and o2:find("几乎没变化", 1, true) ~= nil,
    (not p2) and "" or "没红")

  if fails == 0 then
    io.write(string.format("SLICE SELFTEST PASS (%d/%d 夹具红在预期那条)\n", total, total))
    os.exit(0)
  end
  io.write(string.format("SLICE SELFTEST FAIL (%d/%d 不符)\n", fails, total))
  os.exit(1)
end

if not sheet then
  io.stderr:write("slice.lua: 需要 <sheet.png> 或 --check <dir> 或 --selftest\n")
  os.exit(2)
end
cols, rows = cols or 4, rows or 4
cw, ch = cw or 96, ch or 160
pad, bg = pad or 4, bg or 238
name = name or "sprite"
outdir = outdir or (ROOT .. "/out/sliced")

local args = string.format("%q %d %d %q %q %d %d %d %d", sheet, cols, rows, outdir, name, cw, ch, pad, bg)
local out = run_godot("slice.lua", args)
local okline
for line in out:gmatch("[^\n]+") do
  if line:find("SLICE OK", 1, true) or line:find("SLICE_ERR", 1, true) then okline = line end
end
if okline then print(okline) else print(out:sub(-1000)) end
if not (okline and okline:find("SLICE OK", 1, true)) then os.exit(3) end

local _, rc = asset_check(outdir)
os.exit(rc or 1)

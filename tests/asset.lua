-- tests/asset.lua —— 素材生成「一条命令」入口（LuaJIT 直调，不用 sh 包装）
--
--   luajit tests/asset.lua gen --name knight --prompt "<4x4 表的重绘提示词>"
--        [--ref IMG]… [--res 4K] [--cols 4 --rows 4] [--cell 96x160] [--out DIR]
--   luajit tests/asset.lua meta <dir>        # 只看 meta.json（回溯源）
--   luajit tests/asset.lua install <srcdir> [--dest DIR]   # 切片成品装进 godot/assets/ + 落 meta + 跑门禁
--   luajit tests/asset.lua check <dir>       # 素材门禁（= tests/slice.lua --check）
--
-- 一条命令 = 出 4x4 表（Nano Banana）→ 切片（C 内核）→ 素材门禁 → 写 meta.json。
-- 输出：一行 JSON `ASSET {"ok":true,…}`；失败 `ASSET {"ok":false,"step":"gen|slice|gate","error":…}`
-- 退出码：0 全绿 / 1 门禁红 / 2 用法错 / 3 出图失败 / 4 切片失败。
--
-- 为什么要有 meta.json（design.md §10.5 早就要求、一直没做）：
--   回答「这轮重出不可比」——提示词、参考图（md5）、模型、分辨率、切片参数、成品 md5 都记下来；
--   不然素材只会越生成越乱，没法回溯是提示词变了还是参考图换了。
local ROOT = io.popen("pwd"):read("*l")
package.path = ROOT .. "/sim/game/?.lua;" .. package.path
local json = require("json")
local sha = require("sha256")

-- 出图：两条路，默认走 LuaJIT FFI + libcurl 的 tools/apimart.lua（不再 fork curl/jq 子进程）；
-- 设 ASSET_NANO_SH=<sh> 可回退老的 tools/img_nano.sh（同一套 apimart 接口，输出都是「一行一个文件路径」）。
local NANO = os.getenv("ASSET_NANO_SH") or (ROOT .. "/tools/img_nano.sh")
local APIMART = os.getenv("ASSET_APIMART_LUA") or (ROOT .. "/tools/apimart.lua")
-- 默认出图模型：nano-banana-3-ext（按张计费 0.12 credits/张，素材门禁 PASS）。
-- 原来默认 gemini-nano-banana-2.1 是 token 计费，实测一张 4x4 表 0.305 credits（贵 2.5 倍）
-- ——实测对比见 design.md §12.15.15。--model 可覆盖。
local DEFAULT_MODEL = os.getenv("ASSET_MODEL") or "nano-banana-3-ext"

local function sha256_file(p)
  local f = io.open(p, "rb")
  if not f then return nil end
  local s = f:read("*a"); f:close()
  return sha.sha256(s)
end

local function file_size(p)
  local f = io.open(p, "rb")
  if not f then return nil end
  local n = #(f:read("*a")); f:close()
  return n
end

local function read_json(p)
  local f = io.open(p, "rb")
  if not f then return nil end
  local s = f:read("*a"); f:close()
  local ok, v = pcall(json.decode, s)
  if not ok then return nil end
  return v
end

local function write_file(p, s)
  local f = assert(io.open(p, "wb"))
  f:write(s); f:close()
end

local function fail(step, msg, code)
  print("ASSET " .. json.encode({ ok = false, step = step, error = msg }))
  os.exit(code or 1)
end

local function cmd_check(dir)
  local p = io.popen(string.format("luajit tests/slice.lua --check %q 2>&1", dir))
  local out = p:read("*a") or ""
  p:close()
  local pass = out:find("SLICE CHECK PASS", 1, true) ~= nil
  return pass, out
end

local function cmd_gen(args)
  local name, prompt, outdir, res = args.name, args.prompt, args.out, args.res or "4K"
  local cols, rows = tonumber(args.cols) or 4, tonumber(args.rows) or 4
  local cell = args.cell or "96x160"
  if not name then fail("usage", "需要 --name", 2) end
  if not prompt then fail("usage", "需要 --prompt", 2) end
  outdir = outdir or (ROOT .. "/out/asset_" .. name)
  -- 必须绝对路径：img_nano.sh 把产物路径按它拿到的 --out 原样打印，而下面找 sheet 的正则要求 ^/
  if outdir:sub(1, 1) ~= "/" then outdir = ROOT .. "/" .. outdir end
  os.execute(string.format("mkdir -p %q/nano", outdir))

  -- 1) 出 4x4 表（Nano）；--ref 全部原样透传（锁形象必须传同一张参考图）
  local refs = ""
  local ref_meta = {}
  for _, r in ipairs(args.ref) do
    local abs = r:sub(1, 1) == "/" and r or (ROOT .. "/" .. r)
    refs = refs .. string.format(" --ref %q", abs)
    ref_meta[#ref_meta + 1] = { path = abs, sha256 = sha256_file(abs) }
  end
  local t0 = os.time()
  local cmd
  if os.getenv("ASSET_NANO_SH") then
    cmd = string.format("%q %q%s --size 1:1 --res %s --n 1 --out %q --prefix %q 2>&1",
      NANO, prompt, refs, res, outdir .. "/nano", name)
  else
    -- apimart.lua 用 --prompt 传提示词（同 img_nano.sh 的 --ref/--size/--res/--n/--out/--prefix）
    local mspec = ""
    if args.model and args.model ~= "" then mspec = string.format(" --model %q", args.model) end
    cmd = string.format("luajit %q image --prompt %q%s%s --size 1:1 --res %s --n 1 --out %q --prefix %q 2>&1",
      APIMART, prompt, refs, mspec, res, outdir .. "/nano", name)
  end
  local p = io.popen(cmd)
  local out = p:read("*a") or ""
  p:close()
  -- img_nano.sh 把产物路径打印在最后（每行一个）
  local sheet
  for line in out:gmatch("[^\n]+") do
    if line:match("^/.*%.%a+$") and (line:match("%.png$") or line:match("%.jpg$") or line:match("%.jpeg$") or line:match("%.webp$")) then
      sheet = line
    end
  end
  if not sheet then
    fail("gen", "img_nano.sh 没产出图：" .. out:sub(-400), 3)
  end
  local gen_sec = os.time() - t0

  -- 2) 切片（tests/slice.lua 自己会跑素材门禁）
  local sp = io.popen(string.format("luajit tests/slice.lua %q --cols %d --rows %d --cell %s --out %q --name %q 2>&1",
    sheet, cols, rows, cell, outdir, name))
  local sout = sp:read("*a") or ""
  sp:close()
  local slice_ok = sout:find("SLICE OK", 1, true) ~= nil
  local gate_ok = sout:find("SLICE CHECK PASS", 1, true) ~= nil

  -- 3) meta.json（可回源：提示词/参考图 md5/模型/参数/成品 md5）
  local meta = {
    name = name,
    prompt = prompt,
    model = args.model or DEFAULT_MODEL,
    resolution = res,
    size = "1:1",
    refs = ref_meta,
    gen_sec = gen_sec,
    sheet = { path = sheet, bytes = file_size(sheet), sha256 = sha256_file(sheet) },
    slice = { cols = cols, rows = rows, cell = cell, ok = slice_ok, gate_ok = gate_ok },
    created_at = os.time(),
  }
  write_file(outdir .. "/meta.json", json.encode(meta))

  if not slice_ok then fail("slice", sout:sub(-600), 4) end
  print("ASSET " .. json.encode({ ok = gate_ok, step = (gate_ok and "done" or "gate"),
    name = name, dir = outdir, sheet = sheet, gen_sec = gen_sec, meta = outdir .. "/meta.json" }))
  os.exit(gate_ok and 0 or 1)
end


-- install <srcdir> [--dest DIR] [--name N]
--   把切片成品（帧 + manifest.json）装进游戏目录 godot/assets/<…>，并落一份 meta.json。
--   为什么要有这一步：切片产物先落 out/（被 gitignore），手工 cp + 手写 meta 我干过两次都漏字段；
--   装进 godot/assets/ 才有「成品入库、源表不入库」的规矩（design.md §12.7）。
--   装完**立刻对目标目录跑素材门禁**（装坏/装漏当场红）。
local function cmd_install(srcdir, dest, name, o)
  if not srcdir then fail("usage", "需要 install <srcdir>", 2) end
  local abs = srcdir:sub(1, 1) == "/" and srcdir or (ROOT .. "/" .. srcdir)
  local man = read_json(abs .. "/manifest.json")
  if not man then fail("install", "源目录没有 manifest.json: " .. abs, 4) end
  if not name then name = man.name end
  -- 目标目录必须显式给：manifest 里的 name 是「动作名」（knight / knight_atk），
  -- 目录名是「角色+动作+帧数」（knight_walk16 / knight_attack16），两者不是一回事，猜必错。
  if dest == nil or dest == "" then
    fail("usage", "install 需要 --dest DIR（如 godot/assets/knight_attack16）", 2)
  end
  if dest:sub(1, 1) ~= "/" then dest = ROOT .. "/" .. dest end

  os.execute(string.format("mkdir -p %q", dest))
  local n = 0
  for _, fr in ipairs(man.frames or {}) do
    local src = abs .. "/" .. fr.file
    if not file_size(src) then fail("install", "缺帧: " .. src, 4) end
    os.execute(string.format("cp -f %q %q", src, dest .. "/" .. fr.file))
    n = n + 1
  end
  os.execute(string.format("cp -f %q %q", abs .. "/manifest.json", dest .. "/manifest.json"))
  -- manifest 里的 sheet 路径指向 out/（源表不入库）；留着当回源指针
  local srcmeta = read_json(abs .. "/meta.json") or {}
  local sheet = srcmeta.sheet or {}
  local sp = sheet.path or man.sheet or ""
  local meta = {
    name = man.name or name,
    prompt = srcmeta.prompt,
    model = srcmeta.model,
    resolution = srcmeta.resolution,
    size = srcmeta.size,
    refs = srcmeta.refs or {},
    created_at = srcmeta.created_at or os.time(),
    installed_from = abs,
    sheet = { path = sp, bytes = (sp ~= "" and file_size(sp)) or sheet.bytes,
              sha256 = (sp ~= "" and sha256_file(sp)) or sheet.sha256,
              note = "源表不入库（out/ 已 gitignore）；游戏只读帧 + manifest.json" },
    slice = { cols = (man.grid or {})[1], rows = (man.grid or {})[2],
              cell = man.cell and string.format("%dx%d", man.cell[1], man.cell[2]) or "",
              scale = man.scale, bg = man.bg_thresh, pad = man.bottom_pad },
    wired_into_game = false,
  }
  write_file(dest .. "/meta.json", json.encode(meta))

  local pass, out = cmd_check(dest)
  meta.gate = { cmd = "luajit tests/slice.lua --check " .. dest,
               result = (out:match("SLICE CHECK PASS[^\n]*") or out:sub(-300)) }
  write_file(dest .. "/meta.json", json.encode(meta))
  if not pass then fail("gate", out:sub(-400), 1) end
  print("ASSET " .. json.encode({ ok = true, step = "install", name = meta.name, dir = dest,
    frames = n, gate = meta.gate.result, meta = dest .. "/meta.json" }))
  os.exit(0)
end

-- ---- 参数解析（--flag value / 位置参数）----
local mode = nil
local pos = {}
local args = { ref = {} }
local i = 1
while i <= #arg do
  local a = arg[i]
  if a:sub(1, 2) == "--" then
    local k = a:sub(3)
    if k == "ref" then i = i + 1; args.ref[#args.ref + 1] = arg[i]
    elseif k == "name" then i = i + 1; args.name = arg[i]
    elseif k == "prompt" then i = i + 1; args.prompt = arg[i]
    elseif k == "out" then i = i + 1; args.out = arg[i]
    elseif k == "res" then i = i + 1; args.res = arg[i]
    elseif k == "model" then i = i + 1; args.model = arg[i]
    elseif k == "cols" then i = i + 1; args.cols = arg[i]
    elseif k == "rows" then i = i + 1; args.rows = arg[i]
    elseif k == "cell" then i = i + 1; args.cell = arg[i]
    elseif k == "dest" then i = i + 1; args.dest = arg[i]
    else io.stderr:write("asset.lua: 未知参数 " .. a .. "\n"); os.exit(2) end
  elseif mode == nil then mode = a
  else pos[#pos + 1] = a
  end
  i = i + 1
end

if mode == "gen" then cmd_gen(args)
elseif mode == "install" then cmd_install(pos[1], args.dest, args.name, args)
elseif mode == "check" then
  local dir = pos[1]
  if not dir then io.stderr:write("asset.lua: check <dir>\n"); os.exit(2) end
  local pass, out = cmd_check(dir)
  io.write(out)
  os.exit(pass and 0 or 1)
elseif mode == "meta" then
  local dir = pos[1]
  if not dir then io.stderr:write("asset.lua: meta <dir>\n"); os.exit(2) end
  local m = read_json(dir .. "/meta.json")
  if not m then io.stderr:write("asset.lua: 没有 " .. dir .. "/meta.json\n"); os.exit(3) end
  print(json.encode(m))
else
  io.stderr:write("asset.lua: 用法 gen --name X --prompt \"…\" [--ref png]… | install <srcdir> [--dest DIR] | check <dir> | meta <dir>\n")
  os.exit(2)
end

-- iso_game —— lite 工具：一条命令拿到设计文档 §4.3 的三元组（M5）
-- 全部走 luajit 直调（不用 sh 包装）：tests/gate.lua、sim/run.lua、tests/play.lua、
-- tests/selftest.lua、tests/movie.lua。luajit 是全局命令，cwd 必须落在仓库根里有这两个子树。
-- 返回 JSON（ok/failed_gate/exit_code/run_id/state/shots/summary/note/log_tail），大载荷只给路径。
local M = {}

M.schema = {
  description = "AI agent 友好的游戏门禁工具（design.md §4.3 三元组）：action=gate(默认) 跑八层门禁并返回 {ok,failed_gate,exit_code,run_id,state,shots,summary,note,log_tail}；"
    .. "sim=只跑 L0 纯 Lua Sim（毫秒级）；selftest=6 个坏输入夹具自证；play=落 trace/plan 给 Godot 投影；"
    .. "shot=单帧截图（返回 png 路径）；diff=两张图对比（mean/peak/changed_frac/ssim/phash/roi）；movie=逐帧录像+缩略图网格。"
    .. "caps=Godot 能力探针（27 项真跑：shader/2D 光照遮挡/相机/音频总线/物理/寻路/GUI/i18n…，返回 {pass,fail,na,results}）；"
    .. "asset=素材链一条命令（出 4x4 表→切片→素材门禁→meta.json，参数 prompt/name/refs/res）；"
    .. "slice=只切片一张精灵表 + 素材门禁（参数 sheet/cols/rows/cell/name/out）；"
    .. "assetcheck=素材门禁（参数 dir）；"
    .. "script 用 §4.1 词表：right:N/wait:N/goto:X,Y/pick/ult/whirl/state:P/shot:P/quit。",
  parameters = {
    type = "object",
    properties = {
      action = { type = "string", enum = { "gate", "sim", "selftest", "play", "shot", "diff", "movie", "caps", "asset", "slice", "assetcheck" }, description = "默认 gate" },
      sheet = { type = "string", description = "slice：精灵表 png（绝对路径或相对仓库根）" },
      prompt = { type = "string", description = "asset：4x4 角色表的重绘提示词" },
      refs = { type = "array", items = { type = "string" }, description = "asset：参考图路径（--ref，锁形象要传）" },
      res = { type = "string", description = "asset：分辨率 1K（默认，够用）/4K" },
      dir = { type = "string", description = "assetcheck：素材目录" },
      cols = { type = "number", description = "slice：列数（默认 4）" },
      rows = { type = "number", description = "slice：行数（默认 4）" },
      cell = { type = "string", description = "slice：每格尺寸，如 96x160" },
      a = { type = "string", description = "diff：第一张图路径" },
      b = { type = "string", description = "diff：第二张图路径" },
      script = { type = "string", description = "输入脚本，如 \"right:60;pick;wait:60;ult;wait:80\"（默认 wait:60）" },
      name = { type = "string", description = "gate：golden 名（省略=按脚本哈希）" },
      layers = { type = "string", description = "gate：只跑某几层，如 \"sim,replay,state\"" },
      bad = { type = "string", description = "gate：坏输入夹具（判别器自证用）swallow_log|freeze|coord|sprites|short_frames|hash" },
      bless = { type = "boolean", description = "gate：把本次画面写成 golden" },
      strict = { type = "boolean", description = "gate：visual 层用逐字节（默认 SSIM 容差）" },
      out = { type = "string", description = "产物根目录（默认 <cwd>/out）" },
    },
  },
}

local function q(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

local function run(cmd, cwd)
  local p = io.popen("cd " .. q(cwd) .. " && " .. cmd .. " 2>&1; echo \"\\n__RC__$?\"", "r")
  local out = p:read("*a") or ""
  p:close()
  local rc = tonumber(out:match("__RC__(%d+)%s*$")) or 1
  out = out:gsub("\n__RC__%d+%s*$", "")
  return rc, out
end

function M.run(args, env)
  args = args or {}
  local cwd = (env and env.cwd) or os.getenv("PWD") or "."
  local action = args.action or "gate"
  local script = args.script or "wait:60"
  local outdir = args.out or (cwd .. "/out")

  if action == "sim" then
    local rc, out = run(string.format("luajit sim/run.lua --script %s --json --replay --out %s", q(script), q(outdir)), cwd)
    if rc ~= 0 then return string.format('{"ok":false,"failed_gate":"sim","exit_code":%d,"log_tail":%s}', rc, q(out)) end
    return out
  end

  if action == "caps" then
    local rc, out = run("luajit tests/caps.lua --json", cwd)
    local js = out:match("(CAPS %b{})")
    if not js then
      return string.format('{"ok":false,"failed_gate":"caps","exit_code":%d,"log_tail":%s}', rc, q(out:sub(-1500)))
    end
    return (js:gsub("^CAPS ", "", 1))
  end

  if action == "selftest" then
    local rc, out = run("luajit tests/selftest.lua", cwd)
    return string.format('{"ok":%s,"exit_code":%d,"report":%s}',
      rc == 0 and "true" or "false", rc, q(out))
  end

  if action == "play" then
    local rc, out = run(string.format("luajit tests/play.lua %s %s a", q(script), q(outdir .. "/play")), cwd)
    return string.format('{"ok":%s,"exit_code":%d,"out":%s,"log_tail":%s}',
      rc == 0 and "true" or "false", rc, q(outdir .. "/play"), q(out:sub(-2000)))
  end

  if action == "movie" then
    local rc, out = run(string.format("luajit tests/movie.lua %s %s 12", q(script), q(outdir .. "/movie")), cwd)
    return string.format('{"ok":%s,"exit_code":%d,"out":%s,"log_tail":%s}',
      rc == 0 and "true" or "false", rc, q(outdir .. "/movie"), q(out:sub(-2000)))
  end

  -- shot：单帧截图（L0 跑一遍 → Godot 投影到最后一 tick → 一张 png）
  -- 注意：plan 的 shot 步骤来自脚本里的 `shot:<file>` 命令，所以这里要追加一条。
  if action == "shot" then
    local d = outdir .. "/shot"
    local s = script .. ";shot:a.png"
    local rc, out = run(string.format("luajit tests/play.lua %s %s a", q(s), q(d)), cwd)
    local png = d .. "/a.png"
    local ok = rc == 0
    return string.format('{"ok":%s,"exit_code":%d,"shot":%s,"log_tail":%s}',
      ok and "true" or "false", rc, q(png), q(out:sub(-1500)))
  end

  -- diff：两张图（或两个 state.json）对比 → pixdiff 的 mean/peak/changed_frac/ssim/phash/roi
  if action == "diff" then
    local a = args.a or args.a_path or ""
    local b = args.b or args.b_path or ""
    if a == "" or b == "" then
      return '{"ok":false,"failed_gate":"diff","note":"diff 需要 a 与 b 两个文件路径"}'
    end
    local cmd = string.format('A=%s B=%s GODOT=${ISO_GODOT:-$HOME/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64} %s --headless --path godot --script res://tests/pixdiff.lua',
      q(a), q(b), q(os.getenv("ISO_GODOT") or os.getenv("HOME") .. "/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64"))
    local rc, out = run(cmd, cwd)
    local js = out:match("PIXDIFF ([^\n]+)")
    if not js then
      return string.format('{"ok":false,"failed_gate":"diff","exit_code":%d,"log_tail":%s}', rc, q(out:sub(-1500)))
    end
    return '{"ok":true,"exit_code":0,"diff":' .. js .. '}'
  end

  -- asset：素材链一条命令（出 4x4 表 → 切片 → 素材门禁 → meta.json）
  if action == "asset" then
    local nm = args.name or "sprite"
    local parts = { "luajit tests/asset.lua gen", "--name", q(nm) }
    if args.prompt and args.prompt ~= "" then parts[#parts + 1] = "--prompt " .. q(args.prompt) end
    for _, r in ipairs(args.refs or {}) do parts[#parts + 1] = "--ref " .. q(r) end
    parts[#parts + 1] = "--res " .. q(args.res or "1K")
    if args.out and args.out ~= "" then parts[#parts + 1] = "--out " .. q(args.out) end
    local rc, out = run(table.concat(parts, " "), cwd)
    local line = out:match("ASSET (%b{})")
    if not line then
      return string.format('{"ok":false,"failed_gate":"asset","exit_code":%d,"log_tail":%s}', rc, q(out:sub(-2000)))
    end
    return line
  end

  -- slice：只切一张精灵表 + 素材门禁
  if action == "slice" then
    if not args.sheet or args.sheet == "" then
      return '{"ok":false,"failed_gate":"slice","note":"slice 需要 sheet（精灵表 png）"}'
    end
    local parts = { "luajit tests/slice.lua", q(args.sheet) }
    parts[#parts + 1] = "--cols " .. tostring(args.cols or 4)
    parts[#parts + 1] = "--rows " .. tostring(args.rows or 4)
    if args.cell and args.cell ~= "" then parts[#parts + 1] = "--cell " .. q(args.cell) end
    if args.name and args.name ~= "" then parts[#parts + 1] = "--name " .. q(args.name) end
    if args.out and args.out ~= "" then parts[#parts + 1] = "--out " .. q(args.out) end
    local rc, out = run(table.concat(parts, " "), cwd)
    local okline = out:match("(SLICE OK[^\n]*)") or ""
    local gateline = out:match("(SLICE CHECK PASS[^\n]*)") or ""
    return string.format('{"ok":%s,"exit_code":%d,"slice":%s,"gate":%s,"note":%s}',
      (rc == 0 and gateline ~= "") and "true" or "false", rc, q(okline), q(gateline), q(out:sub(-1200)))
  end

  -- assetcheck：素材门禁
  if action == "assetcheck" then
    local d = args.dir or args.out or ""
    if d == "" then return '{"ok":false,"failed_gate":"assetcheck","note":"assetcheck 需要 dir"}'; end
    local rc, out = run(string.format("luajit tests/asset.lua check %s", q(d)), cwd)
    return string.format('{"ok":%s,"exit_code":%d,"report":%s}',
      rc == 0 and "true" or "false", rc, q(out))
  end

  -- gate
  local parts = { "luajit tests/gate.lua", "--script", q(script) }
  if args.name and args.name ~= "" then parts[#parts + 1] = "--name " .. q(args.name) end
  if args.layers and args.layers ~= "" then parts[#parts + 1] = "--layers " .. q(args.layers) end
  if args.bad and args.bad ~= "" then parts[#parts + 1] = "--bad " .. q(args.bad) end
  if args.bless then parts[#parts + 1] = "--bless" end
  if args.strict then parts[#parts + 1] = "--strict" end
  if args.out and args.out ~= "" then parts[#parts + 1] = "--out " .. q(args.out) end
  local rc, out = run(table.concat(parts, " "), cwd)
  local line = out:match("({.*})")
  if not line then
    return string.format('{"ok":false,"failed_gate":"crash","exit_code":%d,"log_tail":%s}', rc, q(out:sub(-2000)))
  end
  return line
end

return M

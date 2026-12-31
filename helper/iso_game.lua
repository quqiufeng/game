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
    .. "script 用 §4.1 词表：right:N/wait:N/goto:X,Y/pick/ult/whirl/state:P/shot:P/quit。",
  parameters = {
    type = "object",
    properties = {
      action = { type = "string", enum = { "gate", "scenario", "sim", "selftest", "play", "shot", "diff", "movie", "caps", "doctor" }, description = "默认 gate。scenario=按 scenarios/*.json 跑（带 expect 断言 + 归因 hint/next，退出码 19=expect 失败）；doctor=环境自检一次看全（godot 版本/DISPLAY/golden 数/场景数/最近 run）" },
      a = { type = "string", description = "diff：第一张图路径" },
      b = { type = "string", description = "diff：第二张图路径" },
      script = { type = "string", description = "输入脚本，如 \"right:60;pick;wait:60;ult;wait:80\"（默认 wait:60）" },
      name = { type = "string", description = "gate：golden 名（省略=按脚本哈希）；scenario：场景名（省略=列清单；给 all = 跑全部场景回一张表 {passed,failed,results[]}）" },
      layers = { type = "string", description = "gate：只跑某几层，如 \"sim,replay,state\"" },
      bad = { type = "string", description = "gate：坏输入夹具（判别器自证用）swallow_log|freeze|coord|sprites|short_frames|hash" },
      bless = { type = "boolean", description = "gate：把本次画面写成 golden" },
      strict = { type = "boolean", description = "gate：visual 层用逐字节（默认 SSIM 容差）" },
      verbose = { type = "boolean", description = "scenario：带上 log_tail（默认只回短 brief，省上下文）" },
      movie = { type = "boolean", description = "scenario：顺带录一段逐帧录像+缩略图，返回 out.movie={ok,dir,thumbs,frames}（不进判据，给人/agent 看动效）" },
      movie_n = { type = "number", description = "scenario+movie：缩略图抽几帧，默认 12" },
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

  -- scenario：声明式用例（scenarios/*.json：script + expect + golden）
  -- 返回 brief（短）+ owner/file/hint/next（归因与下一步），log_tail 只在 verbose 时给。
  if action == "scenario" then
    local parts = { "luajit tests/agent.lua" }
    if args.name == "all" then
      parts[#parts + 1] = "--all"
    elseif args.name and args.name ~= "" then
      parts[#parts + 1] = "--scenario " .. q(args.name)
      if args.script and args.script ~= "" then parts[#parts + 1] = "--script " .. q(args.script) end
    elseif args.script and args.script ~= "" then
      parts[#parts + 1] = "--script " .. q(args.script)
    else
      parts[#parts + 1] = "--list"
    end
    if args.layers and args.layers ~= "" then parts[#parts + 1] = "--layers " .. q(args.layers) end
    if args.bless then parts[#parts + 1] = "--bless" end
    if args.strict then parts[#parts + 1] = "--strict" end
    if args.verbose then parts[#parts + 1] = "--verbose" end
    if args.movie then
      parts[#parts + 1] = "--movie"
      if args.movie_n then parts[#parts + 1] = tostring(args.movie_n) end
    end
    if args.out and args.out ~= "" then parts[#parts + 1] = "--out " .. q(args.out) end
    local rc, out = run(table.concat(parts, " "), cwd)
    local line = out:match("({.*})")
    if not line then
      return string.format('{"ok":false,"failed_gate":"tooling","exit_code":%d,"log_tail":%s}', rc, q(out:sub(-1500)))
    end
    return line
  end

  -- doctor：环境自检一次看全
  if action == "doctor" then
    local rc, out = run("luajit tests/agent.lua --doctor", cwd)
    local line = out:match("({.*})")
    if not line then
      return string.format('{"ok":false,"failed_gate":"tooling","exit_code":%d,"log_tail":%s}', rc, q(out:sub(-1000)))
    end
    return line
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
    local cmd = string.format('A=%s B=%s GODOT=${ISO_GODOT:-$HOME/godot/Godot_v4.8-stable_linux.x86_64} %s --headless --path godot --script res://tests/pixdiff.gd',
      q(a), q(b), q(os.getenv("ISO_GODOT") or (os.getenv("HOME") .. "/godot/Godot_v4.8-stable_linux.x86_64")))
    local rc, out = run(cmd, cwd)
    local js = out:match("PIXDIFF ([^\n]+)")
    if not js then
      return string.format('{"ok":false,"failed_gate":"diff","exit_code":%d,"log_tail":%s}', rc, q(out:sub(-1500)))
    end
    return '{"ok":true,"exit_code":0,"diff":' .. js .. '}'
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

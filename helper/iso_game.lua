-- iso_game —— lite 工具：一条命令拿到设计文档 §4.3 的三元组（M5）
-- 包的是 bin/gate.sh（八层门禁）、bin/sim.sh、bin/movie.sh、tests/selftest.sh。
-- 返回 JSON（ok/failed_gate/exit_code/run_id/state/shots/summary/note/log_tail），大载荷只给路径。
local M = {}

M.schema = {
  description = "AI agent 友好的游戏门禁工具（design.md §4.3 三元组）：action=gate(默认) 跑八层门禁并返回 {ok,failed_gate,exit_code,run_id,state,shots,summary,note,log_tail}；"
    .. "sim=只跑 L0 纯 Lua Sim（毫秒级）；selftest=6 个坏输入夹具自证；play=落 trace/plan 给 Godot 投影；movie=逐帧录像+缩略图网格。"
    .. "script 用 §4.1 词表：right:N/wait:N/goto:X,Y/pick/ult/whirl/state:P/shot:P/quit。",
  parameters = {
    type = "object",
    properties = {
      action = { type = "string", enum = { "gate", "sim", "selftest", "play", "movie" }, description = "默认 gate" },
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

  if action == "selftest" then
    local rc, out = run("tests/selftest.sh", cwd)
    return string.format('{"ok":%s,"exit_code":%d,"report":%s}',
      rc == 0 and "true" or "false", rc, q(out))
  end

  if action == "play" then
    local rc, out = run(string.format("bin/play.sh %s %s a", q(script), q(outdir .. "/play")), cwd)
    return string.format('{"ok":%s,"exit_code":%d,"out":%s,"log_tail":%s}',
      rc == 0 and "true" or "false", rc, q(outdir .. "/play"), q(out:sub(-2000)))
  end

  if action == "movie" then
    local rc, out = run(string.format("bin/movie.sh %s %s 12", q(script), q(outdir .. "/movie")), cwd)
    return string.format('{"ok":%s,"exit_code":%d,"out":%s,"log_tail":%s}',
      rc == 0 and "true" or "false", rc, q(outdir .. "/movie"), q(out:sub(-2000)))
  end

  -- gate
  local parts = { "bin/gate.sh", "--script", q(script) }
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

-- tests/editor.lua —— 编辑器 agent 入口（LuaJIT 直调，不用 sh 包装）
--   luajit tests/editor.lua "open:res://main.tscn;tree;get::position;set::position=vec2:11,22;save:res://out_x.tscn"
--   选项：--out DIR（默认 out/ed） / --json（只输出那一行 JSON）
-- 退出码：0 全 op ok / 1 有 op 失败 / 2 用法错 / 124 godot 超时
--
-- 做的是什么：用 `godot --headless --path godot --editor --script res://tests/editor_agent.lua`
-- 起一个「无界面的编辑器」，editor_agent.lua（--@tool + --@base SceneTree）在编辑器进程里当主循环，
-- 通过 EditorInterface 模拟人去操作编辑器（开场景 / 看节点树 / 读属性 / 改属性 / 加删节点 / 存盘）。
local ROOT = io.popen("pwd"):read("*l")
package.path = ROOT .. "/sim/game/?.lua;" .. package.path
local json = require("json")
local GODOT = os.getenv("ISO_GODOT") or (os.getenv("HOME") .. "/iso_gen/godot/godot-4.8-stable/bin/godot.linuxbsd.editor.x86_64")

local ops, outdir, json_mode = nil, ROOT .. "/out/ed", false
local i = 1
while i <= #arg do
  local a = arg[i]
  if a == "--out" then i = i + 1; outdir = arg[i]
  elseif a == "--json" then json_mode = true
  elseif ops == nil then ops = a
  else io.stderr:write("editor.lua: 多余参数 " .. tostring(a) .. "\n"); os.exit(2)
  end
  i = i + 1
end
if ops == nil or ops == "" then
  io.stderr:write("editor.lua: 需要 ops 串（例 \"open:res://main.tscn;tree\"）\n")
  os.exit(2)
end

os.execute(string.format("mkdir -p %q", outdir))
local out_json = outdir .. "/result.json"

local cmd = string.format(
  "ED_OPS=%q ED_OUT=%q timeout 180 %q --headless --path %q --editor --script res://tests/editor_agent.lua 2>&1",
  ops, out_json, GODOT, ROOT .. "/godot")
local p = io.popen(cmd, "r")
local out = p:read("*a") or ""
p:close()

local line = out:match("ED (%b{})")
if not line then
  io.stderr:write("editor: godot 没吐出 ED 行\n" .. out:sub(-2000) .. "\n")
  os.exit(1)
end

if json_mode then
  print(line)
else
  local payload = json.decode(line)
  for _, r in ipairs(payload.results or {}) do
    local tag = r.ok and "OK  " or "FAIL"
    local detail
    if r.tree then
      detail = table.concat(r.tree, " | ")
    elseif r.value ~= nil then
      detail = tostring(r.prop) .. " = " .. tostring(type(r.value) == "table" and "table" or tostring(r.value))
    elseif r.error then
      detail = tostring(r.error)
    elseif r.name then
      detail = tostring(r.class or "") .. " " .. tostring(r.name)
    elseif r.to then
      detail = "saved to " .. tostring(r.to)
    elseif r.selected ~= nil then
      detail = "selected = " .. (type(r.selected) == "table" and table.concat(r.selected, ",") or tostring(r.selected))
    elseif r.inspecting then
      detail = "inspecting " .. tostring(r.inspecting)
    elseif r.path then
      detail = tostring(r.path) .. (r.size and (" (" .. tostring(r.size) .. ")") or "")
    elseif r.action ~= nil then
      detail = (r.did and "did " or "nothing to do") .. " action=" .. tostring(r.action)
    else
      detail = tostring(r.root or "")
    end
    io.write(string.format("%s %s  %s\n", tag, tostring(r.op), detail))
  end
  io.write(string.format("EDITOR %s pass=%d fail=%d ops=%d\n",
    (payload.ok and payload.ok == true) and "PASS" or "FAIL",
    payload.pass or 0, payload.fail or 0, payload.ops or 0))
end

if not (line:match('"ok":true')) then os.exit(1) end
os.exit(0)

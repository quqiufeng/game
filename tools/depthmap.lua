-- tools/depthmap.lua —— 单图 → 深度图（路线① 2.5D 视差的第一步）
--
--   luajit tools/depthmap.lua <a.png|dir> --out out/depth_<name> [--model hf-repo]
--
-- 一条命令一行 JSON：DEPTHMAP {"ok":true,"n":N,"out_dir":…,"files":[…]}
-- 推理走 /data/venv/bin/python（torch + transformers 跑 Depth Anything V2 Small），
-- 其余（像素位移 / 视差 shader / 门禁）仍走 native/*.c + LuaJIT FFI。
-- 本机 venv：/data/venv（torch 2.6+cu126, CUDA 可用，GPU = RTX 3080 20G）

local ROOT = io.popen("pwd"):read("*l")
local PY = os.getenv("DEPTH_PY") or "/data/venv/bin/python"
local MODEL = "depth-anything/Depth-Anything-V2-Small-hf"

local src, out
local argv = { ... }
local i = 1
while i <= #argv do
  local a = argv[i]
  if a == "--out" then out = argv[i + 1]; i = i + 2
  elseif a == "--model" then MODEL = argv[i + 1]; i = i + 2
  else src = a; i = i + 1 end
end
local function die(msg, code)
  print("DEPTHMAP " .. string.format('{"ok":false,"error":%q}', tostring(msg)))
  os.exit(code or 2)
end
if not src or not out then die("用法: luajit tools/depthmap.lua <a.png|dir> --out DIR", 2) end
local function abs(p) if p:sub(1, 1) == "/" then return p end return ROOT .. "/" .. p end
src, out = abs(src), abs(out)
os.execute("mkdir -p " .. string.format("%q", out))

local cmd = string.format("%q %q %q %q %q 2>&1",
  PY, ROOT .. "/tools/depth_infer.py", src, out, MODEL)
local p = io.popen(cmd)
local txt = p:read("*a") or ""
p:close()
local line = txt:match("DEPTH_INFER (%b{})")
if not line then
  die("推理失败: " .. (txt:match("[^\n]*$") or "?"), 3)
end
local n = tonumber(line:match('"n"%s*:%s*(%d+)')) or 0
print(string.format('DEPTHMAP {"ok":true,"n":%d,"out_dir":%q,"model":%q}', n, out, MODEL))

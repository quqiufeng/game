-- tests/worldgen.lua —— 世界模型出图：world.json 里的 `gen` 描述 → 图片模型出图 → 直接渲染
-- 用法：luajit tests/worldgen.lua [--world world/gen_world.json] [--out out] [--no-render]
-- 一条命令：读 world.json → 找出所有带 `gen` 的素材（background / sprites 的 gen）
--           → 缺图才调图片模型（tools/apimart.lua image，默认 nano-banana-3-ext 0.12 credits/张）
--           → 落进 godot/assets/<name>/gen.png + gen_meta.json（溯源：prompt/model/md5）
--           → 再调 tests/world.lua 渲染出 png。
-- 缓存：图在且 prompt/model/res/size 没变 → 不出图（不花 credits）；改了 prompt 才重出。
-- 输出：一行 JSON {ok, generated:[…], cached:[…], world_sha, shot, exit_code}
-- 退出码：0 全绿 / 1 出图失败 / 2 用法错 / 18 画面不一致（world.lua 给的）。
local ROOT = (arg[0] or "tests/worldgen.lua"):match("^(.*)tests/worldgen%.lua$") or ""
ROOT = ROOT:gsub("/$", "")
if ROOT == "" or ROOT == "." then
  local p = io.popen("pwd"); ROOT = (p:read("*l") or "."):gsub("%s+$", ""); p:close()
end
package.path = ROOT .. "/sim/game/?.lua;" .. package.path
local json = require("json")
local sha = require("sha256")

local o = { world = ROOT .. "/world/gen_world.json", out = ROOT .. "/out", render = true }
do
  local i = 1
  while i <= #arg do
    local a = arg[i]
    if a == "--world" then i = i + 1; o.world = arg[i] or o.world
    elseif a == "--out" then i = i + 1; o.out = arg[i] or o.out
    elseif a == "--no-render" then o.render = false end
    i = i + 1
  end
end
if o.world:sub(1, 1) ~= "/" then o.world = ROOT .. "/" .. o.world end

local function slurp(p)
  local f = io.open(p, "rb"); if not f then return nil end
  local s = f:read("*a"); f:close(); return s
end
local function emit(t, rc)
  print(json.encode(t))
  os.exit(rc)
end
local function shell(cmd)
  local p = io.popen(cmd .. " 2>&1; echo __RC=$?", "r")
  local out = p:read("*a") or ""
  p:close()
  return tonumber(out:match("__RC=(%-?%d+)%s*$")) or 99, out
end

local wraw = slurp(o.world)
if not wraw then emit({ ok = false, step = "read", error = "读不了 " .. o.world, exit_code = 2 }, 2) end
local okj, W = pcall(json.decode, wraw)
if not okj or type(W) ~= "table" then emit({ ok = false, step = "parse", error = "world.json 非法", exit_code = 2 }, 2) end

-- 收集所有带 gen 的素材条目：{kind="background"|"sprite", entry}
local jobs = {}
local function collect(kind, e, id)
  if type(e) == "table" and type(e.gen) == "table" and e.gen.prompt then
    local g = e.gen
    -- 名字必须和 world.lua 查找素材的键一致：background 用 e.name，sprite 用 e.asset
    local name = g.name or e.asset or e.name or ("gen_" .. tostring(id or "x"))
    jobs[#jobs + 1] = { kind = kind, id = id or name, name = name, gen = g,
      file = g.file or "gen.png" }
  end
end
collect("background", W.background, "background")
for i = 1, #(W.sprites or {}) do collect("sprite", W.sprites[i], W.sprites[i].id or i) end

-- ---------- 出图引擎：本地 img_hires（免费） / apimart API（付费） ----------
-- 本地：/opt/static_comfyui/cpp/sd/build/img_hires（Z-Image + stable-diffusion.cpp，RTX 3080 上
-- 640x360 8 步约 15s）。**必须给 GGML_BACKEND_PATH / LD_LIBRARY_PATH**，否则 ggml 动态后端找不到
-- CUDA 插件 → "No devices found!" + "failed to initialize diffusion backend"（实测）。
local LOCAL = {
  bin  = os.getenv("LOCAL_IMG_BIN")  or "/opt/static_comfyui/cpp/sd/build/img_hires",
  dir  = os.getenv("LOCAL_IMG_DIR")  or "/opt/static_comfyui/cpp/sd",
  lib  = os.getenv("LOCAL_SD_LIB")   or "/opt/sd/build-dl/bin",
  diff = os.getenv("LOCAL_DIFFUSION") or "/data/models/image/z_image_turbo-Q8_K_M.gguf",
  llm  = os.getenv("LOCAL_LLM")       or "/data/models/image/Qwen3-4B-Instruct-2507-Q4_K_M.gguf",
  vae  = os.getenv("LOCAL_VAE")       or "/data/models/image/ae.safetensors",
}
local function local_available()
  local f = io.open(LOCAL.bin, "rb")
  if not f then return false end
  f:close()
  local g = io.open(LOCAL.diff, "rb")
  if not g then return false end
  g:close()
  return true
end
local LOCAL_OK = local_available()

local function gen_local(j, dest_stem, w, h)
  local steps = tonumber(j.gen.steps) or 8
  local cmd = string.format(
    "cd %q && GGML_BACKEND_PATH=%q LD_LIBRARY_PATH=%q %q --no-quality-prefix --diffusion-model %q --llm %q --vae %q %q %q %d %d --steps %d --cfg %s -s %d",
    LOCAL.dir, LOCAL.lib .. "/libggml-cuda.so", LOCAL.lib .. ":" .. LOCAL.dir .. "/build",
    LOCAL.bin, LOCAL.diff, LOCAL.llm, LOCAL.vae,
    -- --no-quality-prefix 必给：img_hires 默认会把 "masterpiece,…,professional portrait,medium shot,
    -- realistic skin texture" 拼到提示词前面（img_hires.cpp:562），画风景/战场会出一张大脸（实测过）。
    tostring(j.gen.prompt), dest_stem .. ".png", w, h, steps,
    tostring(j.gen.cfg or 1.0), math.floor(tonumber(j.gen.seed) or 42))
  local rc, out = shell(cmd)
  if rc ~= 0 then return nil, out end
  local f = io.open(dest_stem .. ".png", "rb")
  if not f then return nil, out end
  f:close()
  return dest_stem .. ".png"
end

local generated, cached = {}, {}
for _, j in ipairs(jobs) do
  local dir = ROOT .. "/godot/assets/" .. j.name
  local meta_path = dir .. "/gen_meta.json"
  local engine = j.gen.engine
  if engine ~= "api" and engine ~= "local" then
    engine = LOCAL_OK and "local" or "api"
  end
  local key = sha.sha256(string.format("%s|%s|%s|%s|%s|%s", engine, tostring(j.gen.prompt),
    tostring(j.gen.model or "nano-banana-3-ext"), tostring(j.gen.res or "1K"),
    tostring(j.gen.size or "1:1"), tostring(j.gen.refs and table.concat(j.gen.refs, ",") or "")))
  local prev = slurp(meta_path)
  local m = prev and select(2, pcall(json.decode, prev)) or nil
  -- 缓存：meta 的 key 没变（prompt/model/res/size/refs 都没动）且文件还在 → 不出图（不花 credits）
  local dest = dir .. "/" .. ((m and m.file) or j.file)
  local have = slurp(dest)
  if have and #have > 0 and m and m.key == key then
    cached[#cached + 1] = { name = j.name, file = dest, sha256 = sha.sha256(have) }
  else
    os.execute(string.format("mkdir -p %q", dir))
    local tmp = string.format("%s/worldgen_%s", o.out, j.name)
    os.execute(string.format("mkdir -p %q", tmp))
    local produced, out, rc
    if engine == "local" then
      -- 本地 img_hires：尺寸按 world.size（16:9）取，steps 少（8 步够出图，15s 一张）
      local sz = W.size or { 640, 360 }
      local gw = math.floor(tonumber(j.gen.width) or sz[1] or 640)
      local gh = math.floor(tonumber(j.gen.height) or sz[2] or 360)
      produced, out = gen_local(j, tmp .. "/" .. j.name, gw, gh)
      rc = produced and 0 or 1
    else
      rc, out = shell((function()
        local cmd = string.format(
          "cd %q && luajit %q image --prompt %q --model %q --res %q --size %q --n 1 --out %q --prefix %q",
          ROOT, ROOT .. "/tools/apimart.lua", tostring(j.gen.prompt),
          tostring(j.gen.model or "nano-banana-3-ext"), tostring(j.gen.res or "1K"),
          tostring(j.gen.size or "1:1"), tmp, j.name)
        if type(j.gen.refs) == "table" then
          for _, r in ipairs(j.gen.refs) do cmd = cmd .. string.format(" --ref %q", r) end
        end
        return cmd
      end)())
      -- apimart 打印一行一个文件路径；扩展名由模型给（nano-banana 实际吐的就是 .jpg）
      produced = out:match("(/[^\n]-%.png)") or out:match("(/[^\n]-%.jpg)") or out:match("(/[^\n]-%.jpeg)")
    end
    if rc ~= 0 or not produced then
      emit({ ok = false, step = "gen", name = j.name, engine = engine, error = tostring(out):sub(-600), exit_code = 1 }, 1)
    end
    -- **按真实扩展名存**：JPEG 存成 .png 会让 Godot 的 Image.load 按扩展名挑 loader → 加载失败
    -- （实测：1344x756 JPEG 存成 gen.png → world.lua 的 bg 计数 = 0，画面没有背景）。
    local ext = (produced:match("%.(%w+)$") or "png"):lower()
    if ext == "jpeg" then ext = "jpg" end
    local stem = j.file:gsub("%.%w+$", "")
    dest = dir .. "/" .. stem .. "." .. ext
    os.execute(string.format("cp -f %q %q", produced, dest))
    -- 同名的旧扩展名文件删掉（免得目录里既有 gen.png 又有 gen.jpg）
    for _, e in ipairs({ "png", "jpg", "jpeg" }) do
      if e ~= ext then os.remove(dir .. "/" .. stem .. "." .. e) end
    end
    local data = slurp(dest) or ""
    local meta = {
      name = j.name, prompt = j.gen.prompt, engine = engine,
      model = (engine == "local") and "z_image_turbo-Q8_K_M+Qwen3-4B" or (j.gen.model or "nano-banana-3-ext"),
      res = j.gen.res or "1K", size = j.gen.size or "1:1",
      refs = j.gen.refs or nil, key = key, file = stem .. "." .. ext,
      sha256 = sha.sha256(data), bytes = #data,
      generated_at = os.date("%Y-%m-%d %H:%M:%S"),
    }
    local mf = io.open(meta_path, "w")
    if mf then mf:write(json.encode(meta)); mf:close() end
    generated[#generated + 1] = { name = j.name, engine = engine, file = dest, sha256 = meta.sha256 }
  end
end

local res = {
  ok = true, world = o.world, generated = generated, cached = cached,
  gen_count = #jobs,
}

-- 渲染：世界模型里 gen 素材的名字/文件已定，直接跑 world.lua（它认 path/pattern，不关心怎么来的）
if o.render then
  local cmd = string.format("cd %q && luajit tests/world.lua --world %q --out %q",
    ROOT, o.world, o.out .. "/worldgen")
  local rc, out = shell(cmd)
  local line = out:match("{[^\n]*}")
  local wr = line and select(2, pcall(json.decode, line)) or nil
  res.render = wr and { ok = wr.ok, sha = wr.sha_a, identical = wr.identical, counts = wr.counts } or nil
  res.shot = wr and (o.out .. "/worldgen/world/a/a.png") or nil
  if rc ~= 0 or not (wr and wr.ok) then
    res.ok = false
    res.exit_code = rc ~= 0 and rc or 18
    res.note = out:sub(-500)
    emit(res, res.exit_code)
  end
end
res.exit_code = 0
emit(res, 0)

-- tools/apimart.lua —— apimart.ai API 客户端（LuaJIT FFI + libcurl，不依赖 curl/jq 命令）
--
-- 为什么：原来 tools/img_nano.sh 靠 curl + jq 拼字符串，出图/出视频/查任务/下结果各写一套；
-- 这里用 FFI 直接调 libcurl（libcurl.so.4），一个命令走完 提交 → 轮询 → 下载。
--
-- 用法（luajit 全局命令，入口在仓库根）：
--   luajit tools/apimart.lua balance                        # 查余额
--   luajit tools/apimart.lua task <task_id>                 # 查任务（原样打印 JSON）
--   luajit tools/apimart.lua get  <path>                    # 任意 GET  /v1<path>（如 /balance）
--   luajit tools/apimart.lua post <path> <json|@file>       # 任意 POST /v1<path>
--   luajit tools/apimart.lua image --prompt "…" [--model nano-banana-3-ext]
--        [--ref a.png …] [--size 1:1] [--res 1K|2K|4K] [--n 1] [--out DIR] [--prefix NAME]
--        → 提交 /v1/images/generations → 轮询 → 下载到 DIR → 打印文件路径
--   luajit tools/apimart.lua video --prompt "…" --model seedance-2.0-fast
--        [--image URL …] [--duration 4] [--aspect 1:1] [--vres 480p|720p|1080p] [--out DIR] [--prefix NAME]
--        → 提交 /v1/videos/generations → 轮询 → 下载 mp4
--
-- 密钥：环境变量 APIMART_API_KEY，或 ~/.env 里的 APIMART_API_KEY（自动读）。
-- 退出码：0 成功 / 1 请求或任务失败 / 2 用法/密钥错。

local ROOT = io.popen("pwd"):read("*l")
package.path = ROOT .. "/sim/game/?.lua;" .. package.path
local json = require("json")

local ffi = require("ffi")
local M = {}

-- ---------------- libcurl FFI ----------------
ffi.cdef[[
typedef void CURL;
typedef int CURLcode;
struct curl_slist { char *data; struct curl_slist *next; };
CURLcode curl_global_init(long flags);
CURL *curl_easy_init(void);
CURLcode curl_easy_setopt(CURL *handle, int option, ...);
CURLcode curl_easy_perform(CURL *handle);
void curl_easy_cleanup(CURL *handle);
struct curl_slist *curl_slist_append(struct curl_slist *list, const char *s);
void curl_slist_free_all(struct curl_slist *list);
]]
local curl_ok, curl = pcall(ffi.load, "libcurl.so.4")
if not curl_ok then
  curl = ffi.load("libcurl.so")
end
curl.curl_global_init(3)   -- CURL_GLOBAL_ALL

local OPT = {
  URL = 10002, WRITEFUNCTION = 20011, WRITEDATA = 10001,
  POSTFIELDS = 10015, POSTFIELDSIZE = 60, HTTPHEADER = 10023,
  TIMEOUT = 13, CONNECTTIMEOUT = 78, NOSIGNAL = 99, FOLLOWLOCATION = 52,
  CUSTOMREQUEST = 10036, USERAGENT = 10018,
}

-- curl_easy_setopt 是 C 可变参函数：**数值必须 ffi.cast 成精确类型**（long），
-- 否则 LuaJIT 按 double 传（C 可变参默认提升）→ 读 long 参数得到垃圾（实测 POSTFIELDSIZE
-- 传成 0 → 服务端报 "unexpected end of JSON input"）。字符串按 const char* 传。
local function set_long(h, opt, v)
  return curl.curl_easy_setopt(h, opt, ffi.cast("long", v))
end
local function set_ptr(h, opt, p)
  return curl.curl_easy_setopt(h, opt, p)
end

-- 通用请求：method "GET"|"POST"|"PUT"，url 整串，body 字符串或 nil，headers 表
-- 返回 (status_str 或 nil, body_str, errmsg 或 nil)
function M.http(method, url, body, headers)
  local chunks = {}
  local wr = ffi.cast("size_t (*)(char *, size_t, size_t, void *)",
    function(ptr, size, n, ud)
      local k = size * n
      if k > 0 then chunks[#chunks + 1] = ffi.string(ptr, k) end
      return k
    end)
  local h = curl.curl_easy_init()
  if h == nil then return nil, nil, "curl_easy_init failed" end
  set_ptr(h, OPT.URL, ffi.cast("const char *", url))
  set_ptr(h, OPT.WRITEFUNCTION, wr)
  set_long(h, OPT.TIMEOUT, 180)
  set_long(h, OPT.CONNECTTIMEOUT, 20)
  set_long(h, OPT.NOSIGNAL, 1)
  set_long(h, OPT.FOLLOWLOCATION, 1)
  set_ptr(h, OPT.USERAGENT, ffi.cast("const char *", "game-apimart-lua/1"))
  local sl = nil
  local hdrs = { "Accept: application/json" }
  if headers then
    for _, v in ipairs(headers) do hdrs[#hdrs + 1] = v end
  end
  for _, v in ipairs(hdrs) do
    sl = curl.curl_slist_append(sl, v)
  end
  set_ptr(h, OPT.HTTPHEADER, sl)
  if body then
    -- body 固定住（LuaJIT 字符串不可变，FFI 传的是其内部缓冲，调用期间有效）
    set_ptr(h, OPT.POSTFIELDS, ffi.cast("const char *", body))
    set_long(h, OPT.POSTFIELDSIZE, #body)
    if method ~= "POST" then set_ptr(h, OPT.CUSTOMREQUEST, ffi.cast("const char *", method)) end
  elseif method ~= "GET" then
    set_ptr(h, OPT.CUSTOMREQUEST, ffi.cast("const char *", method))
  end
  local rc = curl.curl_easy_perform(h)
  curl.curl_easy_cleanup(h)
  if sl ~= nil then curl.curl_slist_free_all(sl) end
  local out = table.concat(chunks)
  if rc ~= 0 then return nil, out, "curl_easy_perform rc=" .. tostring(rc) end
  return "200", out, nil
end

-- ---------------- 密钥 ----------------
local function load_env_key()
  if os.getenv("APIMART_API_KEY") and os.getenv("APIMART_API_KEY") ~= "" then
    return os.getenv("APIMART_API_KEY")
  end
  local home = os.getenv("HOME") or ""
  local f = io.open(home .. "/.env", "r")
  if not f then return nil end
  for line in f:lines() do
    local m = line:match("^%s*APIMART_API_KEY%s*=%s*(.-)%s*$")
    if m and m ~= "" then
      f:close()
      m = m:gsub('^"(.*)"$', "%1"):gsub("^'(.*)'$", "%1")
      return m
    end
  end
  f:close()
  return nil
end

local KEY = load_env_key()
local BASE = "https://api.apimart.ai/v1"

local function auth_headers(extra)
  local h = {}
  if KEY and KEY ~= "" then h[#h + 1] = "Authorization: Bearer " .. KEY end
  h[#h + 1] = "Content-Type: application/json"
  if extra then for _, v in ipairs(extra) do h[#h + 1] = v end end
  return h
end

function M.get(path)
  return M.http("GET", BASE .. path, nil, auth_headers())
end

function M.post(path, body_str)
  return M.http("POST", BASE .. path, body_str, auth_headers())
end

-- 下载（可能是任意域名，不带 Authorization）
function M.download(url, outpath)
  local _, body, err = M.http("GET", url, nil, nil)
  if err then return nil, err end
  local f = io.open(outpath, "wb")
  if not f then return nil, "写不了 " .. outpath end
  f:write(body)
  f:close()
  return #body
end

-- ---------------- base64（参考图 data: URL 用） ----------------
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function b64encode(s)
  local out = {}
  local n = #s
  local i = 1
  while i <= n do
    local a = s:byte(i) or 0
    local b = s:byte(i + 1)
    local c = s:byte(i + 2)
    local v = a * 65536 + (b or 0) * 256 + (c or 0)
    local x1 = math.floor(v / 262144) % 64
    local x2 = math.floor(v / 4096) % 64
    local x3 = math.floor(v / 64) % 64
    local x4 = v % 64
    local s1, s2 = B64:sub(x1 + 1, x1 + 1), B64:sub(x2 + 1, x2 + 1)
    local s3 = b and B64:sub(x3 + 1, x3 + 1) or "="
    local s4 = c and B64:sub(x4 + 1, x4 + 1) or "="
    out[#out + 1] = s1 .. s2 .. s3 .. s4
    i = i + 3
  end
  return table.concat(out)
end

local function file_b64(path)
  local f = io.open(path, "rb")
  if not f then return nil end
  local s = f:read("*a")
  f:close()
  return b64encode(s)
end

local function mime_of(p)
  local e = (p:match("%.([%w]+)$") or ""):lower()
  if e == "jpg" or e == "jpeg" then return "image/jpeg" end
  if e == "webp" then return "image/webp" end
  return "image/png"
end

-- ---------------- 任务轮询 ----------------
-- 返回 task 表（{status=, ...}）或 nil, err
function M.task(id)
  local _, body, err = M.get("/tasks/" .. id)
  if err then return nil, err end
  local ok, t = pcall(json.decode, body)
  if not ok then return nil, "任务 JSON 解码失败: " .. body:sub(1, 200) end
  return t
end

-- 轮询直到 completed/failed；返回 (task_table 或 nil, err)
-- on_tick(task) 可选：每次状态变化时回调（打印进度用）
function M.wait(id, opts)
  opts = opts or {}
  local interval = opts.interval or 4
  local max_tries = opts.max_tries or 90
  local last_status = nil
  for i = 1, max_tries do
    local t, err = M.task(id)
    if t and t.data then
      local st = t.data.status
      if st ~= last_status and opts.on_tick then opts.on_tick(t) end
      last_status = st
      if st == "completed" then return t end
      if st == "failed" then
        return nil, "任务失败: " .. json.encode(t.data.error or t.data)
      end
    elseif err then
      if opts.verbose then io.stderr:write("轮询 err: " .. err .. "\n") end
    end
    if i < max_tries then
      -- 用 os.execute 的 sleep（没有 Lua 内建 sleep；这里只在 CLI 路径上跑）
      os.execute("sleep " .. tostring(interval))
    end
  end
  return nil, "轮询超时（" .. max_tries .. " 次）"
end

-- ---------------- 高层：出图 ----------------
-- o = {model, prompt, size, resolution, n, refs={path}, out=dir, prefix=name}
-- 返回 {task_id=, files={path…}, urls={…}, task=任务表} 或 nil, err
function M.image_generate(o)
  local body = {
    model = o.model or "nano-banana-3-ext",   -- 按张计费 0.12 credits（§12.15.15 A/B）
    prompt = o.prompt,
    resolution = o.resolution or "1K",
    n = o.n or 1,
  }
  if o.size and o.size ~= "" then body.size = o.size end
  if o.refs and #o.refs > 0 then
    local urls = {}
    for _, p in ipairs(o.refs) do
      local b = file_b64(p)
      if not b then return nil, "读不了参考图 " .. p end
      urls[#urls + 1] = "data:" .. mime_of(p) .. ";base64," .. b
    end
    body.image_urls = json.array(urls)
  end
  local payload = json.encode(body)
  local _, resp, err = M.post("/images/generations", payload)
  if err then return nil, err end
  local ok, r = pcall(json.decode, resp)
  if not ok then return nil, "提交响应解码失败: " .. resp:sub(1, 300) end
  local tid = r and r.data and r.data[1] and r.data[1].task_id
  if not tid then return nil, "提交失败: " .. resp:sub(1, 300) end

  local outdir = o.out or "./assets_gen"
  os.execute(string.format("mkdir -p %q", outdir))
  local t, werr = M.wait(tid, {
    on_tick = function(tt)
      io.stderr:write("任务 " .. tid .. " 状态 → " .. tostring(tt.data.status) .. "\n")
    end,
  })
  if not t then return nil, werr end
  return M.save_result(t, "images", outdir, o.prefix or "nano", tid)
end

-- ---------------- 高层：出视频 ----------------
-- o = {model, prompt, image_urls={...}, duration, aspect_ratio, out, prefix}
function M.video_generate(o)
  local body = {
    model = o.model or "seedance-2.0-fast",
    prompt = o.prompt,
    duration = o.duration or 4,
    aspect_ratio = o.aspect_ratio or "1:1",
  }
  -- 分辨率：不传就是模型默认档（seedance-2.0-fast 默认 720P，单价是 480P 的 2 倍多）
  if o.resolution and o.resolution ~= "" then body.resolution = o.resolution end
  if o.image_urls and #o.image_urls > 0 then
    body.image_urls = json.array(o.image_urls)
  end
  local payload = json.encode(body)
  local _, resp, err = M.post("/videos/generations", payload)
  if err then return nil, err end
  local ok, r = pcall(json.decode, resp)
  if not ok then return nil, "提交响应解码失败: " .. resp:sub(1, 300) end
  local tid = r and r.data and r.data[1] and r.data[1].task_id
  if not tid then return nil, "提交失败: " .. resp:sub(1, 300) end

  local outdir = o.out or "./assets_gen"
  os.execute(string.format("mkdir -p %q", outdir))
  local t, werr = M.wait(tid, {
    on_tick = function(tt)
      io.stderr:write("任务 " .. tid .. " 状态 → " .. tostring(tt.data.status) .. "\n")
    end,
  })
  if not t then return nil, werr end
  return M.save_result(t, "videos", outdir, o.prefix or "vid", tid)
end

-- 从 completed 任务里取 url 数组并下载
function M.save_result(t, kind, outdir, prefix, tid)
  local res = t.data and t.data.result
  local list = res and res[kind]
  local urls = {}
  if type(list) == "table" then
    for _, item in ipairs(list) do
      if type(item) == "string" then
        urls[#urls + 1] = item
      elseif type(item) == "table" then
        if type(item.url) == "table" then
          for _, u in ipairs(item.url) do urls[#urls + 1] = u end
        elseif type(item.url) == "string" then
          urls[#urls + 1] = item.url
        end
      end
    end
  end
  if #urls == 0 then
    return nil, "完成但没拿到 " .. kind .. " url: " .. json.encode(t):sub(1, 300)
  end
  local files = {}
  local ts = os.date("%Y%m%d_%H%M%S")
  for i, u in ipairs(urls) do
    local ext = (u:match("%.(%w+)$") or (kind == "videos" and "mp4" or "png")):lower()
    if ext:find("%.") then ext = "png" end
    local p = string.format("%s/%s_%s_%d.%s", outdir, prefix, ts, i, ext)
    local n, derr = M.download(u, p)
    if not n then return nil, "下载失败 " .. u .. ": " .. tostring(derr) end
    files[#files + 1] = p
  end
  return { task_id = tid, files = files, urls = urls, task = t }
end

-- ---------------- CLI ----------------
local function die(msg, code)
  io.stderr:write("apimart: " .. tostring(msg) .. "\n")
  os.exit(code or 1)
end

function M.cli(argv)
  local sub = argv[1]
  if sub == nil or sub == "-h" or sub == "--help" then
    local f = io.open(ROOT .. "/tools/apimart.lua", "r")
    for line in f:lines() do
      if line:sub(1, 2) ~= "--" then break end
      io.write(line:sub(4) .. "\n")
    end
    f:close()
    return
  end
  if sub == "balance" then
    local _, body, err = M.get("/balance")
    if err then die(err) end
    print(body)
    return
  end
  if sub == "task" then
    local id = argv[2] or die("用法: task <task_id>", 2)
    local _, body, err = M.get("/tasks/" .. id)
    if err then die(err) end
    print(body)
    return
  end
  if sub == "get" then
    local p = argv[2] or die("用法: get <path>", 2)
    local _, body, err = M.get(p)
    if err then die(err) end
    print(body)
    return
  end
  if sub == "post" then
    local p = argv[2] or die("用法: post <path> <json|@file>", 2)
    local b = argv[3] or die("用法: post <path> <json|@file>", 2)
    if b:sub(1, 1) == "@" then
      local f = io.open(b:sub(2), "rb")
      if not f then die("读不了 " .. b:sub(2)) end
      b = f:read("*a"); f:close()
    end
    local _, body, err = M.post(p, b)
    if err then die(err) end
    print(body)
    return
  end
  if sub == "image" or sub == "video" then
    if not KEY or KEY == "" then die("需要 APIMART_API_KEY（~/.env 或环境变量）", 2) end
    local o = { refs = {}, image_urls = {} }
    local i = 2
    while i <= #argv do
      local a = argv[i]
      if a == "--prompt" then o.prompt = argv[i + 1]; i = i + 2
      elseif a == "--model" then o.model = argv[i + 1]; i = i + 2
      elseif a == "--ref" then o.refs[#o.refs + 1] = argv[i + 1]; i = i + 2
      elseif a == "--image" then o.image_urls[#o.image_urls + 1] = argv[i + 1]; i = i + 2
      elseif a == "--size" then o.size = argv[i + 1]; i = i + 2
      elseif a == "--res" or a == "--resolution" then o.resolution = argv[i + 1]; i = i + 2
      elseif a == "--n" then o.n = tonumber(argv[i + 1]); i = i + 2
      elseif a == "--duration" then o.duration = tonumber(argv[i + 1]); i = i + 2
      elseif a == "--vres" then o.resolution = argv[i + 1]; i = i + 2
      elseif a == "--aspect" or a == "--aspect-ratio" then o.aspect_ratio = argv[i + 1]; i = i + 2
      elseif a == "--out" then o.out = argv[i + 1]; i = i + 2
      elseif a == "--prefix" then o.prefix = argv[i + 1]; i = i + 2
      else die("未知参数 " .. a, 2) end
    end
    if not o.prompt then die("需要 --prompt", 2) end
    local r, err
    if sub == "image" then
      r, err = M.image_generate(o)
    else
      r, err = M.video_generate(o)
    end
    if not r then die(err) end
    -- 成本回执走 stderr（stdout 保持「一行一个文件路径」，asset.lua 靠它找 sheet）
    local td = r.task and r.task.data or {}
    io.stderr:write(string.format("APIMART {\"task\":\"%s\",\"credits\":%s,\"cost\":%s,\"status\":\"%s\"}\n",
      tostring(r.task_id), tostring(td.credits_cost or "null"), tostring(td.cost or "null"), tostring(td.status)))
    for _, f in ipairs(r.files) do print(f) end
    return
  end
  die("未知子命令 " .. tostring(sub) .. "（见 --help）", 2)
end

-- 作为模块被 require 时只给函数；直接运行时跑 CLI
if arg and arg[0] and arg[0]:match("apimart%.lua$") then
  M.cli(arg)
end

return M

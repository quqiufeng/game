-- tests/lint.lua —— 确定性静态审查（借 Craft 的 schema 校验 + Artificer 的 scripted verification）
-- 用法：
--   luajit tests/lint.lua [--json] [--dir DIR]     扫 sim 真值层（默认 sim/game/*.lua）
--   luajit tests/lint.lua --selftest              判别器自证：埋 4 个坏样本，必须全被抓到
-- 判据（agent 读这个）：一行 JSON {"ok":bool,"fails":N,"warns":M,"findings":[…]}
-- 退出码：0 干净 / 1 有 fail（warn 不挡）
--
-- 为什么有这东西：AGENTS §0 铁律 4「确定性不可让」是**靠约定守的**；约定会被忘。
-- 把「哪些写法在真值层里不允许」写成一条命令 → agent 改完 sim 先跑它，比跑整条门禁便宜。
-- 规则来自踩过的坑，不加想象中的检查：
package.path = (arg[0]:gsub("[^/]*$", "")) .. "../sim/game/?.lua;" .. package.path

local RULES = {
  { id = "random", level = "fail",
    pat = "math%.random",
    why = "真值层禁用 math.random：随机必须由 tick+seed 派生的确定性 RNG（同 seed → 同 sim_hash）" },
  { id = "time", level = "fail",
    pat = "os%.time", pat2 = "os%.clock", pat3 = "os%.date",
    why = "真值层禁用 os.time/os.clock/os.date：时间不是输入，读它 = 每次跑不一样" },
  -- **Lua 模式没有「或」**（`|` 是字面量）——多个函数名只能写成「先抓名字再查表」（第一版写成 a|b|c 一条都不中）
  { id = "libm", level = "fail",
    pat = "math%.([%a_][%w_]*)",
    names = { sin = true, cos = true, tan = true, asin = true, acos = true, atan = true, atan2 = true,
              sinh = true, cosh = true, tanh = true, exp = true, log = true, log10 = true, pow = true,
              ldexp = true, frexp = true, modf = true },
    why = "真值层禁用 libm 富函数（sin/cos/exp/log/pow…）：跨平台/跨 libm 版本差 1 ulp → sim_hash 分叉；"
       .. "IEEE 正确舍入的 + - * / 与 sqrt 是安全的",
  },
  { id = "pairs-order", level = "warn",
    pat = "in%s+pairs%s*%(",     -- 注意别写成 pairs%(* —— 那会把 ipairs( 也匹配进来（第一版就这么错了）
    why = "pairs 的遍历序在 Lua 里不保证（哈希部分随插入序变）；要影响结果就得先排序或用 ipairs",
    skip_file = { ["json.lua"] = true, ["sha256.lua"] = true } },  -- 那两个明确排了序 / 不迭代
  { id = "global-write", level = "warn",
    pat = "^[%a_][%w_]*%s*=[^=]",
    why = "顶格赋值 = 写全局（污染 _G，跨脚本串味）；要走 module table 或 local" },
}

local function slurp(p)
  local f = io.open(p, "rb"); if not f then return nil end
  local s = f:read("*a"); f:close(); return s
end

-- 扫一个文件，回 findings 数组
local function scan_file(path, basename, n)
  local src = slurp(path) or ""
  local out = {}
  local ln = 0
  for line in src:gmatch("[^\n]*\n?") do
    if line ~= "" then
      ln = ln + 1
      -- 行内豁免：`-- lint:allow <rule>[,…]`（理由写在注释里；只对那一行生效）
      local allow = line:match("%-%-%s*lint:allow%s+([%w_,%-%s]+)") or ""
      local code = line:gsub("%-%-.*$", "")          -- 去掉行尾注释（注释里提到 random 不算）
      for _, r in ipairs(RULES) do
        local hit
        if r.names then
          local nm = code:match(r.pat)
          hit = nm and r.names[nm] or nil
        else
          hit = code:find(r.pat)
          hit = hit or (r.pat2 and code:find(r.pat2)) or (r.pat3 and code:find(r.pat3))
        end
        local allowed = allow:find(r.id, 1, true) ~= nil
        if hit and not allowed and not (r.skip_file and r.skip_file[basename]) then
          -- 只认「真的调用/写出」：排除注释行与字符串里的说明
          if not code:match("^%s*%-%-") then
            out[#out + 1] = { file = basename, line = ln, rule = r.id, level = r.level,
                              text = (line:gsub("^%s+", ""):gsub("%s+$", "")):sub(1, 120),
                              why = r.why }
          end
        end
      end
    end
  end
  return out
end

local function list_lua(dir)
  local p = io.popen(string.format("ls -1 %q 2>/dev/null", dir))
  local t = {}
  for f in p:lines() do if f:match("%.lua$") then t[#t + 1] = f end end
  p:close()
  return t
end

local ROOT = (arg[0]:match("^(.*)tests/lint%.lua$") or ""):gsub("/$", "")
if ROOT == "" then ROOT = "." end

local function scan_dir(dir, label)
  local findings = {}
  for _, f in ipairs(list_lua(dir)) do
    local fs = scan_file(dir .. "/" .. f, f, 0)
    for _, x in ipairs(fs) do findings[#findings + 1] = x end
  end
  return findings
end

-- ---------- 判别器自证（坏样本必须全被抓） ----------
local function selftest()
  local tmp = ROOT .. "/out/lint_selftest"
  os.execute(string.format("rm -rf %q && mkdir -p %q", tmp, tmp))
  local bad = {
    { name = "bad_random.lua", body = "local g = {}\nfunction g:step() return math.random(1,6) end\nreturn g\n", want = "random" },
    { name = "bad_time.lua",   body = "local g = {}\nfunction g:step() g.t = os.time() end\nreturn g\n",        want = "time" },
    { name = "bad_pairs.lua",  body = "local g = {}\nfunction g:step() for k in pairs(g) do end end\nreturn g\n", want = "pairs-order" },
    { name = "bad_libm.lua",   body = "local g = {}\nfunction g:step() return math.sin(1) end\nreturn g\n",        want = "libm" },
  }
  for _, b in ipairs(bad) do
    local f = assert(io.open(tmp .. "/" .. b.name, "w")); f:write(b.body); f:close()
  end
  -- 一个干净样本：必须**不**报（否则判别器太敏感，天天喊狼来了）
  local f = assert(io.open(tmp .. "/ok_clean.lua", "w"))
  f:write("local g = {}\nfunction g:step() g.x = 1 end\nfunction g:walk(u) for _, v in ipairs(u) do end end\nreturn g\n")
  f:close()

  local findings = scan_dir(tmp, "selftest")
  local got = {}
  for _, x in ipairs(findings) do got[x.file .. "/" .. x.rule] = true end
  local fails, notes = 0, {}
  for _, b in ipairs(bad) do
    local key = b.name .. "/" .. b.want
    if got[key] then notes[#notes + 1] = "  ok   " .. b.name .. " → " .. b.want
    else notes[#notes + 1] = "  FAIL " .. b.name .. " 没抓到（期望 " .. b.want .. "）"; fails = fails + 1 end
  end
  local clean_hit = false
  for _, x in ipairs(findings) do if x.file == "ok_clean.lua" and x.rule ~= "global-write" then clean_hit = true end end
  if clean_hit then notes[#notes + 1] = "  FAIL 干净样本被误报"; fails = fails + 1
  else notes[#notes + 1] = "  ok   ok_clean.lua 不误报" end
  os.execute(string.format("rm -rf %q", tmp))
  print("== 确定性 lint 判别器自证 ==")
  for _, n in ipairs(notes) do print(n) end
  print(fails == 0 and "LINT SELFTEST PASS" or "LINT SELFTEST FAIL")
  return fails == 0
end

if arg[1] == "--selftest" then os.exit(selftest() and 0 or 1) end

-- ---------- 主扫描 ----------
local dirs = {}
do
  local dir = ROOT .. "/sim/game"
  for i = 1, #arg do
    if arg[i] == "--dir" then dir = arg[i + 1] or dir end
  end
  dirs[#dirs + 1] = dir
end

local findings = {}
for _, d in ipairs(dirs) do
  for _, x in ipairs(scan_dir(d, "sim")) do findings[#findings + 1] = x end
end

local nfail, nwarn = 0, 0
for _, f in ipairs(findings) do
  if f.level == "fail" then nfail = nfail + 1 else nwarn = nwarn + 1 end
end

local as_json = false
for i = 1, #arg do if arg[i] == "--json" then as_json = true end end
local ok = (nfail == 0)

if as_json then
  local parts = {}
  for i, f in ipairs(findings) do
    parts[i] = string.format('{"file":%q,"line":%d,"rule":%q,"level":%q,"text":%q}',
      f.file, f.line, f.rule, f.level, f.text)
  end
  print(string.format('{"ok":%s,"fails":%d,"warns":%d,"findings":[%s]}',
    tostring(ok), nfail, nwarn, table.concat(parts, ",")))
else
  for _, f in ipairs(findings) do
    print(string.format("[%s] %s:%d  %s\n        %s\n        %s",
      f.level:upper(), f.file, f.line, f.rule, f.text, f.why))
  end
  print(string.format("LINT %s fails=%d warns=%d", ok and "PASS" or "FAIL", nfail, nwarn))
end
os.exit(ok and 0 or 1)

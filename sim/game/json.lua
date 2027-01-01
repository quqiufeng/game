-- json.lua —— 极简 JSON 编码（canonical：键序、数值格式全钉死，哈希用）
local M = {}

M.null = setmetatable({}, { __tostring = function() return "null" end })
local NULL = M.null

local function esc(s)
  s = s:gsub("\\", "\\\\"):gsub('"', '\\"'):gsub("\n", "\\n"):gsub("\r", "\\r"):gsub("\t", "\\t")
  return '"' .. s .. '"'
end

-- 数值格式：整数写整数，否则 %.4f（-0 归一成 0）
local function num(v)
  if v ~= v or v == math.huge or v == -math.huge then return "null" end
  -- 先钉到 4 位小数（canonical 必须幂等：7.999999999999 与 8.0000 视作同一数）
  local sg = v < 0 and -1 or 1
  v = sg * math.floor(math.abs(v) * 10000 + 0.5) / 10000
  if v == 0 then return "0" end
  if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
  return string.format("%.4f", v)
end

-- 显式数组标记：空表默认编成 {}，标了 array 的空表才编成 []（sim_state.units 需要它）
local ARRAY_MT = { __jsontype = "array" }
function M.array(t) return setmetatable(t or {}, ARRAY_MT) end

local function is_array(t)
  if getmetatable(t) == ARRAY_MT then return true end
  local n = 0
  for k in pairs(t) do
    if type(k) ~= "number" then return false end
    n = n + 1
  end
  return n == #t and n > 0
end

-- canonical 编码：无空白、键按字典序、数组按原序
function M.encode(v)
  local t = type(v)
  if v == NULL or v == nil then return "null" end
  if t == "string" then return esc(v)
  elseif t == "number" then return num(v)
  elseif t == "boolean" then return tostring(v)
  elseif t == "table" then
    if is_array(v) then
      local p = {}
      for i = 1, #v do p[i] = M.encode(v[i]) end
      return "[" .. table.concat(p, ",") .. "]"
    end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    local p = {}
    for _, k in ipairs(keys) do p[#p + 1] = esc(k) .. ":" .. M.encode(v[k]) end
    return "{" .. table.concat(p, ",") .. "}"
  end
  return "null"
end

-- 全精度编码（快照/恢复用）：canonical 的 num() 会把数值钉到 4 位小数（哈希要幂等），
-- 但**快照要能无损恢复**——x/y 是 double，4 位小数一恢复就把「斜着走 math.sqrt」那种值改掉了
-- → restore 出来的局跟原局分道扬镳。所以快照走这条：数值用 %.17g，其余同 canonical。
local function num_exact(v)
  if v ~= v or v == math.huge or v == -math.huge then return "null" end
  if v == math.floor(v) and math.abs(v) < 1e15 then return string.format("%d", v) end
  return string.format("%.17g", v)
end

function M.encode_exact(v)
  local t = type(v)
  if v == NULL or v == nil then return "null" end
  if t == "string" then return esc(v)
  elseif t == "number" then return num_exact(v)
  elseif t == "boolean" then return tostring(v)
  elseif t == "table" then
    if is_array(v) then
      local p = {}
      for i = 1, #v do p[i] = M.encode_exact(v[i]) end
      return "[" .. table.concat(p, ",") .. "]"
    end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = tostring(k) end
    table.sort(keys)
    local p = {}
    for _, k in ipairs(keys) do p[#p + 1] = esc(k) .. ":" .. M.encode_exact(v[k]) end
    return "{" .. table.concat(p, ",") .. "}"
  end
  return "null"
end

-- 解码（读 run 产物用；不做 canonical，只管把 JSON 读成表）
local function decode_error(s, pos, msg)
  error(string.format("json.decode: %s at %d: %s", msg, pos, s:sub(pos, pos + 20)), 0)
end

function M.decode(s)
  local pos = 1
  local function ws() pos = s:find("[^ \t\r\n]", pos) or (#s + 1) end
  local val
  local function str()
    pos = pos + 1
    local out = {}
    while true do
      local c = s:sub(pos, pos)
      if c == "" then decode_error(s, pos, "unterminated string") end
      if c == '"' then pos = pos + 1; break end
      if c == "\\" then
        local n = s:sub(pos + 1, pos + 1)
        pos = pos + 2
        if n == "n" then out[#out + 1] = "\n"
        elseif n == "t" then out[#out + 1] = "\t"
        elseif n == "r" then out[#out + 1] = "\r"
        elseif n == "b" then out[#out + 1] = "\b"
        elseif n == "f" then out[#out + 1] = "\f"
        elseif n == "u" then
          local cp = tonumber(s:sub(pos, pos + 3), 16) or 63
          pos = pos + 4
          if cp < 0x80 then out[#out + 1] = string.char(cp)
          elseif cp < 0x800 then
            out[#out + 1] = string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)
          else
            out[#out + 1] = string.char(0xE0 + math.floor(cp / 4096),
              0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
          end
        else out[#out + 1] = n end
      else
        local nxt = s:find('[\\"]', pos) or (#s + 1)
        out[#out + 1] = s:sub(pos, nxt - 1)
        pos = nxt
      end
    end
    return table.concat(out)
  end
  local function num()
    local a, b = s:find("^-?%d+%.?%d*[eE]?[%+%-]?%d*", pos)
    if not a then decode_error(s, pos, "bad number") end
    local t = s:sub(a, b)
    pos = b + 1
    return tonumber(t) or 0
  end
  val = function()
    ws()
    local c = s:sub(pos, pos)
    if c == "{" then
      pos = pos + 1
      local t = {}
      ws()
      if s:sub(pos, pos) == "}" then pos = pos + 1; return t end
      while true do
        ws()
        if s:sub(pos, pos) ~= '"' then decode_error(s, pos, "expected key") end
        local k = str()
        ws(); pos = pos + 1 -- ':'
        t[k] = val()
        ws()
        local d = s:sub(pos, pos); pos = pos + 1
        if d == "}" then break end
        if d ~= "," then decode_error(s, pos - 1, "expected , or }") end
      end
      return t
    elseif c == "[" then
      pos = pos + 1
      local t = M.array()
      ws()
      if s:sub(pos, pos) == "]" then pos = pos + 1; return t end
      while true do
        t[#t + 1] = val()
        ws()
        local d = s:sub(pos, pos); pos = pos + 1
        if d == "]" then break end
        if d ~= "," then decode_error(s, pos - 1, "expected , or ]") end
      end
      return t
    elseif c == '"' then return str()
    elseif s:sub(pos, pos + 3) == "true" then pos = pos + 4; return true
    elseif s:sub(pos, pos + 4) == "false" then pos = pos + 5; return false
    elseif s:sub(pos, pos + 3) == "null" then pos = pos + 4; return NULL
    else return num() end
  end
  local v = val()
  ws()
  if pos <= #s then decode_error(s, pos, "trailing garbage") end
  return v
end

-- 深拷贝（state 导出要跟内部表脱钩）
function M.copy(v)
  if type(v) ~= "table" then return v end
  local r = {}
  for k, x in pairs(v) do r[k] = M.copy(x) end
  return r
end

return M

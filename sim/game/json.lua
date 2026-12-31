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

-- 深拷贝（state 导出要跟内部表脱钩）
function M.copy(v)
  if type(v) ~= "table" then return v end
  local r = {}
  for k, x in pairs(v) do r[k] = M.copy(x) end
  return r
end

return M

-- sha256.lua —— 纯 LuaJIT (bit 库) 的 SHA-256，只用于 sim_hash
local bit = require("bit")

local E = {}
local K = {
  0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
  0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
  0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
  0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
  0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
  0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
  0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
  0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2,
}

local function const(...)
  local t = {}
  for i = 1, select("#", ...) do t[i] = select(i, ...) end
  return t
end

local function ror(x, n) return bit.ror(x, n) end

local function be_u32(s, i)
  local a, b, c, d = s:byte(i, i + 3)
  return bit.bor(bit.lshift(a, 24), bit.lshift(b, 16), bit.lshift(c, 8), d)
end

function E.sha256(msg)
  local h0,h1,h2,h3,h4,h5,h6,h7 = 0x6a09e667,0xbb67ae85,0x3c6ef372,0xa54ff53a,
                                  0x510e527f,0x9b05688c,0x1f83d9ab,0x5be0cd19
  -- padding
  local len = #msg
  local bitlen = len * 8
  msg = msg .. "\128"
  while (#msg % 64) ~= 56 do msg = msg .. "\0" end
  -- 注意：LuaJIT 的 bit.rshift 位移量只取低 5 位（rshift(x,32)==x），
  -- 所以 64 位长度要拆成 hi/lo 两个 32 位再右移，不能直接 rshift(bitlen, 56)。
  local lo = bitlen % 4294967296
  local hi = math.floor(bitlen / 4294967296)
  msg = msg .. string.char(
    bit.band(bit.rshift(hi, 24), 0xff), bit.band(bit.rshift(hi, 16), 0xff),
    bit.band(bit.rshift(hi, 8), 0xff),  bit.band(hi, 0xff),
    bit.band(bit.rshift(lo, 24), 0xff), bit.band(bit.rshift(lo, 16), 0xff),
    bit.band(bit.rshift(lo, 8), 0xff),  bit.band(lo, 0xff))
  local w = {}
  for chunk = 1, #msg, 64 do
    for i = 1, 16 do w[i] = be_u32(msg, chunk + (i - 1) * 4) end
    for i = 17, 64 do
      local s0 = bit.bxor(ror(w[i-15], 7), ror(w[i-15], 18), bit.rshift(w[i-15], 3))
      local s1 = bit.bxor(ror(w[i-2], 17), ror(w[i-2], 19), bit.rshift(w[i-2], 10))
      w[i] = bit.tobit(w[i-16] + s0 + w[i-7] + s1)
    end
    local a,b,c,d,e,f,g,h = h0,h1,h2,h3,h4,h5,h6,h7
    for i = 1, 64 do
      local S1 = bit.bxor(ror(e, 6), ror(e, 11), ror(e, 25))
      local ch = bit.bxor(bit.band(e, f), bit.band(bit.bnot(e), g))
      local t1 = bit.tobit(h + S1 + ch + K[i] + w[i])
      local S0 = bit.bxor(ror(a, 2), ror(a, 13), ror(a, 22))
      local maj = bit.bxor(bit.band(a, b), bit.band(a, c), bit.band(b, c))
      local t2 = bit.tobit(S0 + maj)
      h = g; g = f; f = e; e = bit.tobit(d + t1); d = c; c = b; b = a; a = bit.tobit(t1 + t2)
    end
    h0 = bit.tobit(h0 + a); h1 = bit.tobit(h1 + b); h2 = bit.tobit(h2 + c); h3 = bit.tobit(h3 + d)
    h4 = bit.tobit(h4 + e); h5 = bit.tobit(h5 + f); h6 = bit.tobit(h6 + g); h7 = bit.tobit(h7 + h)
  end
  local out = {}
  for _, v in ipairs({h0,h1,h2,h3,h4,h5,h6,h7}) do
    out[#out+1] = bit.tohex(bit.tobit(v), 8)
  end
  return table.concat(out)
end

return E

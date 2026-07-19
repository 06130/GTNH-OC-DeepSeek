-- json.lua: 纯 Lua 的 JSON 编解码器(供 deepseek.lua 等脚本使用)
-- 用法: local json = dofile("json.lua")
--   json.encode(value) -> string
--   json.decode(str)   -> value, 或 nil + 错误信息

local json = {}

----------------------------------------------------------------------------
-- encode

local escape_map = {
  ['"'] = '\\"', ["\\"] = "\\\\", ["\b"] = "\\b", ["\f"] = "\\f",
  ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t",
}

local function escapeChar(c)
  return escape_map[c] or string.format("\\u%04x", c:byte())
end

local function encodeString(s)
  return '"' .. s:gsub('[\0-\31\\"]', escapeChar) .. '"'
end

local function isArray(t)
  local n = 0
  for k in pairs(t) do
    if type(k) ~= "number" or k < 1 or k ~= math.floor(k) then
      return false
    end
    n = n + 1
  end
  return n == #t
end

local function encodeValue(v, seen)
  local tv = type(v)
  if v == nil then
    return "null"
  elseif tv == "boolean" then
    return v and "true" or "false"
  elseif tv == "number" then
    if v ~= v or v == math.huge or v == -math.huge then
      error("cannot encode NaN/Inf")
    end
    if math.type and math.type(v) == "integer" then
      return string.format("%d", v)
    end
    return string.format("%.14g", v)
  elseif tv == "string" then
    return encodeString(v)
  elseif tv == "table" then
    if seen[v] then error("circular reference") end
    seen[v] = true
    local parts = {}
    if isArray(v) then
      for i = 1, #v do
        parts[#parts + 1] = encodeValue(v[i], seen)
      end
      seen[v] = nil
      return "[" .. table.concat(parts, ",") .. "]"
    else
      for k, val in pairs(v) do
        if type(k) ~= "string" then error("object keys must be strings") end
        parts[#parts + 1] = encodeString(k) .. ":" .. encodeValue(val, seen)
      end
      seen[v] = nil
      return "{" .. table.concat(parts, ",") .. "}"
    end
  end
  error("cannot encode type: " .. tv)
end

function json.encode(value)
  return encodeValue(value, {})
end

----------------------------------------------------------------------------
-- decode

local unescape_map = {
  ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f",
  n = "\n", r = "\r", t = "\t",
}

local function codepointToUtf8(cp)
  if utf8 and utf8.char then return utf8.char(cp) end
  local ok, unicode = pcall(require, "unicode")
  if ok then return unicode.char(cp) end
  return "?"
end

local decodeValue

local function skipSpace(s, i)
  return s:find("[^ \t\r\n]", i) or #s + 1
end

local function decodeString(s, i) -- i 指向开引号
  local out = {}
  local j = i + 1
  while j <= #s do
    local c = s:sub(j, j)
    if c == '"' then
      return table.concat(out), j + 1
    elseif c == "\\" then
      local e = s:sub(j + 1, j + 1)
      if e == "u" then
        local hex = s:sub(j + 2, j + 5)
        local cp = tonumber(hex, 16)
        if not cp then return nil, "invalid \\u escape at " .. j end
        j = j + 6
        if cp >= 0xD800 and cp <= 0xDBFF then -- 代理对
          local hex2 = s:sub(j + 2, j + 5)
          local lo = tonumber(hex2, 16)
          if s:sub(j, j + 1) == "\\u" and lo and lo >= 0xDC00 and lo <= 0xDFFF then
            cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
            j = j + 6
          end
        end
        out[#out + 1] = codepointToUtf8(cp)
      elseif unescape_map[e] then
        out[#out + 1] = unescape_map[e]
        j = j + 2
      else
        return nil, "invalid escape '\\" .. e .. "' at " .. j
      end
    else
      out[#out + 1] = c
      j = j + 1
    end
  end
  return nil, "unterminated string starting at " .. i
end

local function decodeNumber(s, i)
  local numstr = s:match("^-?%d+%.?%d*[eE]?[+-]?%d*", i)
  local n = numstr and tonumber(numstr)
  if not n then return nil, "invalid number at " .. i end
  return n, i + #numstr
end

decodeValue = function(s, i)
  i = skipSpace(s, i)
  local c = s:sub(i, i)
  if c == "" then
    return nil, "unexpected end of input"
  elseif c == '"' then
    return decodeString(s, i)
  elseif c == "{" then
    local obj = {}
    i = skipSpace(s, i + 1)
    if s:sub(i, i) == "}" then return obj, i + 1 end
    while true do
      if s:sub(i, i) ~= '"' then return nil, "expected object key at " .. i end
      local key, ni = decodeString(s, i)
      if not key then return nil, ni end
      i = skipSpace(s, ni)
      if s:sub(i, i) ~= ":" then return nil, "expected ':' at " .. i end
      local val, vi = decodeValue(s, i + 1)
      if vi == nil or type(vi) == "string" then return nil, vi or "bad value" end
      obj[key] = val
      i = skipSpace(s, vi)
      local sep = s:sub(i, i)
      if sep == "}" then return obj, i + 1 end
      if sep ~= "," then return nil, "expected ',' or '}' at " .. i end
      i = skipSpace(s, i + 1)
    end
  elseif c == "[" then
    local arr = {}
    i = skipSpace(s, i + 1)
    if s:sub(i, i) == "]" then return arr, i + 1 end
    while true do
      local val, vi = decodeValue(s, i)
      if vi == nil or type(vi) == "string" then return nil, vi or "bad value" end
      arr[#arr + 1] = val
      i = skipSpace(s, vi)
      local sep = s:sub(i, i)
      if sep == "]" then return arr, i + 1 end
      if sep ~= "," then return nil, "expected ',' or ']' at " .. i end
      i = i + 1
    end
  elseif s:sub(i, i + 3) == "true" then
    return true, i + 4
  elseif s:sub(i, i + 4) == "false" then
    return false, i + 5
  elseif s:sub(i, i + 3) == "null" then
    return nil, i + 4
  else
    return decodeNumber(s, i)
  end
end

function json.decode(s)
  if type(s) ~= "string" then return nil, "expected string" end
  local value, i = decodeValue(s, 1)
  if i == nil or type(i) == "string" then
    return nil, i or "parse error"
  end
  return value
end

return json

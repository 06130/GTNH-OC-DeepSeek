-- rpc_server.lua: RPC 服务端——监听 modem 端口, 响应远端组件调用请求
-- 在此计算机上运行后, 其他计算机可通过 ds_client 或 remote_call skill
-- 远程调用本机的组件方法。
--
-- 用法:
--   rpc_server                       默认端口 13370
--   rpc_server --port=13371          自定义端口
--   rpc_server --whitelist=addr1,addr2  仅允许指定地址(逗号分隔)
--
-- 协议(JSON over modem):
--   请求: {"type":"rpc","id":N,"component":"type","method":"name","args":[...]}
--   成功: {"type":"rpc_ok","id":N,"result":...}
--   失败: {"type":"rpc_err","id":N,"error":"message"}

local component = require("component")
local computer = require("computer")
local event = require("event")
local serialization = require("serialization")
local shell = require("shell")

local args, opts = shell.parse(...)
local PORT = tonumber(opts.port) or 13370
local WHITELIST = {}
if opts.whitelist then
  for addr in opts.whitelist:gmatch("[^,]+") do
    WHITELIST[addr:gsub("%s", "")] = true
  end
end

if not component.isAvailable("modem") then
  io.stderr:write("未找到 modem 网卡组件\n")
  return 1
end
local modem = component.modem

-- 简单的 JSON 编解码(不依赖外部 json.lua, 使 rpc_server 可独立部署)
local function encode(v)
  if v == nil then return "null"
  elseif type(v) == "boolean" then return v and "true" or "false"
  elseif type(v) == "number" then
    if v ~= v or v == math.huge or v == -math.huge then return "null" end
    return string.format(math.type and math.type(v)=="integer" and "%d" or "%.14g", v)
  elseif type(v) == "string" then
    return '"' .. v:gsub('["\\\b\f\n\r\t]', {
      ['"']='\\"', ['\\']='\\\\', ['\b']='\\b', ['\f']='\\f',
      ['\n']='\\n', ['\r']='\\r', ['\t']='\\t'
    }):gsub('[\0-\31]', function(c) return string.format('\\u%04x', c:byte()) end) .. '"'
  elseif type(v) == "table" then
    local parts, isArr = {}, true
    local n = 0
    for k in pairs(v) do
      n = n + 1
      if type(k) ~= "number" or k < 1 or k ~= math.floor(k) then isArr = false end
    end
    if isArr and n == #v then
      for i = 1, #v do parts[#parts+1] = encode(v[i]) end
      return "[" .. table.concat(parts, ",") .. "]"
    else
      for k, val in pairs(v) do
        if type(k) ~= "string" then k = tostring(k) end
        parts[#parts+1] = '"' .. k .. '":' .. encode(val)
      end
      return "{" .. table.concat(parts, ",") .. "}"
    end
  end
  return "null"
end

local function decodeObject(s, i)
  i = (s:find("[^ \t\r\n]", i) or #s + 1)
  local c = s:sub(i, i)
  if c == '"' then
    local out, j = {}, i + 1
    while j <= #s do
      local ch = s:sub(j, j)
      if ch == '"' then return table.concat(out), j + 1
      elseif ch == '\\' then
        local e = s:sub(j+1, j+1)
        local esc = {['"']='"', ['\\']='\\', ['/']='/', b='\b', f='\f', n='\n', r='\r', t='\t'}
        if e == 'u' then
          local cp = tonumber(s:sub(j+2, j+5), 16)
          if cp and cp >= 0xD800 and cp <= 0xDBFF then
            local lo = tonumber(s:sub(j+8, j+11), 16)
            if lo and s:sub(j+6, j+7) == '\\u' then cp = 0x10000 + (cp-0xD800)*0x400 + (lo-0xDC00); j = j + 6 end
          end
          out[#out+1] = cp and (utf8 and utf8.char(cp) or "?") or "?"
          j = j + 6
        elseif esc[e] then out[#out+1] = esc[e]; j = j + 2
        else out[#out+1] = '\\' .. e; j = j + 2 end
      else out[#out+1] = ch; j = j + 1 end
    end
    return nil, "unterminated string"
  elseif c == '{' then
    local obj, key = {}, nil; i = i + 1
    while true do
      i = (s:find("[^ \t\r\n]", i) or #s + 1)
      if s:sub(i, i) == '}' then return obj, i + 1 end
      if not key then
        key, i = decodeObject(s, i)
        if not key then return nil, i end
        i = (s:find("[^ \t\r\n]", i) or #s + 1)
        if s:sub(i, i) ~= ':' then return nil, "expected :" end
        i = i + 1
      else
        local val; val, i = decodeObject(s, i)
        if i == nil then return nil, val end
        obj[key] = val; key = nil
        i = (s:find("[^ \t\r\n]", i) or #s + 1)
        local sep = s:sub(i, i)
        if sep == '}' then return obj, i + 1 end
        if sep ~= ',' then return nil, "expected , or }" end
        i = i + 1
      end
    end
  elseif c == '[' then
    local arr = {}; i = i + 1
    while true do
      i = (s:find("[^ \t\r\n]", i) or #s + 1)
      if s:sub(i, i) == ']' then return arr, i + 1 end
      local val; val, i = decodeObject(s, i)
      if i == nil then return nil, val end
      arr[#arr+1] = val
      i = (s:find("[^ \t\r\n]", i) or #s + 1)
      local sep = s:sub(i, i)
      if sep == ']' then return arr, i + 1 end
      if sep ~= ',' then return nil, "expected , or ]" end
      i = i + 1
    end
  elseif s:sub(i, i+3) == "true" then return true, i+4
  elseif s:sub(i, i+4) == "false" then return false, i+5
  elseif s:sub(i, i+3) == "null" then return nil, i+4
  else
    local nstr = s:match("^-?%d+%.?%d*[eE]?[+-]?%d*", i)
    return nstr and tonumber(nstr) or nil, i + (nstr and #nstr or 0)
  end
end

local function decode(s)
  local v, i = decodeObject(s, 1)
  if i == nil or type(i) == "string" then return nil, i or "parse error" end
  return v
end

-- 序列化返回值(支持多返回值 / userdata 降级)
local function serializeResult(...)
  local n = select("#", ...)
  if n == 0 then return "null" end
  local vals = {}
  for i = 1, n do
    local v = select(i, ...)
    local tv = type(v)
    if tv == "table" then
      vals[i] = v
    elseif tv == "string" or tv == "number" or tv == "boolean" or tv == "nil" then
      vals[i] = v
    else
      vals[i] = tostring(v)
    end
  end
  if n == 1 then return encode(vals[1]) end
  return encode(vals)
end

-- 执行组件调用
local function execute(cptype, method, cargs)
  local addr
  for a, t in component.list() do
    if t:find(cptype, 1, true) then addr = a; break end
  end
  if not addr then
    addr = component.list(cptype, true)()
  end
  if not addr then
    return nil, "component not found: " .. tostring(cptype)
  end
  local call_args = type(cargs) == "table" and cargs or {}
  return pcall(component.invoke, addr, tostring(method), table.unpack(call_args, 1, #call_args))
end

----------------------------------------------------------------------
-- 主循环

modem.open(PORT)
print(string.format("rpc_server 已启动, 端口 %d", PORT))
if next(WHITELIST) then
  local wl = {}
  for k in pairs(WHITELIST) do wl[#wl+1] = k end
  print("白名单: " .. table.concat(wl, ", "))
end

while true do
  local ev = table.pack(event.pull("modem_message"))
  if ev[1] == "modem_message" then
    local _, remoteAddr, port, dist, raw = ev[2], ev[3], ev[4], ev[5], ev[6]
    if port == PORT and type(raw) == "string" then
      if raw == "RPC_PING" then
        modem.send(remoteAddr, PORT, "RPC_PONG " .. computer.address())
      elseif raw:match("^RPC_PONG ") then
        -- 忽略(自己发的 ping 的回显)
      else
        if next(WHITELIST) and not WHITELIST[remoteAddr] then
          modem.send(remoteAddr, PORT,
            encode({type="rpc_err", id=0, error="access denied"}))
        else
          local msg = decode(raw)
          if msg and msg.type == "rpc" and msg.id then
            local ok, result = execute(msg.component or "", msg.method or "", msg.args)
            if ok then
              modem.send(remoteAddr, PORT,
                encode({type="rpc_ok", id=msg.id, result=serializeResult(result)}))
            else
              modem.send(remoteAddr, PORT,
                encode({type="rpc_err", id=msg.id, error=tostring(result)}))
            end
          end
        end
      end
    end
  end
end

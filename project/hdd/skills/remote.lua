-- remote.lua: 远端计算机组件调用 skill
-- 需要目标计算机上运行 rpc_server.lua
-- 所有调用通过 modem 网卡 + JSON RPC 协议

local component = require("component")
local event = require("event")

local PORT = 13370
local CALL_TIMEOUT = 5  -- RPC 调用超时(秒)

-- 简单 JSON(避免依赖外部文件)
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
    local parts, isArr, n = {}, true, 0
    for k in pairs(v) do n=n+1; if type(k)~="number" or k<1 or k~=math.floor(k) then isArr=false end end
    if isArr and n==#v then for i=1,#v do parts[#parts+1]=encode(v[i]) end
    else for k,val in pairs(v) do parts[#parts+1]='"'..tostring(k)..'":'..encode(val) end end
    return isArr and ("["..table.concat(parts,",").."]") or ("{"..table.concat(parts,",").."}")
  end
  return "null"
end

-- 简版 JSON 解码(仅对象/数组/基本类型)
local function decode(s, i)
  i = (s:find("[^ \t\r\n]", i or 1) or #s + 1)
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
          out[#out+1] = cp and (pcall(require, "unicode") and require("unicode").char(cp) or "?") or "?"
          j = j + 6
        elseif esc[e] then out[#out+1] = esc[e]; j = j + 2
        else out[#out+1] = '\\' .. e; j = j + 2 end
      else out[#out+1] = ch; j = j + 1 end
    end
    return nil, "unterminated string"
  elseif c == '{' then
    local obj, key, j = {}, nil, i + 1
    while true do
      j = (s:find("[^ \t\r\n]", j) or #s + 1)
      if s:sub(j, j) == '}' then return obj, j + 1 end
      if not key then key, j = decode(s, j); if not key then return nil, j end
        j = (s:find("[^ \t\r\n]", j) or #s + 1)
        if s:sub(j, j) ~= ':' then return nil, "expected :" end; j = j + 1
      else local val; val, j = decode(s, j); if j == nil then return nil, val end
        obj[key] = val; key = nil
        j = (s:find("[^ \t\r\n]", j) or #s + 1)
        local sep = s:sub(j, j)
        if sep == '}' then return obj, j + 1 end
        if sep ~= ',' then return nil, "expected , or }" end; j = j + 1
      end
    end
  elseif c == '[' then
    local arr, j = {}, i + 1
    while true do j = (s:find("[^ \t\r\n]", j) or #s + 1)
      if s:sub(j, j) == ']' then return arr, j + 1 end
      local val; val, j = decode(s, j); if j == nil then return nil, val end
      arr[#arr+1] = val
      j = (s:find("[^ \t\r\n]", j) or #s + 1)
      if s:sub(j, j) == ']' then return arr, j + 1 end
      if s:sub(j, j) ~= ',' then return nil, "expected , or ]" end; j = j + 1
    end
  elseif s:sub(i, i+3) == "true" then return true, i+4
  elseif s:sub(i, i+4) == "false" then return false, i+5
  elseif s:sub(i, i+3) == "null" then return nil, i+4
  else local nstr = s:match("^-?%d+%.?%d*[eE]?[+-]?%d*", i)
    return nstr and tonumber(nstr) or nil, i + (nstr and #nstr or 0)
  end
end

-- 发现远端 rpc_server
local function discover(timeout)
  if not component.isAvailable("modem") then return {} end
  local modem = component.modem
  modem.open(PORT)
  modem.broadcast(PORT, "RPC_PING")
  local found = {}
  local deadline = computer.uptime() + (timeout or 3)
  while computer.uptime() < deadline do
    local ev = table.pack(event.pull(deadline - computer.uptime(), "modem_message"))
    if ev[1] == "modem_message" then
      local _, remote, rport, dist, raw = ev[2], ev[3], ev[4], ev[5], ev[6]
      if rport == PORT and type(raw) == "string" then
        local addr = raw:match("^RPC_PONG (.+)$")
        if addr and not found[addr] then
          found[addr] = {address = addr, distance = dist}
        end
      end
    end
  end
  modem.close(PORT)
  local result = {}
  for _, v in pairs(found) do result[#result+1] = v end
  return result
end

-- 执行单次 RPC 调用
local function rpcCall(target, cptype, method, args)
  if not component.isAvailable("modem") then
    return nil, "modem 网卡不可用"
  end
  local modem = component.modem
  local rid = math.random(1, 65535)
  local payload = encode({type="rpc", id=rid, component=cptype, method=method, args=args})
  modem.open(PORT)
  modem.send(target, PORT, payload)
  local deadline = computer.uptime() + CALL_TIMEOUT
  while computer.uptime() < deadline do
    local ev = table.pack(event.pull(deadline - computer.uptime(), "modem_message"))
    if ev[1] == "modem_message" then
      local _, remote, rport, dist, raw = ev[2], ev[3], ev[4], ev[5], ev[6]
      if remote == target and rport == PORT and type(raw) == "string" then
        local msg = decode(raw)
        if msg and msg.id == rid then
          modem.close(PORT)
          if msg.type == "rpc_ok" then
            return msg.result
          else
            return nil, tostring(msg.error or "unknown error")
          end
        end
      end
    end
  end
  modem.close(PORT)
  return nil, "RPC timeout"
end

return {
  -- 发现远端计算机
  {
    name = "remote_discover",
    description = "扫描网络上运行 rpc_server 的远端计算机",
    run = function()
      local hosts = discover(3)
      if #hosts == 0 then return {hosts = {}, note = "未发现远端 RPC 服务器"} end
      return {hosts = hosts, count = #hosts}
    end,
    prompt = "网络上可能有其他运行 rpc_server 的 OC 计算机, 可用 remote_discover 扫描。",
  },
  -- 列出远端计算机的组件
  {
    name = "remote_list",
    description = "列出远端计算机上的组件(地址/类型), 需要目标运行 rpc_server",
    parameters = {type = "object", properties = {
      target = {type = "string", description = "远端计算机 modem 地址"},
    }, required = {"target"}},
    run = function(p)
      local result, err = rpcCall(p.target, "component", "list")
      if not result then return {error = err} end
      -- result 可能是 JSON 字符串, 解析为表
      if type(result) == "string" then
        local ok, parsed = pcall(decode, result)
        if ok then result = parsed end
      end
      return {components = result, target = p.target}
    end,
  },
  -- 调用远端组件方法
  {
    name = "remote_call",
    description = "调用远端计算机上的组件方法(需目标运行 rpc_server), 慎用",
    confirm = true,
    parameters = {type = "object", properties = {
      target = {type = "string", description = "远端计算机 modem 地址"},
      component = {type = "string", description = "组件类型, 如 redstone / gpu"},
      method = {type = "string", description = "方法名, 如 getOutput / getResolution"},
      args = {type = "array", description = "参数列表(按方法签名顺序)",
              items = {type = {"string", "number", "boolean"}}},
    }, required = {"target", "component", "method"}},
    run = function(p)
      local result, err = rpcCall(tostring(p.target), tostring(p.component),
        tostring(p.method), p.args or {})
      if not result then return {error = err} end
      return {result = result, target = p.target}
    end,
  },
}

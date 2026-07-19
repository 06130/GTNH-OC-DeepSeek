-- ds_client.lua: DeepSeek 前端客户端(跑在带眼镜的终端上, 需 modem)
-- 通过 modem 网卡连接 ds_server, 负责 UI 渲染 + 组件工具执行。
--
-- 用法:
--   ds_client --server=<modem地址>           连接指定服务器
--   ds_client --ar --mp                        AR 眼镜多玩家模式
--   ds_client --port=12346                    自定义响应端口
--   ds_client                                  自动广播发现服务器
--
-- 依赖: glasses_ui.lua + json.lua(同目录)

local component = require("component")
local computer = require("computer")
local event = require("event")
local fs = require("filesystem")
local keyboard = require("keyboard")
local shell = require("shell")
local serialization = require("serialization")
local tty = require("tty")
local unicode = require("unicode")

local args, opts = shell.parse(...)

if not component.isAvailable("modem") then
  io.stderr:write("未找到 modem 网卡组件\n")
  return 1
end
local modem = component.modem

local self_dir = fs.path(os.getenv("_") or "/ds_client.lua") or "/"
local json = dofile(fs.concat(self_dir, "json.lua"))

local SVR_PORT = tonumber(opts.port) or 12345
local RSP_PORT = SVR_PORT + 1
local svr_addr = opts.server

----------------------------------------------------------------------
-- 发现服务器(广播或手动指定)

if not svr_addr then
  io.write("正在发现服务器... ")
  modem.open(SVR_PORT)
  modem.broadcast(SVR_PORT, "PING")
  local deadline = computer.uptime() + 5
  while computer.uptime() < deadline do
    local ev = table.pack(event.pull(deadline - computer.uptime(), "modem_message"))
    if ev[1] == "modem_message" then
      local _, remote, port, dist, raw = ev[2], ev[3], ev[4], ev[5], ev[6]
      if port == SVR_PORT and type(raw) == "string" and raw:match("^DS_SVR ") then
        svr_addr = remote
        break
      end
    end
  end
  modem.close(SVR_PORT)
  if not svr_addr then
    io.stderr:write("未找到服务器, 请用 --server=<地址> 手动指定\n")
    return 1
  end
  print("找到: " .. svr_addr)
end

----------------------------------------------------------------------
-- AR 眼镜初始化

local ar = nil
if opts.ar then
  if component.isAvailable("glasses") then
    local factory = dofile(fs.concat(self_dir, "glasses_ui.lua"))
    ar = factory({
      player = opts.player,
      pm_limit = tonumber(opts["ar-pm-limit"]) or 300,
    })
    if not ar then io.stderr:write("AR 初始化失败\n") end
  else
    io.stderr:write("--ar 需要 glasses 组件, 已忽略\n")
  end
end

----------------------------------------------------------------------
-- 多玩家模式

local mp_mode = not not opts.mp
local mp_player = opts.player or opts["mp-player"]
if mp_mode and not mp_player then
  if component.isAvailable("glasses") then
    local bound = {component.glasses.getBindPlayers()}
    mp_player = bound[1]
  end
  if not mp_player then
    io.write("多人模式 - 请输入你的名字: ")
    mp_player = io.read("l")
    if mp_player then mp_player = mp_player:gsub("^%s+",""):gsub("%s+$","") end
    if not mp_player or #mp_player == 0 then
      io.stderr:write("未输入名字, 退出\n"); return 1
    end
  end
  if ar then ar.setPlayer(mp_player) end
  print("当前玩家: " .. mp_player .. "  用 /nick 新名字 切换")
end

----------------------------------------------------------------------
-- 会话

local sid = string.format("%08x-%04x", math.random(1,2^28), math.random(1,2^16))
modem.open(RSP_PORT)

local function sendSvr(obj)
  obj.sid = sid
  obj.rport = RSP_PORT
  modem.send(svr_addr, SVR_PORT, json.encode(obj))
end

----------------------------------------------------------------------
-- 工具执行(客户端侧, 因为组件在客户端)

local approve_all = not not opts.yes

local function runTool(name, args_text)
  local params = {}
  if args_text and #args_text > 0 then
    pcall(function() params = json.decode(args_text) or {} end)
  end
  local result, err = nil, nil

  if name == "oc_list" then
    local list = {}
    for address, ctype in component.list(params.filter) do
      list[#list+1] = {address=address, type=ctype}
    end
    result = list

  elseif name == "oc_methods" then
    local spec = params.component or ""
    local address, ctype
    for a, t in component.list() do
      if a:sub(1,#spec)==spec then address,ctype=a,t break end
    end
    if not address then address, ctype = component.list(spec, true)() end
    if not address then address, ctype = component.list(spec)() end
    if address then
      local methods = component.methods(address) or {}
      local docs = {}
      for m in pairs(methods) do
        docs[m] = select(2, pcall(component.doc, address, m)) or true
      end
      result = {address=address, type=ctype, methods=docs}
    else
      err = "component not found: " .. spec
    end

  elseif name == "oc_invoke" then
    local spec = params.component or ""
    local method = params.method
    local call_args = params.args
    if type(call_args) ~= "table" then call_args = {} end
    local address
    for a, t in component.list() do
      if a:sub(1,#spec)==spec then address=t; break end
    end
    if not address then address = component.list(spec, true)() end
    if not address then address = component.list(spec)() end
    if address then
      -- 确认门
      if not approve_all then
        io.write(string.format("\27[35m[确认] 执行 %s.%s ? [y/N/a] \27[0m", spec, tostring(method)))
        local answer = io.read("l")
        if not answer then err = "user denied"
        else
          answer = answer:gsub("%s",""):lower()
          if answer == "a" then approve_all = true
          elseif answer ~= "y" then err = "user denied" end
        end
      end
      if not err then
        local ok, res = pcall(component.invoke, address, tostring(method),
          table.unpack(call_args, 1, #call_args))
        if ok then result = res else err = tostring(res) end
      end
    else
      err = "component not found: " .. spec
    end

  elseif skills[name] then
    -- 服务器侧 skill 也会转发到客户端执行
    local skill = skills[name]
    if skill then
      local ok, res = pcall(skill.run, params)
      if ok then result = res else err = tostring(res) end
    else
      err = "unknown tool: " .. name
    end
  else
    err = "unknown tool: " .. name
  end

  if err then
    sendSvr({type="tool_result", cid=params._cid or "", error=err})
  else
    local r = type(result)=="string" and result or json.encode(result)
    sendSvr({type="tool_result", cid=params._cid or "", result=r})
  end
end

-- 加载本地 skill(与服务器 skill 合并, 用于 oc_invoke 之外的定制工具)
local skills = {}
local skills_dir = fs.concat(self_dir, "skills")
if fs.isDirectory(skills_dir) then
  for file in fs.list(skills_dir) do
    if file:match("%.lua$") then
      local ok, defs = pcall(dofile, fs.concat(skills_dir, file))
      if ok and type(defs)=="table" then
        if defs.name then defs={defs} end
        for _, def in ipairs(defs) do
          if type(def)=="table" and def.name and def.run then
            skills[def.name] = def
          end
        end
      end
    end
  end
end

----------------------------------------------------------------------
-- 接收服务器响应(嵌套事件循环)

local function recvLoop(deadline)
  while computer.uptime() < deadline do
    local ev = table.pack(event.pull(0.2, "modem_message"))
    if ev[1] == "modem_message" then
      local _, remote, port, dist, raw = ev[2], ev[3], ev[4], ev[5], ev[6]
      if remote == svr_addr and port == RSP_PORT and type(raw) == "string" then
        local msg = json.decode(raw)
        if not msg then
          -- 无效 JSON, 忽略
        elseif msg.type == "chunk" then
          io.write(msg.text or "")
          if ar then ar.feed(msg.text or "") end
        elseif msg.type == "done" then
          io.write("\n")
          local full_len = tonumber(msg.full_len) or 0
          if ar then ar.finishReply("") ar.status("空闲") end
          if full_len > 0 and ar then
            -- 超长回复走 PM(客户端侧有眼镜)
          end
          return "done"
        elseif msg.type == "tool_req" then
          -- 服务器要求执行工具
          local cid, tool_name, tool_args = msg.cid, msg.name, msg.args
          io.write(string.format("\27[35m[工具] %s %s\27[0m\n", tostring(tool_name), tostring(tool_args or "")))
          if ar then ar.toolLine(tostring(tool_name) .. " " .. tostring(tool_args or "")) end
          if tool_args then
            local params = {}
            pcall(function() params = json.decode(tool_args) or {} end)
            params._cid = cid  -- 回传 call id
            runTool(tool_name, json.encode(params))
          else
            runTool(tool_name, json.encode({_cid = cid}))
          end
          -- 继续接收(可能有更多 tool_req 或 done)
        elseif msg.type == "tool_wait" then
          -- 服务器等待工具结果, 不做任何事
        elseif msg.type == "error" then
          io.stderr:write("错误: " .. tostring(msg.msg or "") .. "\n")
          if ar then ar.error(msg.msg or "") end
          return "error"
        elseif msg.type == "status" then
          if ar then ar.status(msg.text or "") end
        end
      end
    end
  end
  return "timeout"
end

----------------------------------------------------------------------
-- 交互循环

local modelf = opts.model or "deepseek-chat"

if #args > 0 then
  -- 单次提问
  local text = table.concat(args, " ")
  if mp_player and #mp_player > 0 then text = "[" .. mp_player .. "] " .. text end
  sendSvr({type="chat", player=mp_player, msg=text})
  local result = recvLoop(computer.uptime() + 120)
  if ar then ar.close() end
  modem.close(RSP_PORT)
  return result == "done" and 0 or 1
end

print(string.format("DeepSeek 客户端 (%s)  服务器: %s  退出: exit",
  modelf, svr_addr))
while true do
  -- 读取输入
  local line
  if mp_mode then
    local captured = nil
    event.listen("key_down", function(_,_,_,_,player)
      if player and #player > 0 and not player:match("^%x+%-%x+%-") then
        captured = player; return false
      end
    end)
    io.write(string.format("\27[32m[%s] 你> \27[0m", mp_player or "?"))
    line = io.read("l")
    if captured then mp_player = captured; if ar then ar.setPlayer(mp_player) end end
  else
    io.write("\27[32m你> \27[0m")
    line = io.read("l")
  end

  if not line then print(); break end
  line = line:gsub("^%s+",""):gsub("%s+$","")
  if line == "exit" or line == "quit" then break
  elseif line == "/clear" then
    sendSvr({type="control", cmd="clear"})
    print("(上下文已清空)")
  elseif line:match("^/nick%s+") then
    local nn = line:match("^/nick%s+(.+)$")
    if nn and #nn > 0 then mp_player = nn; if ar then ar.setPlayer(mp_player) end
      print("当前玩家: " .. mp_player) end
  elseif #line > 0 then
    io.write("\27[33mAI> \27[0m")
    if mp_player then line = "[" .. mp_player .. "] " .. line end
    if ar then ar.userLine(line, mp_player) ar.status("思考中...") end
    sendSvr({type="chat", player=mp_player, msg=line})
    recvLoop(computer.uptime() + 300)
  end
end

if ar then ar.close() end
modem.close(RSP_PORT)

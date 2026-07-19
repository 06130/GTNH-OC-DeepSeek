-- ds_server.lua: DeepSeek 后端服务(跑在服务器上, 需 modem + internet)
-- 监听 modem 端口, 接收客户端请求, 调用 DeepSeek API, 流式回传;
-- tool_calls 转发给客户端执行, 结果回灌后继续推理。
--
-- 用法:
--   ds_server                      在默认端口 12345 启动
--   ds_server --port=12346         自定义端口
--   ds_server --max-sessions=5     最大并发会话数
--
-- 依赖: json.lua + deepseek.cfg + skills/(可选)

local component = require("component")
local computer = require("computer")
local event = require("event")
local fs = require("filesystem")
local internet = require("internet")
local serialization = require("serialization")
local shell = require("shell")

local args, opts = shell.parse(...)
local PORT = tonumber(opts.port) or 12345
local MAX_SESSIONS = tonumber(opts["max-sessions"]) or 8

-- 路径
local self_dir = fs.path(os.getenv("_") or "/ds_server.lua") or "/"

-- 检查必需组件
if not component.isAvailable("modem") then
  io.stderr:write("未找到 modem 网卡组件\n")
  return 1
end
if not component.isAvailable("internet") then
  io.stderr:write("未找到 internet 卡组件\n")
  return 1
end
local modem = component.modem
local json = dofile(fs.concat(self_dir, "json.lua"))

----------------------------------------------------------------------
-- 配置与 skill

local function loadConfig()
  local f = io.open(fs.concat(self_dir, "deepseek.cfg"))
  if not f then return {} end
  local data = f:read("*a"); f:close()
  return serialization.unserialize(data) or {}
end
local cfg = loadConfig()
if not cfg.key then
  io.stderr:write("未配置 API key, 请先在 " .. self_dir .. "deepseek.cfg 中设置 key\n")
  return 1
end
local url = cfg.url or "https://api.deepseek.com/chat/completions"
local model = cfg.model or "deepseek-chat"
local temperature = cfg.temperature
local ctx_dir = cfg.context_path  -- 非 nil 则上下文落盘而非存内存

-- skill 加载(同 deepseek.lua)
local TOOLS = {
  {type="function",["function"]={name="oc_list",description="列出组件",
    parameters={type="object",properties={filter={type="string"}},required={}}}},
  {type="function",["function"]={name="oc_methods",description="查组件方法",
    parameters={type="object",properties={component={type="string"}},required={"component"}}}},
  {type="function",["function"]={name="oc_invoke",description="调用组件方法",
    parameters={type="object",properties={
      component={type="string"},method={type="string"},
      args={type="array",items={type={"string","number","boolean"}}}
    },required={"component","method"}}}},
}
local skills = {}
local skill_prompts = {}
local skills_dir = fs.concat(self_dir, "skills")
if fs.isDirectory(skills_dir) then
  for file in fs.list(skills_dir) do
    if file:match("%.lua$") then
      local ok, defs = pcall(dofile, fs.concat(skills_dir, file))
      if ok and type(defs) == "table" then
        if defs.name then defs = {defs} end
        for _, def in ipairs(defs) do
          if type(def) == "table" and type(def.name) == "string"
             and type(def.run) == "function" and not skills[def.name] then
            skills[def.name] = def
            TOOLS[#TOOLS+1] = {type="function",["function"]={
              name=def.name,description=tostring(def.description or def.name),
              parameters=def.parameters}}
            if type(def.prompt) == "string" and #def.prompt > 0 then
              skill_prompts[#skill_prompts+1] = def.prompt
            end
          end
        end
      end
    end
  end
end

-- 系统提示词
local base_system = cfg.system
if not base_system then
  local f = io.open(fs.concat(self_dir, "system.txt"))
  if f then base_system = f:read("*a"); f:close() end
end
if not base_system then
  base_system = "你是运行在 Minecraft OpenComputers 模组的 OpenOS 电脑上的助手。你可以用工具操作组件。谨慎执行有副作用的操作, 回答用中文。"
end
if #skill_prompts > 0 then
  base_system = base_system .. "\n" .. table.concat(skill_prompts, "\n")
end

----------------------------------------------------------------------
-- API 调用(流式, 通过 callback 逐片输出)

local function apiError(body)
  local obj = json.decode(body or "")
  local msg = obj and obj.error and obj.error.message
  return msg or (body and #body > 0 and body:sub(1,200)) or "empty response"
end

local function chat(messages, onChunk)
  local body = json.encode({
    model=model, messages=messages, stream=true, temperature=temperature,
    tools=TOOLS,
  })
  local headers = {
    ["Content-Type"]="application/json",
    ["Authorization"]="Bearer " .. cfg.key,
  }
  local ok, handle = pcall(internet.request, url, body, headers)
  if not ok then return nil, tostring(handle) end

  local buffer = ""
  local content = {}
  local calls = {} -- tool_calls accumulator

  local ok2, err2 = pcall(function()
    for chunk in handle do
      buffer = buffer .. chunk
      while true do
        local line, rest = buffer:match("^(.-)\r?\n(.*)$")
        if not line then break end; buffer = rest
        local payload = line:match("^data:%s*(.*)")
        if payload == "[DONE]" then return end
        if payload and #payload > 0 then
          local obj = json.decode(payload)
          local choice = obj and obj.choices and obj.choices[1]
          local delta = choice and choice.delta
          if delta then
            local c = delta.content
            if c and #c > 0 then
              content[#content+1] = c
              onChunk({type="chunk", text=c})
            end
            for _, tc in ipairs(delta.tool_calls or {}) do
              local i = (tc.index or 0) + 1
              local cur = calls[i]
              if not cur then
                cur = {id=tc.id,type="function",["function"]={name="",arguments=""}}
                calls[i]=cur
              end
              if tc.id then cur.id = tc.id end
              local f = tc["function"]
              if f then
                if f.name then cur["function"].name = cur["function"].name .. f.name end
                if f.arguments then cur["function"].arguments = cur["function"].arguments .. f.arguments end
              end
            end
          end
        end
      end
    end
  end)
  if not ok2 then return nil, tostring(err2) end

  local tool_calls = nil
  if calls[1] then
    tool_calls = {}
    for i = 1, #calls do tool_calls[i] = calls[i] end
  end
  local full_text = table.concat(content)
  return {content=full_text, tool_calls=tool_calls}
end

----------------------------------------------------------------------
-- 上下文落盘(context_path 非 nil 时启用)

local function ctxPath(sid)
  return fs.concat(ctx_dir, sid .. ".ctx")
end

local function saveSession(sid, hist)
  if not ctx_dir then return false end
  pcall(function() fs.makeDirectory(ctx_dir) end)
  local f, why = io.open(ctxPath(sid), "w")
  if not f then return false, why end
  f:write(serialization.serialize(hist))
  f:close()
  return true
end

local function loadSession(sid)
  if not ctx_dir then return nil end
  local f = io.open(ctxPath(sid), "r")
  if not f then return nil end
  local data = f:read("*a"); f:close()
  return serialization.unserialize(data)
end

local function dropSession(sid)
  if not ctx_dir then return end
  pcall(function() fs.remove(ctxPath(sid)) end)
end

----------------------------------------------------------------------
-- 会话管理

local sessions = {}
local function getSession(sid, player)
  if not sessions[sid] then
    -- 只限制新建; 已有会话可重连(上下文可能在磁盘)
    local active = 0
    for _ in pairs(sessions) do active = active + 1 end
    if active >= MAX_SESSIONS then return nil end
    sessions[sid] = {player=player, created=computer.uptime()}
  end
  local s = sessions[sid]
  -- 若上下文已落盘释放, 重新从磁盘加载
  if not s.history then
    local hist = nil
    if ctx_dir then hist = loadSession(sid) end
    s.history = hist or {{role="system", content=base_system}}
  end
  if player and #player > 0 then s.player = player end
  return s
end

local function releaseSession(sid)
  -- 请求处理完后: 落盘(若有路径)并释放内存
  local s = sessions[sid]
  if not s then return end
  if ctx_dir then
    saveSession(sid, s.history)
    s.history = nil  -- 释放内存中的历史
    s.dirty = false
  end
end

local function trimHistory(s)
  local h = s.history
  local first = (h[1] and h[1].role=="system") and 2 or 1
  while #h > 24 do table.remove(h, first) end
  while h[first] and (h[first].role=="tool"
        or (h[first].role=="assistant" and h[first].tool_calls)) do
    table.remove(h, first)
  end
end

-- 清理过期会话(>30min)及对应磁盘文件
local function reapSessions()
  local now = computer.uptime()
  for sid, s in pairs(sessions) do
    if now - s.created > 1800 then
      sessions[sid] = nil
      dropSession(sid)
    end
  end
end

----------------------------------------------------------------------
-- 主循环: 处理客户端消息

local function sendJson(addr, rport, obj)
  modem.send(addr, rport, json.encode(obj))
end

modem.open(PORT)
print(string.format("ds_server 已启动, 监听端口 %d (model=%s)", PORT, model))

-- 定期清理
local lastReap = computer.uptime()

while true do
  local ev = table.pack(event.pull(2, "modem_message"))
  if ev[1] == "modem_message" then
    local _, remoteAddr, port, dist, raw = ev[2], ev[3], ev[4], ev[5], ev[6]
    if port == PORT and type(raw) == "string" then
      if raw == "PING" then
        modem.send(remoteAddr, PORT, "DS_SVR " .. computer.address())
      elseif raw:match("^DS_SVR ") then
        -- 另一个服务端的响应, 忽略
        else
          local ok, msg = pcall(json.decode, raw)
          if not ok or type(msg) ~= "table" or not msg.type then
            -- 无效消息, 跳过
            do end
          elseif msg.type == "chat" then
          local sid, player, text, rport = msg.sid, msg.player, msg.msg, msg.rport
          if type(sid) ~= "string" or type(text) ~= "string" then
          sendJson(remoteAddr, rport or PORT, {type="error", sid=sid or "", msg="invalid message"})
          else
          local s = getSession(sid, player)
          if not s then
          sendJson(remoteAddr, rport or PORT, {type="error", sid=sid, msg="会话数已满"})
          else
          if player and #player > 0 then s.player = player end
          s.history[#s.history+1] = {role="user", content=text}
          local resp, why = chat(s.history, function(out)
          sendJson(remoteAddr, rport or PORT, {
          type=out.type, sid=sid, text=out.text})
            end)
            if not resp then
              sendJson(remoteAddr, rport or PORT, {type="error", sid=sid, msg=tostring(why)})
            elseif resp.tool_calls then
              s.history[#s.history+1] = {role="assistant", content=resp.content or "",
                tool_calls=resp.tool_calls}
              -- 逐个转发 tool_call 给客户端执行
              for _, tc in ipairs(resp.tool_calls) do
                local f = tc["function"] or {}
                sendJson(remoteAddr, rport or PORT, {
                  type="tool_req", sid=sid, cid=tc.id,
                  name=f.name or "", args=f.arguments or ""})
              end
              sendJson(remoteAddr, rport or PORT, {type="tool_wait", sid=sid})
            else
              s.history[#s.history+1] = {role="assistant", content=resp.content or ""}
              trimHistory(s)
              sendJson(remoteAddr, rport or PORT, {
                type="done", sid=sid, full_len=#(resp.content or "")})
              releaseSession(sid)
            end
          end
        end
      elseif msg.type == "tool_result" then
        local sid, cid, result, err = msg.sid, msg.cid, msg.result, msg.error
        local s = sessions[sid]
        if s then
          if err then
            s.history[#s.history+1] = {role="tool", tool_call_id=cid, content=err}
          else
            s.history[#s.history+1] = {role="tool", tool_call_id=cid,
              content=type(result)=="string" and result or json.encode(result)}
          end
          -- 继续推理
          local resp, why = chat(s.history, function(out)
            sendJson(remoteAddr, rport or PORT, {
              type=out.type, sid=sid, text=out.text})
          end)
          if not resp then
            sendJson(remoteAddr, rport or PORT, {type="error", sid=sid, msg=tostring(why)})
          elseif resp.tool_calls then
            s.history[#s.history+1] = {role="assistant", content=resp.content or "",
              tool_calls=resp.tool_calls}
            for _, tc in ipairs(resp.tool_calls) do
              local f = tc["function"] or {}
              sendJson(remoteAddr, rport or PORT, {
                type="tool_req", sid=sid, cid=tc.id,
                name=f.name or "", args=f.arguments or ""})
            end
            sendJson(remoteAddr, rport or PORT, {type="tool_wait", sid=sid})
          else
            s.history[#s.history+1] = {role="assistant", content=resp.content or ""}
            trimHistory(s)
            sendJson(remoteAddr, rport or PORT, {
              type="done", sid=sid, full_len=#(resp.content or "")})
            releaseSession(sid)
          end
        end
      elseif msg.type == "control" then
        local sid, cmd, val = msg.sid, msg.cmd, msg.val
        local s = sessions[sid]
        if s and cmd == "clear" then
          s.history = {{role="system", content=base_system}}
          sendJson(remoteAddr, msg.rport or PORT, {type="status", sid=sid, text="上下文已清空"})
        end  -- msg.type == "control"
      end  -- if not ok or msg.type ~= table
      end  -- if raw == "PING" / elseif / else (PING handler)
    end  -- if port == PORT and type(raw)=="string"
  end  -- if ev[1] == "modem_message"
  if computer.uptime() - lastReap > 60 then
    reapSessions(); lastReap = computer.uptime()
  end
end  -- while true

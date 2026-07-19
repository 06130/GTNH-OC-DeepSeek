-- deepseek.lua: OpenOS 下的 DeepSeek API 聊天客户端(游戏内 / 模拟器通用)
-- 支持工具调用: AI 可通过 oc_list / oc_methods / oc_invoke 查询并直接操作
-- 本机连接的 OpenComputers 组件(红石、Adapter 外接设备等)。
--
-- 首次配置:
--   deepseek --setup sk-你的密钥          保存 API key(写入脚本同目录 deepseek.cfg)
--
-- 用法:
--   deepseek 你的问题                     单次提问
--   deepseek                              交互式多轮聊天(exit 退出, /clear 清上下文)
--
-- 选项:
--   --model=deepseek-chat|deepseek-reasoner   (默认 deepseek-chat)
--   --system="系统提示词"
--   --temp=1.3                                采样温度
--   --think                                   显示 reasoner 模型的思考过程
--   --no-stream                               关闭流式输出(整段返回)
--   --no-tools                                禁用组件工具调用(纯聊天)
--   --yes                                     跳过 oc_invoke 执行确认(危险)
--   --ar                                      AR 眼镜对话模式(需 glasses 组件)
--   --mp                                      多玩家模式(终端共用, 自动识别打字者)
--   --mp-player=名字                           多玩家模式下指定当前玩家(初始值)
--   --player=名字                              私聊目标玩家(默认第一个佩戴者)
--   --url=https://...                         自定义 API 网关地址
--
-- 外部提示词(优先级从高到低):
--   --system="文本" | --system=@文件路径 | cfg.system_file | cfg.system
--   | 脚本同目录 system.txt(存在则自动加载) | 内置默认提示词
--
-- 外部 skill: 把 lua 文件放进脚本同目录的 skills/ 即自动挂载为 AI 工具,
--   文件返回一个(或数组个)定义: {name=, description=, parameters=JSON Schema,
--   run=function(params) ... end, confirm=true 需确认, prompt="追加系统提示词"}
--   参考 skills/demo.lua。
--
-- 工具确认: AI 请求执行组件方法时会提示 [y/N/a], y=执行 N=拒绝 a=后续全部允许。
-- 中断: 回答过程中用硬中断(模拟器 Ctrl+\ / 游戏内 Ctrl+Alt+C)终止。

local component = require("component")
local computer = require("computer")
local event = require("event")
local fs = require("filesystem")
local internet = require("internet")
local keyboard = require("keyboard")
local serialization = require("serialization")
local shell = require("shell")
local tty = require("tty")
local unicode = require("unicode")

local args, opts = shell.parse(...)

if not component.isAvailable("internet") then
  io.stderr:write("未找到 internet 卡组件\n")
  return 1
end

local self_path = os.getenv("_") or "/mnt/d15/deepseek.lua"
local script_dir = fs.path(self_path) or "/"
local json = dofile(fs.concat(script_dir, "json.lua"))
local config_path = fs.concat(script_dir, "deepseek.cfg")

----------------------------------------------------------------------------
-- 配置

local function loadConfig()
  local f = io.open(config_path)
  if not f then return {} end
  local data = f:read("*a")
  f:close()
  return serialization.unserialize(data) or {}
end

local function saveConfig(cfg)
  local f, why = io.open(config_path, "w")
  if not f then return nil, why end
  f:write(serialization.serialize(cfg))
  f:close()
  return true
end

local cfg = loadConfig()

if opts.setup then
  local key = type(opts.setup) == "string" and opts.setup or args[1]
  if not key or not key:match("^sk%-") then
    io.stderr:write("用法: deepseek --setup sk-你的密钥\n")
    return 1
  end
  cfg.key = key
  local ok, why = saveConfig(cfg)
  if not ok then
    io.stderr:write("配置写入失败: " .. tostring(why) .. "\n")
    return 1
  end
  print("API key 已保存到 " .. config_path)
  print("注意: 密钥为明文存储, 多人服务器上请自行评估风险")
  return 0
end

if not cfg.key then
  io.stderr:write("尚未配置 API key, 先运行: deepseek --setup sk-你的密钥\n")
  return 1
end

local url = opts.url or cfg.url or "https://api.deepseek.com/chat/completions"
local model = opts.model or cfg.model or "deepseek-chat"
local temperature = tonumber(opts.temp)
local tools_enabled = not opts["no-tools"]

----------------------------------------------------------------------------
-- OC 组件工具

local TOOLS = {
  {type = "function", ["function"] = {
    name = "oc_list",
    description = "列出本机所有已连接的 OpenComputers 组件(地址/类型/是否 primary)",
    parameters = {type = "object", properties = {
      filter = {type = "string", description = "可选, 按类型子串过滤, 如 redstone"},
    }, required = {}},
  }},
  {type = "function", ["function"] = {
    name = "oc_methods",
    description = "查看某个组件的全部方法及签名文档, 调用方法前先用它确认参数",
    parameters = {type = "object", properties = {
      component = {type = "string", description = "组件类型(如 gpu)或地址前缀"},
    }, required = {"component"}},
  }},
  {type = "function", ["function"] = {
    name = "oc_invoke",
    description = "调用组件的方法并返回结果, 支持有副作用的操作(需用户确认)",
    parameters = {type = "object", properties = {
      component = {type = "string", description = "组件类型(如 redstone)或地址前缀"},
      method = {type = "string", description = "方法名"},
      args = {type = "array", description = "参数列表, 按方法签名顺序",
              items = {type = {"string", "number", "boolean"}}},
    }, required = {"component", "method"}},
  }},
}

-- 外部 skill: skills/*.lua 挂载为额外工具
local skills = {}
local skill_prompts = {}
if tools_enabled then
  local skills_dir = fs.concat(script_dir, "skills")
  if fs.isDirectory(skills_dir) then
    for file in fs.list(skills_dir) do
      if file:match("%.lua$") then
        local ok, defs = pcall(dofile, fs.concat(skills_dir, file))
        if not ok then
          io.stderr:write("[skill] 加载失败 " .. file .. ": " .. tostring(defs) .. "\n")
        elseif type(defs) ~= "table" then
          io.stderr:write("[skill] " .. file .. " 未返回定义表\n")
        else
          if defs.name then defs = {defs} end
          for _, def in ipairs(defs) do
            if type(def) ~= "table" or type(def.name) ~= "string"
               or type(def.run) ~= "function" then
              io.stderr:write("[skill] " .. file .. " 存在无效定义(需 name+run)\n")
            elseif skills[def.name] or def.name:match("^oc_") then
              io.stderr:write("[skill] 跳过重名工具 " .. def.name .. "\n")
            else
              skills[def.name] = def
              TOOLS[#TOOLS + 1] = {type = "function", ["function"] = {
                name = def.name,
                description = tostring(def.description or def.name),
                parameters = def.parameters,
              }}
              if type(def.prompt) == "string" and #def.prompt > 0 then
                skill_prompts[#skill_prompts + 1] = def.prompt
              end
            end
          end
        end
      end
    end
  end
end

local approve_all = not not opts.yes

-- AR 眼镜对话窗
local ar = nil
if opts.ar then
  if component.isAvailable("glasses") then
    local factory = dofile(fs.concat(script_dir, "glasses_ui.lua"))
    local err
    ar, err = factory({
      player = opts.player,
      pm_limit = tonumber(opts["ar-pm-limit"]) or cfg.ar_pm_limit or 300,
    })
    if not ar then
      io.stderr:write("AR 初始化失败: " .. tostring(err) .. "\n")
    end
  else
    io.stderr:write("--ar 需要 glasses 组件, 已忽略\n")
  end
end

local function resolveComponent(spec)
  for address, ctype in component.list() do
    if address:sub(1, #spec) == spec then return address, ctype end
  end
  local exact = component.list(spec, true)()
  if exact then return exact, spec end
  local address, ctype = component.list(spec)()
  return address, ctype
end

-- 尽力把任意 Lua 值转成 JSON 文本(失败退回 serialization)
local function toolContent(value)
  local ok, s = pcall(json.encode, value)
  if not ok then
    ok, s = pcall(serialization.serialize, value)
    if not ok then s = tostring(value) end
  end
  if #s > 2000 then
    s = s:sub(1, 2000) .. '..."(已截断)'
  end
  return s
end

local function sanitize(value, depth)
  local tv = type(value)
  if tv == "table" then
    if (depth or 0) >= 4 then return "..." end
    local out = {}
    for k, v in pairs(value) do
      out[tostring(k)] = sanitize(v, (depth or 0) + 1)
    end
    -- 纯数组还原为数组
    local arr, n = {}, 0
    for k in pairs(value) do n = n + 1 end
    if n == #value then
      for i = 1, #value do arr[i] = sanitize(value[i], (depth or 0) + 1) end
      return arr
    end
    return out
  elseif tv == "string" or tv == "number" or tv == "boolean" or tv == "nil" then
    return value
  end
  return tostring(value)
end

local function confirmInvoke(desc)
  if approve_all then return true end
  io.write("\27[35m[确认] 执行 " .. desc .. " ? [y/N/a] \27[0m")
  local answer = io.read("l")
  if not answer then return false end
  answer = answer:gsub("%s", ""):lower()
  if answer == "a" then
    approve_all = true
    return true
  end
  return answer == "y"
end

local function runTool(name, arg_text)
  local ok, params = pcall(json.decode, arg_text or "")
  if not ok or type(params) ~= "table" then params = {} end

  if name == "oc_list" then
    local list = {}
    for address, ctype in component.list(params.filter) do
      list[#list + 1] = {
        address = address, type = ctype,
        primary = select(2, pcall(component.isPrimary, address)) == true or nil,
      }
    end
    return toolContent(list)

  elseif name == "oc_methods" then
    local address, ctype = resolveComponent(params.component or "")
    if not address then
      return toolContent({error = "component not found: " .. tostring(params.component)})
    end
    local methods = component.methods(address) or {}
    local docs = {}
    for m in pairs(methods) do
      local doc = select(2, pcall(component.doc, address, m))
      docs[m] = type(doc) == "string" and doc or true
    end
    return toolContent({address = address, type = ctype, methods = docs})

  elseif name == "oc_invoke" then
    local address, ctype = resolveComponent(params.component or "")
    if not address then
      return toolContent({error = "component not found: " .. tostring(params.component)})
    end
    local call_args = params.args
    if call_args == nil then call_args = {} end
    if type(call_args) ~= "table" then call_args = {call_args} end
    local desc = string.format("%s.%s(%s)", ctype, tostring(params.method),
      toolContent(call_args):sub(2, -2))
    if not confirmInvoke(desc) then
      print("\27[35m[已拒绝]\27[0m")
      return toolContent({error = "user denied execution"})
    end
    local result = table.pack(pcall(component.invoke, address, tostring(params.method),
      table.unpack(call_args, 1, #call_args)))
    if not result[1] then
      return toolContent({error = tostring(result[2])})
    end
    local values = {}
    for i = 2, result.n do
      values[#values + 1] = sanitize(result[i])
    end
    print(string.format("\27[35m[已执行] %s\27[0m", desc))
    return toolContent({result = values})
  end

  local skill = skills[name]
  if skill then
    if skill.confirm then
      local desc = string.format("skill %s(%s)", name, (arg_text or ""):sub(1, 120))
      if not confirmInvoke(desc) then
        print("[35m[已拒绝][0m")
        return toolContent({error = "user denied execution"})
      end
    end
    local ok, result = pcall(skill.run, params)
    if not ok then
      return toolContent({error = tostring(result)})
    end
    return toolContent(sanitize(result))
  end

  return toolContent({error = "unknown tool: " .. tostring(name)})
end

----------------------------------------------------------------------------
-- 请求

local function apiError(body)
  local obj = json.decode(body or "")
  local msg = obj and obj.error and obj.error.message
  return msg or (body and #body > 0 and body:sub(1, 200)) or "empty response"
end

-- 发送一轮请求; 流式模式边收边打印
-- 返回 {content=..., tool_calls=...} 或 nil, 错误信息
local function chat(messages)
  local body = json.encode({
    model = model,
    messages = messages,
    stream = not opts["no-stream"] or nil,
    temperature = temperature,
    tools = tools_enabled and TOOLS or nil,
  })
  local headers = {
    ["Content-Type"] = "application/json",
    ["Authorization"] = "Bearer " .. cfg.key,
  }

  local ok_req, handle = pcall(internet.request, url, body, headers)
  if not ok_req then
    return nil, tostring(handle)
  end

  if opts["no-stream"] then
    local buffer = ""
    local ok, err = pcall(function()
      for chunk in handle do buffer = buffer .. chunk end
    end)
    if not ok then return nil, tostring(err) end
    local obj = json.decode(buffer)
    local msg = obj and obj.choices and obj.choices[1] and obj.choices[1].message
    if not msg then return nil, apiError(buffer) end
    if ar then
      ar.feed(msg.content or "")
      ar.finishReply(msg.content)
    end
    if msg.reasoning_content and opts.think then
      io.write("\27[36m[思考] " .. msg.reasoning_content .. "\27[0m\n")
    end
    if msg.content and #msg.content > 0 then io.write(msg.content) end
    return {content = msg.content, tool_calls = msg.tool_calls}
  end

  local buffer = ""
  local content, thinking, done = {}, false, false
  local calls = {} -- index -> {id=, type="function", ["function"]={name=, arguments=}}

  local ok, err = pcall(function()
    for chunk in handle do
      buffer = buffer .. chunk
      while true do
        local line, rest = buffer:match("^(.-)\r?\n(.*)$")
        if not line then break end
        buffer = rest
        local payload = line:match("^data:%s*(.*)")
        if payload == "[DONE]" then
          done = true
          return
        elseif payload and #payload > 0 then
          local obj = json.decode(payload)
          local choice = obj and obj.choices and obj.choices[1]
          local delta = choice and choice.delta
          if delta then
            local r = delta.reasoning_content
            if r and #r > 0 and opts.think then
              if not thinking then io.write("\27[36m[思考] ") thinking = true end
              io.write(r)
            end
            local c = delta.content
            if c and #c > 0 then
              if thinking then io.write("\27[0m\n") thinking = false end
              io.write(c)
              content[#content + 1] = c
            if ar then ar.feed(c) end
            end
            for _, tc in ipairs(delta.tool_calls or {}) do
              local i = (tc.index or 0) + 1
              local cur = calls[i]
              if not cur then
                cur = {id = tc.id, type = "function",
                       ["function"] = {name = "", arguments = ""}}
                calls[i] = cur
              end
              if tc.id then cur.id = tc.id end
              local f = tc["function"]
              if f then
                if f.name then cur["function"].name = cur["function"].name .. f.name end
                if f.arguments then
                  cur["function"].arguments = cur["function"].arguments .. f.arguments
                end
              end
            end
          elseif obj and obj.error then
            error(obj.error.message or "API error", 0)
          end
        end
      end
    end
  end)
  if thinking then io.write("\27[0m\n") end
  if not ok then return nil, tostring(err) end

  local tool_calls = nil
  if calls[1] then
    tool_calls = {}
    for i = 1, #calls do tool_calls[i] = calls[i] end
  end

  if #content == 0 and not tool_calls and not done then
    return nil, apiError(buffer) -- 服务端没按 SSE 回复(通常是错误 JSON)
  end
  if ar and #content > 0 then ar.finishReply(table.concat(content)) end
  return {content = table.concat(content), tool_calls = tool_calls}
end

----------------------------------------------------------------------------
-- 会话

local history = {}
local system_prompt
do
  local text = opts.system or cfg.system
  local from_file = cfg.system_file
  if type(text) == "string" and text:sub(1, 1) == "@" then
    from_file, text = text:sub(2), nil
  end
  if not text and not from_file then
    local candidate = fs.concat(script_dir, "system.txt")
    if fs.exists(candidate) then from_file = candidate end
  end
  if from_file then
    local f = io.open(shell.resolve(from_file))
    if f then
      text = f:read("*a")
      f:close()
    else
      io.stderr:write("提示词文件读取失败: " .. tostring(from_file) .. "\n")
    end
  end
  if not text and tools_enabled then
    text = "你是运行在 Minecraft OpenComputers 模组的 OpenOS 电脑上的助手。" ..
      "你可以用工具操作这台电脑连接的组件: 先用 oc_list 查看有哪些组件, " ..
      "用 oc_methods 确认方法签名, 再用 oc_invoke 调用。谨慎执行有副作用的操作, 回答用中文。"
  end
  if #skill_prompts > 0 then
    text = (text and (text .. "\n") or "") .. table.concat(skill_prompts, "\n")
  end
  system_prompt = text
end
if type(system_prompt) == "string" and #system_prompt > 0 then
  history[#history + 1] = {role = "system", content = system_prompt}
end

local function trimHistory()
  -- 内存只有 2MB, 只保留最近的对话; 注意不能把 tool 消息与其配对的
  -- assistant(tool_calls) 拆散, 否则 API 会拒绝后续请求
  local first = (history[1] and history[1].role == "system") and 2 or 1
  while #history > 24 do
    table.remove(history, first)
  end
  while history[first] and (history[first].role == "tool"
        or (history[first].role == "assistant" and history[first].tool_calls)) do
    table.remove(history, first)
  end
end

local function ask(prompt)
  local base = #history
  if ar then ar.userLine(prompt) ar.status("思考中...") end
  history[#history + 1] = {role = "user", content = prompt}

  for _ = 1, 8 do -- 工具调用最多循环 8 轮
    local res, why = chat(history)
    if not res then
      while #history > base do table.remove(history) end -- 回滚, 保持上下文合法
      io.stderr:write("请求失败: " .. tostring(why) .. "\n")
      if ar then ar.error(tostring(why)) ar.status("出错") end
      return false
    end

    if res.tool_calls then
      history[#history + 1] = {role = "assistant", content = res.content or "",
                               tool_calls = res.tool_calls}
      for _, tc in ipairs(res.tool_calls) do
        if ar then
          local tf = tc["function"] or {}
          ar.toolLine(tostring(tf.name) .. " " .. tostring(tf.arguments or ""):sub(1, 60))
        end
        local f = tc["function"] or {}
        io.write(string.format("\27[35m[工具] %s %s\27[0m\n",
          tostring(f.name), tostring(f.arguments or "")))
        local output = runTool(f.name, f.arguments)
        history[#history + 1] = {role = "tool", tool_call_id = tc.id, content = output}
      end
    else
      history[#history + 1] = {role = "assistant", content = res.content or ""}
      trimHistory()
      if ar then ar.status("空闲") end
      io.write("\n")
      return true
    end
  end

  while #history > base do table.remove(history) end
  io.stderr:write("工具调用轮数超限(8), 已中止\n")
  return false
end

-- 多玩家模式: 自定义读取器(从 key_down 信号析出玩家名)
local mp_mode = not not opts.mp
local mp_player = opts.player or opts["mp-player"]

if #args > 0 then -- 单次提问
  local ok = ask(table.concat(args, " "))
  if ar then ar.status("空闲") ar.close() end
  return ok and 0 or 1
end

if mp_mode and not mp_player then
  -- AR 模式下优先从眼镜自动获取佩戴者, 跳过手动输入
  if component.isAvailable("glasses") then
    local bound = {component.glasses.getBindPlayers()}
    mp_player = bound[1]
  end
  if not mp_player then
    io.write("多人模式 - 请输入你的名字: ")
    mp_player = io.read("l")
    if mp_player then mp_player = mp_player:gsub("^%s+", ""):gsub("%s+$", "") end
  end
  if not mp_player or #mp_player == 0 then
    io.stderr:write("未输入名字, 退出\n")
    return 1
  end
  if ar then ar.setPlayer(mp_player) end
  print("当前玩家: " .. mp_player .. "  用 /nick 新名字 切换")
end

print(string.format("DeepSeek 聊天 (%s%s)%s  exit 退出 | /clear 清空上下文",
  model,
  tools_enabled and " +组件工具" or "",
  mp_mode and ("  玩家: " .. (mp_player or "?")) or ""))
while true do
  if mp_mode then
    -- 多玩家模式: 用一次性 key_down 监听器偷取玩家名,
    -- 然后退回到 io.read("l") 处理输入(保留完整的终端键盘体验)
    local captured = nil
    local capId = event.listen("key_down", function(_, _, char, code, player)
      if player and #player > 0 and not player:match("^%x+%-%x+%-") then
        captured = player
      end
      return false -- 一次性: 捕获后自动注销
    end)
    io.write(string.format("\27[32m[%s] 你> \27[0m", mp_player or "?"))
    local line = io.read("l")
    if captured then
      mp_player = captured
      if ar then ar.setPlayer(mp_player) end
    end
    if line == "exit" or line == "quit" then
      if ar then ar.close() end
      break
    elseif line == "/clear" then
      local keep = history[1] and history[1].role == "system" and history[1]
      history = keep and {keep} or {}
      print("(上下文已清空)")
    elseif line:match("^/nick%s+") then
      local newname = line:match("^/nick%s+(.+)$")
      if newname and #newname > 0 then
        mp_player = newname
        if ar then ar.setPlayer(mp_player) end
        print("当前玩家: " .. mp_player)
      end
    elseif #line > 0 then
      io.write("\27[33mAI> \27[0m")
      ask(line)
    end
  else
    -- 单玩家模式(原逻辑)
    io.write("\27[32m你> \27[0m")
    local line = io.read("l")
    if not line then
      print()
      break
    end
    line = line:gsub("^%s+", ""):gsub("%s+$", "")
    if line == "exit" or line == "quit" then
      if ar then ar.close() end
      break
    elseif line == "/clear" then
      local keep = history[1] and history[1].role == "system" and history[1]
      history = keep and {keep} or {}
      print("(上下文已清空)")
    elseif #line > 0 then
      io.write("\27[33mAI> \27[0m")
      ask(line)
    end
  end
end

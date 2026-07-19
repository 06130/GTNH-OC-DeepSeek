-- glasses_ui.lua v3: 与眼镜组件调用完全隔离
-- buffer 操作(push/feed)不再触发任何眼镜调用; 眼镜渲染单独节流,
-- 所有 widget 方法都经由 safe() 的 xpcall 封装, 任何异常只记日志不扩散。

return function(opts)
  local component = require("component")
  local computer = require("computer")
  local event = require("event")
  local tty = require("tty")
  local unicode = require("unicode")

  if not component.isAvailable("glasses") then
    return nil, "glasses 组件不可用"
  end
  local glasses = component.glasses

  opts = opts or {}
  local cfg = {
    width = opts.width or 48,
    lines = opts.lines or 10,
    pm_limit = opts.pm_limit or 300,
    player = opts.player,
    x = opts.x or 4, y = opts.y or 4,
  }

  -- 安全清理
  xpcall(function() glasses.removeAll() end, function() end)
  os.sleep(0.3)

  -- 冒烟: 创建一个临时 label 确认 glasses 组件内部状态正常
  local smoke_ok = false
  xpcall(function()
    local s = glasses.addTextLabel()
    if s then
      s.setText("")
      s.setPosition(0, 0)
      local id = s.getID()
      glasses.removeObject(id)
      smoke_ok = true
    end
  end, function() end)

  local ui = {}
  -- 如果冒烟失败, 只返回终端模式(无眼镜渲染但也不崩)
  local termOnly = not smoke_ok

  local buf = {}       -- {{text, color_rgb}, ...}
  local pending = ""   -- 流式未决
  local dirty = false  -- 自上次渲染后是否新增内容
  local last_render = 0

  local C_USER  = {0.4, 1.0, 0.4}
  local C_AI    = {1.0, 1.0, 1.0}
  local C_TOOL  = {1.0, 0.6, 1.0}
  local C_ERR   = {1.0, 0.3, 0.3}

  -- OC 原生 wtrunc 在 count 超过字符串总宽时抛 Java 异常, 必须先判宽
  local function wcut(s, width)
    if unicode.wlen(s) <= width then return s end
    return unicode.wtrunc(s, width + 1)
  end

  -- 所有眼镜操作都经 safe; 失败返回 false(不抛异常)
  local function safe(fn)
    local ok, a, b = xpcall(fn, function(e) end)
    return ok
  end

  -- 只创建 2 个 label
  local title, content
  safe(function()
    title = glasses.addTextLabel()
    if title then
      title.setPosition(cfg.x, cfg.y)
      title.setColor(0.3, 0.8, 1.0)
      title.setText("DeepSeek AR")
    end
  end)
  safe(function()
    content = glasses.addTextLabel()
    if content then
      content.setPosition(cfg.x, cfg.y + 12)
      content.setColor(1, 1, 1)
      content.setText("")
    end
  end)

  -- 渲染(眼镜调用在此发生; 每 0.35s 最多一次; 完全 noexcept)
  local function render(withPending)
    if termOnly or not content then return end
    dirty = false
    last_render = computer.uptime()
    safe(function()
      local parts = {}
      local start = math.max(1, #buf - cfg.lines + 1)
      for i = start, #buf do
        parts[#parts + 1] = buf[i][1]
      end
      if withPending and #pending > 0 then
        parts[#parts + 1] = pending
      end
      content.setText(table.concat(parts, "\n"))
    end)
  end

  -- 纯 Lua 的 buffer 操作(不碰眼镜)
  local function push(text, color)
    for raw in (text .. "\n"):gmatch("([^\n]*)\n") do
      local s = raw
      repeat
        local piece = wcut(s, cfg.width)
        if piece == "" and #s > 0 then piece = s end
        buf[#buf + 1] = {piece, color}
        s = s:sub(#piece + 1)
      until #s == 0
    end
    while #buf > cfg.lines * 5 do table.remove(buf, 1) end
    dirty = true
  end

  local function maybeRender(withPending)
    if dirty and computer.uptime() - last_render > 0.35 then
      render(withPending)
    end
  end

  function ui.status(text)
    if not title then return end
    safe(function()
      title.setText("DeepSeek AR  |  " .. tostring(text))
    end)
  end

  function ui.userLine(text, player)
    local who = player or cfg.mp_player
    local prefix = (who and #who > 0) and ("[" .. who .. "] 你> ") or "你> "
    push(prefix .. tostring(text), C_USER)
    render(false)  -- userLine 立即刷新(重要: 让用户看到输入已被记录)
  end

  function ui.toolLine(text)
    push("[工具] " .. tostring(text), C_TOOL)
    maybeRender(false)
  end

  function ui.error(text)
    push("错误: " .. tostring(text), C_ERR)
    render(false)
  end

  function ui.feed(chunk)
    pending = pending .. tostring(chunk)
    while true do
      local line, rest = pending:match("^(.-)\n(.*)$")
      if not line then break end
      push(line, C_AI)
      pending = rest
    end
    while unicode.wlen(pending) > cfg.width do
      local piece = wcut(pending, cfg.width)
      push(piece, C_AI)
      pending = pending:sub(#piece + 1)
    end
    maybeRender(#pending > 0)
  end

  local function pmForward(full)
    local target = cfg.player or ({glasses.getBindPlayers()})[1]
    if not target then return end
    -- 按字节安全切割(Minecraft 聊天上限 256, 前缀 ~10 字节, 留 240)
    local function byteCut(s, maxBytes)
      if #s <= maxBytes then return s end
      local len = unicode.len(s)
      local lo, hi = 0, len
      while lo < hi do
        local mid = math.ceil((lo + hi) / 2)
        if #unicode.sub(s, 1, mid) <= maxBytes then lo = mid
        else hi = mid - 1 end
      end
      local result = unicode.sub(s, 1, lo)
      return #result > 0 and result or unicode.sub(s, 1, 1) -- 至少保一个字符
    end
    local pieces = {}
    local s = full
    while #s > 0 do
      local maxb = #pieces == 0 and 230 or 240  -- 首段保持和终端可见区域一致
      local piece = byteCut(s, maxb)
      pieces[#pieces + 1] = piece
      s = s:sub(#piece + 1)
      if #s == 0 then break end
    end
    for i, piece in ipairs(pieces) do
      -- Minecraft 聊天不支持换行, 改为空格防止消息被吞
      local flat = piece:gsub("\n", "  "):gsub("\r", "")
      safe(function()
        glasses.sendMessageTo(target, string.format("[AI %d/%d] %s", i, #pieces, flat))
      end)
      os.sleep(0.06)
    end
    ui.status(string.format("全文已私聊 %s (%d 段)", target, #pieces))
    return #pieces
  end

  function ui.finishReply(full)
    if #pending > 0 then
      push(pending, C_AI)
      pending = ""
    end
    render(false)
    if full and #full > cfg.pm_limit then
      pmForward(full)
    end
  end

  -- 聊天事件桥接
  local bridged = {}
  local function onChatEvent(name, ...)
    local args = table.pack(...)
    local message
    for i = 1, args.n do
      local v = args[i]
      if type(v) == "string" and #v > 0 and not v:match("^%x+%-%x+%-") then
        if not message or #v > #message then message = v end
      end
    end
    if message then
      computer.pushSignal("clipboard", tty.keyboard(), message .. "\n", "glasses")
    end
  end
  for _, name in ipairs({"glasses_chat_command", "chat_command",
                         "glasses_chat_message", "glasses_command"}) do
    safe(function()
      event.listen(name, onChatEvent)
      bridged[#bridged + 1] = name
    end)
  end

  function ui.close()
    for _, name in ipairs(bridged) do
      pcall(event.ignore, name, onChatEvent)
    end
    ui.status("会话已结束")
  end

  if termOnly then
    io.stderr:write("[AR] 眼镜组件冒烟测试失败, 降级为纯终端模式\n")
  end
  ui.status("已连接: " .. (({glasses.getBindPlayers()})[1] or "?"))
  function ui.setPlayer(name) cfg.mp_player = name end
  return ui
end

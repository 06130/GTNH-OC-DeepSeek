-- network.lua: modem 网卡 + relay 中继器操作工具
-- 依赖: modem 组件(网卡), relay 组件(无线中继器, 可选)
-- 所有写操作需确认(confirm=true), 只读操作自动执行

local component = require("component")

local function withModem(fn)
  if not component.isAvailable("modem") then
    return {error = "modem 网卡不可用"}
  end
  return fn(component.modem)
end

local function withRelay(fn)
  if not component.isAvailable("relay") then
    return {error = "relay 中继器不可用"}
  end
  return fn(component.relay)
end

return {
  -- modem: 查看网络状态
  {
    name = "net_status",
    description = "查看 modem 网卡状态(已打开端口/有线无线/最大包大小/唤醒消息)",
    run = function()
      return withModem(function(m)
        local ports = {}
        -- 扫描常用端口范围
        for p = 1, 256 do
          if m.isOpen(p) then ports[#ports + 1] = p end
        end
        if #ports == 0 then
          -- 快速扫描: 只报告打开的(实际上 OC 需要逐个检查)
          for _, p in ipairs({12345, 12346, 80, 8080, 22, 21, 25565}) do
            if m.isOpen(p) then ports[#ports + 1] = p end
          end
        end
        return {
          wired = m.isWired(),
          wireless = m.isWireless(),
          max_packet = m.maxPacketSize(),
          wake_msg = m.getWakeMessage(),
          open_ports = ports,
        }
      end)
    end,
    prompt = "本机装有 modem 网卡, 可用 net_* 工具进行网络通信。",
  },
  -- modem: 打开端口
  {
    name = "net_open",
    description = "打开 modem 端口以监听网络消息, 返回是否成功",
    confirm = true,
    parameters = {type = "object", properties = {
      port = {type = "number", description = "端口号(1-65535)"},
    }, required = {"port"}},
    run = function(p)
      return withModem(function(m)
        local ok = m.open(p.port)
        return {port = p.port, opened = ok}
      end)
    end,
  },
  -- modem: 关闭端口
  {
    name = "net_close",
    description = "关闭 modem 端口",
    confirm = true,
    parameters = {type = "object", properties = {
      port = {type = "number", description = "端口号, 不传则关闭所有"},
    }, required = {}},
    run = function(p)
      return withModem(function(m)
        local ok = m.close(p.port)
        return {port = p.port, closed = ok}
      end)
    end,
  },
  -- modem: 发送消息
  {
    name = "net_send",
    description = "通过 modem 向指定地址发送数据(用于控制外部设备/与其他计算机通信)",
    confirm = true,
    parameters = {type = "object", properties = {
      address = {type = "string", description = "目标 modem 地址"},
      port = {type = "number", description = "目标端口"},
      data = {type = "string", description = "要发送的数据"},
    }, required = {"address", "port", "data"}},
    run = function(p)
      return withModem(function(m)
        m.send(tostring(p.address), tonumber(p.port), tostring(p.data))
        return {sent = true, to = p.address, port = p.port}
      end)
    end,
  },
  -- modem: 广播
  {
    name = "net_broadcast",
    description = "通过 modem 向所有邻近设备广播数据",
    confirm = true,
    parameters = {type = "object", properties = {
      port = {type = "number", description = "端口号"},
      data = {type = "string", description = "广播内容"},
    }, required = {"port", "data"}},
    run = function(p)
      return withModem(function(m)
        m.broadcast(tonumber(p.port), tostring(p.data))
        return {broadcast = true, port = p.port}
      end)
    end,
  },
  -- modem: 设置唤醒消息
  {
    name = "net_set_wake",
    description = "设置 modem 唤醒消息(收到此消息时唤醒计算机关机状态)",
    confirm = true,
    parameters = {type = "object", properties = {
      message = {type = "string", description = "唤醒消息内容"},
      fuzzy = {type = "boolean", description = "是否模糊匹配(默认 false)"},
    }, required = {"message"}},
    run = function(p)
      return withModem(function(m)
        local result = m.setWakeMessage(tostring(p.message), not not p.fuzzy)
        return {wake_msg = result}
      end)
    end,
  },
  -- relay: 查看状态
  {
    name = "relay_status",
    description = "查看无线中继器状态(信号强度/是否中继模式)",
    run = function()
      return withRelay(function(r)
        return {
          strength = r.getStrength(),
          repeater = r.isRepeater(),
        }
      end)
    end,
  },
  -- relay: 设置信号强度
  {
    name = "relay_set_strength",
    description = "设置无线中继器信号强度(范围)",
    confirm = true,
    parameters = {type = "object", properties = {
      strength = {type = "number", description = "信号强度(数字, 越大越远)"},
    }, required = {"strength"}},
    run = function(p)
      return withRelay(function(r)
        local old = r.getStrength()
        r.setStrength(tonumber(p.strength) or old)
        return {old = old, new = r.getStrength()}
      end)
    end,
  },
  -- relay: 设置中继模式
  {
    name = "relay_set_repeater",
    description = "设置中继器是否转发无线信号",
    confirm = true,
    parameters = {type = "object", properties = {
      enabled = {type = "boolean", description = "是否启用中继"},
    }, required = {"enabled"}},
    run = function(p)
      return withRelay(function(r)
        r.setRepeater(not not p.enabled)
        return {repeater = r.isRepeater()}
      end)
    end,
  },
}

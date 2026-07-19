-- demo.lua: 基础工具(system status 已适配服务器配置)
-- 文件可返回单个定义或数组; 可选 confirm=true, prompt="追加提示词"

local component = require("component")
local computer = require("computer")

return {
  {
    name = "sys_status",
    description = "获取服务器运行状态摘要(内存/电量/uptime/组件数/网络)",
    run = function()
      local count = 0
      local types = {}
      for _, ctype in component.list() do
        count = count + 1
        types[ctype] = (types[ctype] or 0) + 1
      end
      local net = {}
      if component.isAvailable("modem") then
        local m = component.modem
        local ports = {}
        for _, p in ipairs({12345, 12346}) do
          if m.isOpen(p) then ports[#ports + 1] = p end
        end
        net.modem = {wired = m.isWired(), wireless = m.isWireless(), open_ports = ports}
      end
      return {
        arch = select(2, pcall(computer.getArchitecture)) or "Lua 5.3",
        free_kb = math.floor(computer.freeMemory() / 1024),
        total_kb = math.floor(computer.totalMemory() / 1024),
        energy = computer.energy(),
        uptime_s = math.floor(computer.uptime()),
        components = count,
        component_types = types,
        network = net,
      }
    end,
    prompt = "需要时可调用 sys_status 查看服务器运行状态(内存/电量/组件数量)。",
  },
  {
    name = "calc_add",
    description = "将两个数相加并返回结果",
    parameters = {type = "object", properties = {
      a = {type = "number", description = "第一个数"},
      b = {type = "number", description = "第二个数"},
    }, required = {"a", "b"}},
    run = function(params)
      return {sum = (params.a or 0) + (params.b or 0)}
    end,
  },
}

-- glasses_probe.lua: 探测 AR 眼镜(OpenGlasses)widget 对象的真实 API
-- 组件扫描只能看到 glasses 组件本身的方法; add*() 返回的 widget 对象
-- 各自带一套方法(setText/setPosition/...), 本脚本逐类创建 widget,
-- 枚举其可用方法并写出报告, 结束时 removeAll 清场。
--
-- 用法: glasses_probe [输出文件]   (默认写到脚本同目录 glasses_api.txt)

local component = require("component")
local fs = require("filesystem")
local shell = require("shell")

local args = shell.parse(...)

if not component.isAvailable("glasses") then
  io.stderr:write("未找到 glasses 组件(眼镜终端是否连接电脑?)\n")
  return 1
end
local glasses = component.glasses

local factories = {
  "addTextLabel", "addRect", "addDot", "addQuad", "addTriangle", "addItem",
  "addFloatingText", "addCube3D", "addDot3D", "addLine3D", "addQuad3D",
  "addTriangle3D",
}

-- pairs 枚举不到时逐个试探的常见方法名
local candidates = {
  "getId", "setVisible", "isVisible", "setColor", "getColor", "setAlpha",
  "getAlpha", "setPosition", "getPosition", "setText", "getText", "setScale",
  "getScale", "setSize", "getSize", "setWidth", "setHeight", "set3DPos",
  "setVisibleThroughObjects", "isVisibleThroughObjects", "setItem",
  "setRotation", "addTranslation", "addRotation", "addScale", "addColor",
  "removeModifier", "modifiers", "setLookingAt", "setViewDistance", "getType",
}

local out = {}
local function line(fmt, ...)
  out[#out + 1] = select("#", ...) > 0 and string.format(fmt, ...) or fmt
end

line("OpenGlasses widget API probe")
line("time: %s", os.date("%Y-%m-%d %H:%M:%S"))
line("bind players: %s", table.concat({glasses.getBindPlayers()}, ", "))
line("")

for _, factory in ipairs(factories) do
  local ok, widget = pcall(glasses[factory])
  if not ok or widget == nil then
    line("== %s: 创建失败: %s", factory, tostring(widget))
  else
    line("== %s  ->  %s", factory, tostring(widget))
    local found = {}
    -- 方式一: pairs 枚举(部分版本的 userdata 支持)
    pcall(function()
      for k, v in pairs(widget) do
        found[tostring(k)] = type(v)
      end
    end)
    -- 方式二: 常见方法名逐个试探
    for _, name in ipairs(candidates) do
      if found[name] == nil then
        local iok, value = pcall(function() return widget[name] end)
        if iok and value ~= nil then
          found[name] = type(value)
        end
      end
    end
    local names = {}
    for k in pairs(found) do names[#names + 1] = k end
    table.sort(names)
    if #names == 0 then
      line("   (未能枚举到方法, 对象 metatable: %s)", tostring(getmetatable(widget)))
    end
    for _, name in ipairs(names) do
      line("   %-28s %s", name, found[name])
    end
    line("")
  end
end

local count = glasses.getObjectCount()
glasses.removeAll()
line("== 探测创建了 %d 个对象, 已 removeAll 清除", count)

local report = table.concat(out, "\n") .. "\n"

local path = args[1] and shell.resolve(args[1])
  or fs.concat(fs.path(os.getenv("_") or "/glasses_probe.lua") or "/", "glasses_api.txt")
local f = io.open(path, "w")
if f then
  f:write(report)
  f:close()
  print(report)
  print("报告已写入: " .. path)
else
  print(report)
  io.stderr:write("报告文件写入失败, 仅屏幕输出\n")
end

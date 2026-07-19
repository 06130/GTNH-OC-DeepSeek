-- glasses_demo.lua: AR 眼镜绘制演示(HUD 文字/色块 + 世界浮空字/立方体)
-- 所有 widget 方法调用都带 pcall 并报告结果, 配合 glasses_probe 使用。
--
-- 用法:
--   glasses_demo          绘制演示内容
--   glasses_demo clear    清除眼镜上所有渲染物(removeAll)

local component = require("component")
local shell = require("shell")

local args = shell.parse(...)

if not component.isAvailable("glasses") then
  io.stderr:write("未找到 glasses 组件(眼镜终端是否连接电脑?)\n")
  return 1
end
local glasses = component.glasses

if args[1] == "clear" then
  local n = glasses.getObjectCount()
  glasses.removeAll()
  print(string.format("已清除 %d 个渲染对象", n))
  return 0
end

-- 逐个尝试 setter, 汇报成功/失败, 返回 widget id
local function build(name, factory, calls)
  local ok, widget = pcall(factory)
  if not ok or widget == nil then
    print(string.format("[失败] %s: %s", name, tostring(widget)))
    return
  end
  local applied, failed = {}, {}
  for _, call in ipairs(calls) do
    local method, a = call[1], call[2]
    local cok, cerr = pcall(function()
      local f = widget[method]
      assert(type(f) ~= "nil", "no such method")
      f(table.unpack(a))
    end)
    if cok then
      applied[#applied + 1] = method
    else
      failed[#failed + 1] = method .. "(" .. tostring(cerr):sub(1, 40) .. ")"
    end
  end
  local id = "?"
  pcall(function() id = widget.getID() end)
  print(string.format("[创建] %-16s id=%s", name, tostring(id)))
  print("       成功: " .. table.concat(applied, ", "))
  if #failed > 0 then
    print("       失败: " .. table.concat(failed, ", "))
  end
  return widget
end

print("佩戴者: " .. table.concat({glasses.getBindPlayers()}, ", "))

-- HUD 左上角状态文字
build("TextLabel(HUD)", glasses.addTextLabel, {
  {"setText", {"OpenOS AR online"}},
  {"setPosition", {4, 4}},
  {"setScale", {1}},
  {"setColor", {0, 1, 0}},
})

-- HUD 半透明背景块(注意: 部分 OpenGlasses 版本 setSize 参数序为 高,宽)
build("Rect(HUD)", glasses.addRect, {
  {"setPosition", {2, 2}},
  {"setSize", {14, 120}},
  {"setColor", {0, 0, 0}},
  {"setAlpha", {0.4}},
})

-- HUD 黄色小三角(Quad/Triangle/Line 类用 setVertex 逐顶点定位)
build("Triangle(HUD)", glasses.addTriangle, {
  {"setVertex", {1, 138, 8}},
  {"setVertex", {2, 130, 24}},
  {"setVertex", {3, 146, 24}},
  {"setColor", {1, 1, 0}},
  {"setAlpha", {0.8}},
})

-- 眼镜终端上方 2 格的浮空文字(世界坐标, 相对终端方块, 3D 类用 set3DPos)
build("FloatingText(3D)", glasses.addFloatingText, {
  {"setText", {"⚑ 终端在这里"}},
  {"set3DPos", {0.5, 2, 0.5}},
  {"setColor", {1, 0.8, 0}},
  {"setScale", {1}},
})

-- 终端旁的半透明红色立方体(可穿墙显示)
build("Cube3D", glasses.addCube3D, {
  {"set3DPos", {2, 0, 0}},
  {"setColor", {1, 0, 0}},
  {"setAlpha", {0.5}},
  {"setVisibleThroughObjects", {true}},
})

print(string.format("当前渲染对象数: %d  (glasses_demo clear 可清除)",
  glasses.getObjectCount()))

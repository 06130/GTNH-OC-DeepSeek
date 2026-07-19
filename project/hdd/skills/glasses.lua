-- glasses.lua: 让 AI 操作 AR 眼镜的 skill(需要 glasses 组件)
-- 挂载后 deepseek.lua 的 AI 可以在佩戴者 HUD/世界中绘制信息、私聊玩家。

local function withGlasses(fn)
  local component = require("component")
  if not component.isAvailable("glasses") then
    return {error = "glasses 组件不存在(眼镜终端未连接)"}
  end
  return fn(component.glasses)
end

-- 创建 widget 并尽力应用 setter, 返回执行详情(方法名各版本略有差异)
local function apply(widget, calls)
  local applied, failed = {}, {}
  for _, call in ipairs(calls) do
    local ok = pcall(function()
      widget[call[1]](table.unpack(call, 2))
    end)
    if ok then
      applied[#applied + 1] = call[1]
    else
      failed[#failed + 1] = call[1]
    end
  end
  local id
  pcall(function() id = widget.getID() end)
  return {id = id, applied = applied, failed = failed}
end

return {
  {
    name = "glasses_hud_text",
    description = "在佩戴者的 AR 眼镜 HUD 上显示一行文字, 返回 widget id",
    prompt = "本机连有 AR 眼镜(glasses 组件), 可用 glasses_* 工具在佩戴者 HUD/世界中显示信息或私聊玩家。",
    parameters = {type = "object", properties = {
      text = {type = "string", description = "要显示的文字"},
      x = {type = "number", description = "HUD 像素 X(左上原点, 默认 4)"},
      y = {type = "number", description = "HUD 像素 Y(默认 4)"},
      r = {type = "number", description = "红 0-1, 默认 0"},
      g = {type = "number", description = "绿 0-1, 默认 1"},
      b = {type = "number", description = "蓝 0-1, 默认 0"},
      scale = {type = "number", description = "缩放, 默认 1"},
    }, required = {"text"}},
    run = function(p)
      return withGlasses(function(glasses)
        local w = glasses.addTextLabel()
        return apply(w, {
          {"setText", tostring(p.text)},
          {"setPosition", p.x or 4, p.y or 4},
          {"setScale", p.scale or 1},
          {"setColor", p.r or 0, p.g or 1, p.b or 0},
        })
      end)
    end,
  },
  {
    name = "glasses_float_text",
    description = "在世界中显示浮空文字(坐标相对眼镜终端方块), 返回 widget id",
    parameters = {type = "object", properties = {
      text = {type = "string"},
      x = {type = "number", description = "相对终端的 X, 默认 0.5"},
      y = {type = "number", description = "相对终端的 Y, 默认 2"},
      z = {type = "number", description = "相对终端的 Z, 默认 0.5"},
    }, required = {"text"}},
    run = function(p)
      return withGlasses(function(glasses)
        local w = glasses.addFloatingText()
        return apply(w, {
          {"setText", tostring(p.text)},
          {"set3DPos", p.x or 0.5, p.y or 2, p.z or 0.5},
          {"setColor", 1, 0.8, 0},
        })
      end)
    end,
  },
  {
    name = "glasses_cube_marker",
    description = "在世界中放一个半透明立方体标记(坐标相对眼镜终端方块), 可穿墙显示",
    parameters = {type = "object", properties = {
      x = {type = "number"}, y = {type = "number"}, z = {type = "number"},
      r = {type = "number", description = "红 0-1, 默认 1"},
      g = {type = "number", description = "绿 0-1, 默认 0"},
      b = {type = "number", description = "蓝 0-1, 默认 0"},
      scale = {type = "number", description = "大小, 默认 1"},
    }, required = {"x", "y", "z"}},
    run = function(p)
      return withGlasses(function(glasses)
        local w = glasses.addCube3D()
        return apply(w, {
          {"set3DPos", p.x, p.y, p.z},
          {"setColor", p.r or 1, p.g or 0, p.b or 0},
          {"setAlpha", 0.6},
          {"setScale", p.scale or 1},
          {"setVisibleThroughObjects", true},
        })
      end)
    end,
  },
  {
    name = "glasses_remove",
    description = "按 id 删除某个渲染对象, 或删除全部",
    parameters = {type = "object", properties = {
      id = {type = "number", description = "widget id; 不传则删除全部"},
    }, required = {}},
    run = function(p)
      return withGlasses(function(glasses)
        if p.id then
          return {removed = glasses.removeObject(p.id)}
        end
        local n = glasses.getObjectCount()
        glasses.removeAll()
        return {removed_all = n}
      end)
    end,
  },
  {
    name = "glasses_players",
    description = "列出当前佩戴并绑定了眼镜的玩家",
    run = function()
      return withGlasses(function(glasses)
        return {players = {glasses.getBindPlayers()}}
      end)
    end,
  },
  {
    name = "glasses_message",
    description = "通过眼镜终端向指定玩家发送私聊消息",
    confirm = true,
    parameters = {type = "object", properties = {
      player = {type = "string", description = "玩家名"},
      message = {type = "string", description = "消息内容"},
    }, required = {"player", "message"}},
    run = function(p)
      return withGlasses(function(glasses)
        local ok, why = glasses.sendMessageTo(tostring(p.player), tostring(p.message))
        return {sent = ok, reason = why}
      end)
    end,
  },
}

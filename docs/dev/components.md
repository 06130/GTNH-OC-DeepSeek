# 组件实现参考

## 模拟器当前状态

13 组件, 138 方法。与游戏内服务器扫描(`api_scan.txt`)对比:

| 组件 | 模拟器方法数 | 游戏方法数 | 差异 |
|---|---|---|---|
| computer | 6 | 6 | ✓ 一致 |
| eeprom | 10 | 10 | ✓ 一致 |
| filesystem ×4 | 18 | 18 | ✓ 一致 |
| glasses | 19 | 19 | ✓ 一致(widget 方法集也完全一致) |
| gpu | 17 | 30 | 缺: 调色板×2 + VRAM buffer×10 + depth×1(用户明确不要) |
| internet | 4 | 4 | ✓ 一致 |
| keyboard | 0 | 0 | ✓ 一致 |
| modem | 10 | 10 | ✓ 一致 |
| relay | 4 | 4 | ✓ 一致 |
| screen | 7 | 7 | ✓ 一致(服务器屏幕无 touch mode) |

## 添加新组件的步骤

### 1. 在 machine.lua 中定义 API

```lua
-- 在 register 调用之前添加
local NEW_ADDR = "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx"
local new_api = {
  method1 = function(arg1, arg2)
    checkArg(1, arg1, "string")
    -- 实现逻辑
    return result
  end,
  method2 = function(...)
    -- ...
  end,
}
```

### 2. 注册组件

```lua
register(NEW_ADDR, "component_type", new_api, slot_number)
```

### 3. 添加到 getDeviceInfo

```lua
[NEW_ADDR] = {class = "通信", description = "描述", vendor = VENDOR, product = "型号"},
```

### 4. 如有磁盘/路径依赖, 同步改 host.py

如果新组件需要文件系统后端, 在 host.py 中:
1. 添加 `self.roots[N] = path`
2. 添加 `self.limits[N] = capacity_bytes`

## Glasses widget 实现模式

所有 widget 方法都是可调用 table(`__call` 元方法):

```lua
local function cb(fn)
  return setmetatable({}, {__call = function(_, ...) return fn(...) end})
end

local function makeWidget(caps)
  local w = {}
  local function method(name, fn)
    w[name] = cb(function(...)
      -- 日志 + 执行
      glog(id, name, ...)
      return fn(...)
    end)
  end
  -- 按 caps 标志添加方法
  if caps.text then
    method("setText", function(t) st.text = tostring(t) return true end)
    method("getText", function() return st.text end)
  end
  -- ...
  return w
end
```

caps 标志决定哪些方法被添加到 widget: `color`, `pos2`, `pos3`, `rot`, `scale`, `text`, `size`, `verts=3\|4\|2`, `item`, `through`, `vdist`, `look`。

## Modem 组件

```lua
local modem_api = {}
local ports = {}

function modem_api.open(port)
  ports[port] = true
  return true
end
function modem_api.isOpen(port) return not not ports[port] end
function modem_api.send(addr, port, ...)
  -- 日志记录, 不实现真实网络
  return ...
end
-- ... 等 10 个方法
```

## 参考: 真实 API 来源

游戏内用 `scan_api.lua` 生成完整的组件方法清单。结果对齐 `api_scan.txt` 中的方法签名和文档。模拟器实现时以扫描结果为规格。

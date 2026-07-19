# Skill 开发指南

## Skill 定义格式

Skill 是 `skills/*.lua` 文件, 被 `deepseek.lua` 或 `ds_server.lua` 启动时自动扫描并挂载为 AI 工具。

单个文件可以返回一个定义或定义数组:

```lua
return {
  {
    name = "my_tool",               -- 必填, 不能 oc_ 开头, 不能重名
    description = "工具的清晰描述",    -- AI 用此判断何时调用
    parameters = {                    -- 可选, JSON Schema
      type = "object",
      properties = {
        param1 = {
          type = "string",
          description = "参数说明"
        },
        param2 = {
          type = "number",
          description = "另一个参数"
        },
      },
      required = {"param1"},
    },
    run = function(params)
      -- params 是已解析的 JSON 参数表
      -- 可以访问 component, fs, internet, computer 等所有 OpenOS API
      local result = do_something(params.param1, params.param2)
      return {output = result}
    end,
    confirm = true,                   -- 可选, 设为 true 则执行前要求用户确认
    prompt = "追加到系统提示词的文本",  -- 可选, 帮助 AI 理解何时使用
  },
  -- 可以在同一个文件中定义更多工具
}
```

## 字段说明

| 字段 | 类型 | 必填 | 说明 |
|---|---|---|---|
| `name` | string | ✓ | 工具名, 不能以 `oc_` 开头, 不能重名(重名会跳过并警告) |
| `run` | function | ✓ | 执行函数, 接收 JSON 参数表, 返回可 JSON 序列化的值 |
| `description` | string | | 工具描述, AI 据此决定何时调用 |
| `parameters` | table | | JSON Schema 参数定义, 无参数时省略整个字段 |
| `confirm` | boolean | | 设为 true 则执行前要求用户确认(复用 `[y/N/a]` 门) |
| `prompt` | string | | 自动注入系统提示词的文本 |

## 注意事项

### 空表陷阱

`parameters` 中不能有空 `{}`(Lua 空表序列化为 `[]`, 破坏 JSON Schema)。

```lua
-- ❌ 错误: {} 序列化为 [], 不是 {}
parameters = {type = "object", properties = {}, required = {}}

-- ✓ 正确: 没有参数就不填 parameters
-- 或者至少有一个 property
parameters = {type = "object", properties = {a = {type = "number"}}, required = {}}
```

### 返回值

`run` 的返回值会被 JSON 编码回传给 AI。确保返回简单 Lua 值:
- 表(数组或对象, 递归深度 ≤ 4)
- 字符串、数字、布尔、nil
- userdata/函数/线程 → `tostring` 降级(不推荐)

### 错误处理

`run` 内部如果抛出 Lua 错误, skill loader 会 catch 并作为工具错误结果回传 AI。

### 可用 API

`run` 函数内可以访问:

```lua
component.list("gpu")       -- 列出组件
component.invoke(addr, ...) -- 调用组件方法
computer.freeMemory()       -- 系统信息
fs.list("/home")            -- 文件系统
internet.request(...)       -- HTTP 请求
```

## 调试 Skill

1. 写好后放 `skills/` 目录
2. 启动 `deepseek.lua` 或 `ds_server.lua` — 控制台会用 `[skill]` 前缀报告加载错误
3. 向 AI 提出相关请求, 观察工具是否被调用
4. 使用 `catch deepseek ...` 包裹运行以捕获崩溃

## 示例: 最小工具

```lua
return {
  {
    name = "echo",
    description = "回显输入文本",
    parameters = {type = "object", properties = {
      text = {type = "string"}
    }, required = {"text"}},
    run = function(p) return {echo = p.text} end,
  },
}
```

## 示例: 带确认的工具

```lua
return {
  {
    name = "shutdown_server",
    description = "关闭服务器计算机",
    confirm = true,    -- 需要用户确认
    run = function()
      require("computer").shutdown(false)
      return {done = true}
    end,
  },
}
```

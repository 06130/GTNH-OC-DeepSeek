# 开发者文档

## 文档索引

| 文档 | 内容 |
|---|---|
| [架构总览](architecture.md) | 项目结构、核心文件、数据流 |
| [模拟器](emulator.md) | host.py + machine.lua 实现细节 |
| [前后端协议](protocol.md) | modem JSON RPC、工具调用流程 |
| [Skill 开发](skills.md) | 编写规范、调试方法 |
| [组件实现](components.md) | 各组件模拟现状与扩展方法 |
| [测试](testing.md) | 回归测试、mock 服务器 |

## 快速导航

**我想...**

- **添加新组件**: [components.md](components.md)
- **修改模拟器行为**: [emulator.md](emulator.md)
- **写一个 Skill**: [skills.md](skills.md)
- **调试前后端通信**: [protocol.md](protocol.md)
- **跑测试**: [testing.md](testing.md)
- **理解整体数据流**: [architecture.md](architecture.md)

## 关键约定

1. **unicode.wtrunc 严格性**: OC 原生 `unicode.wtrunc(s, count)` 在 count > 字符串总宽时抛 Java 异常。调用前必须先 `wlen` 判宽。
2. **组件方法类型**: 所有 widget 方法(glasses)是可调用 table, 非 function。
3. **事件 API 陷阱**: `event.pull("A", "B")` 是 AND 语义(等 A 事件且参数匹配 B), 非 OR。OR 语义需 `event.pullFiltered(filter)`。
4. **模拟器文件写入**: 测试会写入真实 OpenOS 树, 测后需清理。

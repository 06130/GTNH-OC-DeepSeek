# 架构总览

## 项目结构

```
project/                    ← 源文件(git 跟踪, MIT 许可)
├── hdd/                    ← HDD 内容(客户端脚本 + 工具)
├── data/                   ← 数据盘内容(服务端 + RPC)
└── deepseek.cfg.example    ← 配置模板
emu/                        ← 模拟器
├── host.py                 ← 模拟器宿主(Python)
├── machine.lua             ← OC 机器层(Lua 5.3)
└── mock_deepseek.py        ← API mock 服务器
docs/                       ← 文档
├── user/                   ← 用户手册
└── dev/                    ← 开发者文档(本文档)
opencomputers/              ← 运行时(git 排除)
├── <uuid>/                 ← OpenOS 引导盘(不可分发, 用户自行提供)
├── <uuid>/                 ← HDD(由 setup.bat 从 project/hdd/ 填充)
├── <uuid>/                 ← 数据盘(由 setup.bat 从 project/data/ 填充)
└── state/                  ← OC 运行时状态
```

## 核心数据流

### 单机模式(deepseek.lua)

```
用户输入 → io.read
  → ask() → chat() → internet.request → DeepSeek API
  → SSE streaming → io.write(终端) + ar.feed(AR眼镜)
  → tool_calls → runTool → component.invoke → 回灌 API
```

### 前后端模式(ds_server + ds_client)

```
客户端                    服务端
  │                         │
  │── chat(sid, msg) ──────→│  io.read → sendJson
  │                         │  modem.receive → chat()
  │                         │  internet.request → DeepSeek
  │←── chunk(sid, text) ────│  SSE chunk → sendJson
  │←── tool_req(sid, ...) ──│  tool_calls → sendJson
  │                         │
  │  runTool → component    │
  │                         │
  │── tool_result ─────────→│  history + chat() again
  │                         │
  │←── done(sid, len) ──────│  final → trim → releaseSession
```

### RPC 模式(rpc_server + remote skill)

```
主控端 AI              被控端
  │                      │
  │ remote_call(skill)   │
  │ → modem.send(RPC)    │
  │                      │  modem.receive
  │                      │  component.invoke
  │                      │  modem.send(result)
  │ ← 解析并返回 AI      │
```

## 关键依赖

- **OpenOS 1.8.9**: 引导盘上的标准系统, 模拟器直接映射
- **lupa 2.8**: Python 内嵌 Lua 5.3, `G:\dev\OpenOS\.venv`
- **DeepSeek API**: `/chat/completions`, 支持 tools + streaming + SSE
- **OpenGlasses**: GTNH fork, widget API

## 模拟器与游戏的差异

| 方面 | 模拟器 | 游戏 |
|---|---|---|
| 内存 | 4096 KB(Lua GC) | 4096 KB(真实 OC) |
| 网络 | 真实 HTTP(urllib) | Java HTTP |
| GPU 渲染 | ANSI/VT 终端 | 游戏内像素 |
| 键盘 | msvcrt 逐键 | OC key_down 信号 |
| 时间 | 真实时间 | 游戏世界时间 |

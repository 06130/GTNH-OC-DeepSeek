# GTNH-OpenOS-AI

在 [GT New Horizons](https://www.gtnewhorizons.com/) 整合包的 OpenComputers 模组中运行 DeepSeek AI 助手。支持 AR 眼镜、多玩家协作、前后端分离部署、组件工具调用。

## 快速开始

### 1. 部署

```bash
setup.bat        # Windows
./setup.sh       # Linux/macOS
```

这会把 `project/hdd/` 中的脚本复制到你的 OpenComputers 磁盘目录。

### 2. 配置

在 HDD 上创建 `deepseek.cfg`:

```lua
{key="sk-你的DeepSeek密钥"}
```

或交互式配置:

```
/mnt/d15/deepseek.lua --setup sk-你的密钥
```

### 3. 使用

```
/mnt/d15/deepseek.lua 用一句话介绍红石电路
```

## 功能

- **DeepSeek AI 对话**: V3/R1 模型, 流式输出, 多轮上下文
- **AR 眼镜对话**: HUD 对话窗 + 世界浮空标记, 超长回复自动私聊(OpenGlasses)
- **多玩家协作**: 同一终端多人共用, 自动识别打字者
- **组件工具调用**: AI 可直接操作红石/GPU/网卡等硬件
- **前后端分离**: modem 网卡通信, 大模型跑服务器, 眼镜跑客户端
- **存储池管理**: 多磁盘合并为逻辑卷(JBOD/镜像)
- **远程 RPC**: 跨计算机调用组件方法
- **外界 Skill**: 放文件即挂载, 不需改代码
- **模拟器**: 游戏外用 Python 调试, 带 mock API 服务器

## 项目结构

```
project/               ← 项目源文件(可自由分发)
├── hdd/               ← HDD 内容(客户端脚本+工具)
│   ├── deepseek.lua   ← 单机版 AI 客户端
│   ├── ds_client.lua  ← 前后端分离客户端
│   ├── glasses_ui.lua ← AR 眼镜渲染库
│   ├── pool.lua       ← 存储池管理器
│   ├── catch.lua      ← 错误捕获导出
│   ├── json.lua       ← 纯 Lua JSON
│   ├── skills/        ← 外部 Skill
│   └── ...
├── data/              ← 数据盘内容(服务端)
│   ├── ds_server.lua  ← 前后端分离服务端
│   ├── rpc_server.lua ← RPC 服务端
│   └── skills/
└── deepseek.cfg.example  ← 配置文件模板

emu/                   ← 模拟器
docs/                  ← 文档
├── user/              ← 用户文档
└── dev/               ← 开发者文档
```

## 文档

- [用户手册](docs/user/README.md) — 不会写代码从这里开始
- [开发者文档](docs/dev/README.md) — 需要改代码/加功能看这里
- [维护索引](MAINTENANCE.md)

## 系统要求

- **游戏内**: GT New Horizons 2.9.0+, OpenComputers 模组, OpenOS 1.8.9
- **模拟器**: Python 3.9+, `pip install lupa`(需要 Lua 5.3 支持)
- **API**: DeepSeek API key(https://platform.deepseek.com)

## 许可

项目脚本(MIT)。OpenOS 系统文件不在本仓库中——通过 `setup.bat` 从你的游戏存档复制。

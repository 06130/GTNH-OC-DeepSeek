# GTNH-OpenOS-AI

在 Minecraft OpenComputers( GT New Horizons )中运行 DeepSeek AI 助手。

## 用户文档

| 文档 | 内容 |
|---|---|
| [快速开始](docs/user/README.md) | 5 分钟上手, 常用命令一览 |
| [配置指南](docs/user/setup.md) | API key、模型、前后端分离 |
| [日常使用](docs/user/usage.md) | 交互式聊天、AR 眼镜、多玩家 |
| [工具参考](docs/user/tools.md) | 所有内置工具和 Skill |

## 开发者文档

| 文档 | 内容 |
|---|---|
| [开发者概览](docs/dev/README.md) | 导航 + 关键约定 |
| [架构总览](docs/dev/architecture.md) | 项目结构、数据流 |
| [模拟器](docs/dev/emulator.md) | host.py + machine.lua |
| [前后端协议](docs/dev/protocol.md) | modem JSON、RPC、会话管理 |
| [Skill 开发](docs/dev/skills.md) | 定义格式、示例 |
| [组件实现](docs/dev/components.md) | 现状与扩展方法 |
| [测试](docs/dev/testing.md) | 回归测试、mock 服务器 |

## 项目结构

```
project/               ← 源文件(git 跟踪, 可自由分发)
├── hdd/               ← HDD 内容(脚本 + 工具 + skills)
├── data/              ← 数据盘内容(服务端 + RPC + skills)
└── deepseek.cfg.example

emu/                   ← 模拟器(host.py + machine.lua)
docs/                  ← 文档
├── user/
└── dev/
setup.bat / setup.sh   ← 一键部署(project/ → opencomputers/)
.gitignore             ← opencomputers/ 已排除

opencomputers/         ← 运行时(不在 git 中)
├── <uuid>/            ← OpenOS 引导盘(不可分发)
├── <uuid>/            ← HDD(由 setup.bat 填充)
├── <uuid>/            ← 数据盘(由 setup.bat 填充)
└── state/
```

## 部署流程

```bash
# 1. 首次克隆后
setup.bat

# 2. 将你的 OpenOS 引导盘复制到 opencomputers/<uuid>/

# 3. 启动模拟器
run.bat
```

## 游戏内使用

将 `project/hdd/` 中的文件复制到你的 OC 电脑磁盘即可。

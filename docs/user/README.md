# DeepSeek AI for OpenComputers — 用户手册

在 Minecraft 游戏内的 OpenComputers 计算机上运行 DeepSeek AI 助手。

## 你需要什么

- 一台 OpenComputers 计算机(至少 Tier 2, 建议服务器机架)
- internet 卡(用于连接 DeepSeek API)
- **(可选)** AR 眼镜 + 眼镜终端(用于 AR 对话模式)
- **(可选)** modem 网卡(用于前后端分离部署)

## 5 分钟快速开始

### 1. 安装

从 `project/hdd/` 把文件复制到 OpenComputers 磁盘, 启动后:

```
deepseek.lua --setup sk-你的DeepSeek密钥
```

密钥会保存在磁盘上, 只需配置一次。

### 2. 使用

```
deepseek.lua 用一句话介绍红石电路
```

单次提问模式, AI 直接回答后退出。

```
deepseek.lua                # 无参数 = 交互式聊天
```

你会看到 `你>` 提示符, 输入问题后按回车。输入 `exit` 退出, `/clear` 清空上下文。

### 3. 多玩家共用(可选)

```
deepseek.lua --mp
```

输入你的名字后, 同一台电脑可以多人轮流使用。AI 会在消息前加 `[玩家名]` 标记, 知道谁说了什么。

### 4. AR 眼镜对话(可选)

需要先戴上 AR 眼镜并绑定到眼镜终端:

```
deepseek.lua --ar --mp
```

HUD 左上角会出现对话窗, 回复过长时自动私聊全文。在电脑键盘打字或(如果支持)直接在聊天栏说话。

## 前后端分离(服务器版)

如果你有**两台计算机**——一台有大内存和网卡(服务器), 一台带 AR 眼镜(客户端):

**服务器端**(数据盘 `/mnt/799/`):

1. 创建配置文件 `deepseek.cfg`:
```lua
{key="sk-你的密钥", context_path="/mnt/799/contexts"}
```

2. 启动服务:
```
/mnt/799/ds_server.lua
```

**客户端**(HDD `/mnt/d15/`):

```
/mnt/d15/ds_client.lua --ar --mp
```

客户端会自动发现服务器(通过 modem 广播), 连接后即可对话。多个客户端可以连接同一个服务器共享上下文。

## 常用选项

| 选项 | 说明 |
|---|---|
| `--setup sk-xxx` | 保存 API 密钥(一次性) |
| `--ar` | AR 眼镜对话模式 |
| `--mp` | 多玩家模式 |
| `--no-tools` | 禁用组件工具(纯聊天, 更省 token) |
| `--model=deepseek-chat` | 切换模型(默认 deepseek-chat) |
| `--model=deepseek-reasoner` | 使用 R1 推理模型 |
| `--think` | 显示 R1 的思考过程 |
| `--yes` | 跳过所有工具执行确认(危险) |
| `--system="提示词"` | 自定义系统提示词 |
| `--system=@/path/file.txt` | 从文件加载系统提示词 |
| `--url=https://...` | 自定义 API 网关 |

## 让 AI 控制组件

默认情况下, AI 可以通过三个内置工具操作你的计算机硬件:

```
你: 把 2 号面的红石信号拉满
AI: [确认] 执行 redstone.setOutput(2, 15) ? [y/N/a]
你: y
AI: 2 号面红石信号已设为 15
```

按 `y` 确认执行, `n` 拒绝, `a` 本会话全部放行。

AI 还会自动调用 `oc_list` 查看有哪些硬件, `oc_methods` 查看方法文档。

## 存储池(多磁盘合并)

如果有多块硬盘想合并成大卷:

```
/mnt/d15/pool.lua scan                               # 查看有哪些盘
/mnt/d15/pool.lua create bigpool linear 12f90991 d15c0001 799f9b82
/mnt/d15/pool.lua mount bigpool /mnt/big             # 挂载
```

## 遇到问题?

- **API key 报错**: 检查 `deepseek.cfg` 中 key 是否正确
- **internet 卡不在**: `components` 命令检查是否有 internet 组件
- **AR 黑屏**: 确保最新版 `glasses_ui.lua`(应该在你磁盘上)
- **脚本崩溃**: 使用 `catch 程序名` 包裹运行, 错误会自动保存到 `errors.log`

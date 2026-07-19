# 配置指南

## API 密钥配置

### 方式 1: 命令行(推荐)

```
/mnt/d15/deepseek.lua --setup sk-你的密钥
```

密钥保存在 `deepseek.cfg` 文件中, 在脚本同目录。如需修改, 再次运行即可覆盖。

### 方式 2: 手动创建配置文件

在你存放脚本的磁盘上创建 `deepseek.cfg`:

```lua
{
  key = "sk-你的密钥",
  model = "deepseek-chat",
  -- 以下为可选字段:
  context_path = "/mnt/799/contexts",     -- 上下文落盘路径
  url = "https://api.deepseek.com/chat/completions",
  system = "自定义系统提示词(可选)",
  system_file = "/path/to/prompt.txt",
}
```

### 方式 3: 环境变量(调试用)

游戏内不支持环境变量。模拟器中可在启动前设置。

## 系统提示词配置

优先级从高到低:

1. `--system="文本"` — 命令行直接指定
2. `--system=@文件路径` — 从文件加载
3. `cfg.system_file` — 配置文件中的文件路径
4. `cfg.system` — 配置文件中的文本
5. 脚本同目录的 `system.txt` — 约定式自动加载
6. 内置默认提示词(组件操作引导)

示例 `system.txt`:

```
你是 OpenComputers 电脑上的技术助手。回答简洁, 优先使用工具操作组件。
涉及红石电路要给出具体面号和数值。所有回答用中文。
```

## 模型切换

```
/mnt/d15/deepseek.lua --model=deepseek-chat 问题
/mnt/d15/deepseek.lua --model=deepseek-reasoner --think 复杂推理问题
```

## 前后端分离配置

### 服务端

在数据盘(`/mnt/799/`)创建 `deepseek.cfg`:

```lua
{
  key = "sk-你的密钥",
  model = "deepseek-chat",
  context_path = "/mnt/799/contexts",
  system = "你是运行在 OC 服务器上的助手。运行 ds_server 监听请求。"
}
```

启动:

```
/mnt/799/ds_server.lua                        # 默认端口 12345
/mnt/799/ds_server.lua --port=12346           # 自定义端口
/mnt/799/ds_server.lua --max-sessions=10      # 最大并发会话(默认 8)
```

### 客户端

客户端不需要 API key:

```
/mnt/d15/ds_client.lua                        # 自动广播发现服务器
/mnt/d15/ds_client.lua --server=<modem地址>   # 手动指定
/mnt/d15/ds_client.lua --ar --mp --player=ID  # AR + 多玩家
```

## 远程控制(rpc_server)

如果你需要从一台计算机控制另一台计算机的组件:

**被控端**: 运行 `rpc_server.lua`

```
/mnt/d15/rpc_server.lua
/mnt/d15/rpc_server.lua --port=13371
/mnt/d15/rpc_server.lua --whitelist=addr1,addr2
```

**主控端**: 通过 AI 的 `remote_*` 工具自动操作(需加载 `skills/remote.lua`)

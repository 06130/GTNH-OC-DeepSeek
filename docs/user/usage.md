# 日常使用

## 单次提问

```
/mnt/d15/deepseek.lua 你的问题
```

AI 回答后立即退出, 不保留上下文。适合脚本集成或单次查询。

## 交互式聊天

```
/mnt/d15/deepseek.lua
```

进入后:

| 输入 | 操作 |
|---|---|
| 你的问题 | 发送给 AI |
| `exit` / `quit` | 退出 |
| `/clear` | 清空对话上下文(开始新话题) |
| `/nick 名字` | (多玩家模式)切换当前玩家 |

AI 回复时按 `Ctrl+C` 可中断(游戏内 `Ctrl+Alt+C` 强制终止, 模拟器 `Ctrl+\`)。

## AR 眼镜模式

```
/mnt/d15/deepseek.lua --ar
```

AR 眼镜模式的特点:
- HUD 左上角显示对话窗(半透明, 不遮挡游戏视野)
- AI 回复流式更新, 每 0.3 秒刷新
- 超长回复(>300 字节)自动通过 `sendMessageTo` 分段私聊全文
- 同时支持键盘输入和(如果分支支持)聊天栏对话

### AR 眼镜命令

```
/mnt/d15/glasses_demo.lua              # 演示: 在 HUD/世界画一些东西
/mnt/d15/glasses_demo.lua clear        # 清除眼镜所有渲染
/mnt/d15/glasses_probe.lua             # 探测你的眼镜支持的 widget API
```

## 多玩家协作

```
/mnt/d15/deepseek.lua --mp                             # 手动输入名字
/mnt/d15/deepseek.lua --mp --ar                         # AR + 自动识别
/mnt/d15/deepseek.lua --mp --mp-player=Alice            # 预设玩家
```

每个玩家的消息会自动带 `[玩家名]` 前缀。中途换人打字时 AI 能看到 "Alice 问了 A, Bob 接着问 B"(上下文完整)。

## 工具调用(让 AI 操作组件)

AI 有三个内置工具:

- `oc_list` — 查看本机有哪些硬件
- `oc_methods` — 查看某个硬件有哪些方法
- `oc_invoke` — 调用硬件方法(需确认)

示例对话:

```
你: 屏幕亮度调到最大
AI: [工具] oc_invoke {"component":"screen","method":"turnOn","args":[]}
    [确认] 执行 screen.turnOn() ? [y/N/a]
你: y
AI: [已执行] screen.turnOn()
    屏幕已开启
```

**确认选项**:
- `y` — 执行这一次
- `Enter` / `n` — 拒绝(不执行)
- `a` — 本会话全部放行(不再确认, 适合信任的场景)

用 `--yes` 启动可跳过全部确认(危险, 不建议)。

## 存储池管理

```
pool scan                           # 扫描所有磁盘
pool create big linear <盘1> <盘2>  # 创建 JBOD 池
pool status big                     # 查看状态
pool mount big /mnt/big             # 挂载为虚拟文件系统
pool destroy big                    # 销毁池(数据保留)
```

## 错误捕获

```
catch deepseek --ar --mp 问题
```

程序崩溃后错误自动保存到 `errors.log`:

```
catch --replay               # 查看全部错误
catch --replay 5             # 最近 5 条
catch --clear                # 清空日志
```

## 组件 API 扫描

```
scan_api                      # 生成完整报告(屏幕 + api_scan.txt)
scan_api -p                   # 同时打印到屏幕
scan_api /path/out.txt        # 自定义输出路径
```

## 技巧

- **中文问题时**: DeepSeek 天然支持, 直接用
- **长上下文**: 对话超过 24 轮会自动修剪, 不必担心内存
- **省钱**: 用 `--no-tools` 禁用工具调用(减少 token 消耗)
- **离线测试**: 模拟器 `run.bat` 不需要 API key, 对接 mock 服务器即可

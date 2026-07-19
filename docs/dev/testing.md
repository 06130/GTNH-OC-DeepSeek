# 测试指南

## 模拟器回归测试

每次修改后建议运行以下测试(无需 API key):

### 基础引导

```bash
printf 'uptime\nls /bin\nshutdown\n' | run.bat --quit-at 30
```

验证: 引导成功, uptime > 0, ls 输出非空。

### 组件扫描

```bash
printf 'scan_api -q /home/scan.txt\nshutdown\n' | run.bat --quit-at 40
```

比较输出与 `api_scan.txt` 的组件数和方法数。

### 网络 + wget

```bash
printf 'wget -f https://example.com/ /home/test.html\nshutdown\n' | run.bat --quit-at 50
```

### AR 模式

```bash
python emu\mock_deepseek.py &
printf 'deepseek --ar --no-tools --url=http://127.0.0.1:18923/chat\n测试\nshutdown\n' | run.bat --quit-at 60
taskkill //F //PID $(netstat -ano | grep :18923 | grep LISTENING | awk '{print $NF}')
```

### 长文私聊转发

```bash
python emu\mock_deepseek.py &
printf 'deepseek --ar --no-tools --url=http://127.0.0.1:18923/chat\n长文\nshutdown\n' | run.bat --quit-at 100 --debug
grep sendMessageTo emu/emu.log
```

预期: 8-9 段私聊消息, 每段 < 256 字节。

### 多玩家模式

```bash
printf 'deepseek --mp --no-tools --url=http://127.0.0.1:18923/chat\nAlice\n你好\n/nick Bob\n测试\nexit\nshutdown\n' | run.bat --quit-at 120 --stdin-at 10
```

预期: 能看到 `[Alice]` 和 `[Bob]` 前缀。

### Skill 加载

```bash
printf 'deepseek --no-tools --url=http://...\n测试\nshutdown\n' | run.bat --quit-at 60
```

检查: `[skill]` 警告是否出现, 无崩溃。

### wtrunc 语义

```lua
-- 在模拟器中运行该测试
local unicode = require("unicode")
local ok = pcall(unicode.wtrunc, "short", 100)  -- 必须报错
print("strict wtrunc:", not ok)
```

预期: `strict wtrunc: true`。

## Mock 服务器

`emu/mock_deepseek.py` 监听 127.0.0.1:18923:

| 触发关键词 | 行为 |
|---|---|
| `加` + tools 中有 calc_add | 调用 calc_add(2, 40) |
| `眼镜` + tools 中有 glasses_hud_text | 调用 glasses_hud_text |
| `长文` | 返回 500+ 字符, 测试私聊转发 |
| `多行` | 返回含换行的长回复 |
| 其他 | echo: `消息\|ctx:N\|model:xxx` |

SSE 分片为 8 字节每块, 验证流式累积逻辑。

### Mock 服务器陷阱

- git-bash 下 `kill %1` 杀不掉 Windows Python 进程 → 端口残留导致多实例竞态
- 解决办法: `netstat -ano | grep :18923 | awk '{print $NF}' | sort -u | xargs -n1 taskkill //F //PID`
- 建议每次测试前清理端口

## 真实 API 测试(需要 key)

```bash
# 流式模式
printf 'deepseek 一句话介绍红石\nshutdown\n' | run.bat --quit-at 60

# 非流式模式
printf 'deepseek --no-stream 一句话介绍红石\nshutdown\n' | run.bat --quit-at 60

# 工具调用(需要真实 DeepSeek 返回 tool_calls)
printf 'deepseek 列出本机所有组件\nshutdown\n' | run.bat --quit-at 60
```

## 游戏内测试

```bash
# 探测 AR 眼镜 widget API
/mnt/d15/glasses_probe.lua

# 演示眼镜渲染
/mnt/d15/glasses_demo.lua

# 扫描组件
/mnt/d15/scan_api.lua -q /home/scan.txt

# 错误捕获
/mnt/d15/catch.lua deepseek --ar --mp 测试问题
/mnt/d15/catch.lua --replay
```

## 常见测试失败原因

| 现象 | 原因 |
|---|---|
| 管道命令被吞 | stdin 门控需要光标闪烁; 加 `--stdin-at=10` 或增加引导后等待 |
| CJK 乱码 | Bash 显示层问题; 比 UTF-8 字节, 不比较终端显示 |
| wget 超时 | 该机器网络到 example.com 可能受限; 换 baidu.com 测试 |
| mock 不收请求 | 旧实例残留 18923 端口; 清理端口后重试 |
| 模拟器卡住 | `--quit-at` 未设或太小; stdin 投递时间不足 |

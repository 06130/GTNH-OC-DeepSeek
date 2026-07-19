# 模拟器

## 架构

模拟器由两层组成:

1. **host.py**(Python 宿主): 终端 IO、文件系统后端、键盘翻译、网络
2. **machine.lua**(Lua 5.3 机器层): 组件注册、GPU 渲染、信号队列、沙箱

## host.py 核心接口

host.py 通过 lupa 向机器层注入以下全局变量:

| 函数 | 用途 |
|---|---|
| `host_uptime` | 返回运行秒数(float), 用于 `computer.uptime()` |
| `host_sleep(n)` | 休眠 n 秒(最多 0.05s, 循环给事件机会) |
| `host_write(bytes)` | 写终端(ANSI/VT escape 码) |
| `host_term_size` | 返回终端尺寸(cols, rows) |
| `host_poll_key` | 返回 `(kind, a, b)` 或 nil; 1=key_down, 0=key_up, 2=clipboard |
| `host_next_stdin` | 返回管道输入的一行, 或 nil(门控投递用) |
| `host_shutdown(reboot)` | 退出进程; reboot=true 时 exit code 42, run.bat 重开 |
| `host_take_hard_interrupt` | Ctrl+\\ 或 Ctrl+Break 标记, 返回后重置 |
| `fs_open/read/write/seek/close` | 文件系统后端(root ID 索引) |
| `fs_list/exists/isdir/size/mtime/mkdir/remove/rename/space` | 文件和目录操作 |
| `inet_request/connect/read/write/finish/response/close` | internet 组件后端 |

## 文件系统配额

```python
self.roots = {
    1: os_dir,      # 引导盘(OpenOS 系统), 1MB
    2: tmp_dir,     # tmpfs(.tmpfs/), 64KB, 每次启动清空
    3: hdd_dir,     # HDD(d15c0001...), 2MB
    4: fs3_dir,     # 数据盘(799f9b82...), 12MB
}
self.limits = {1: 1MB, 2: 64KB, 3: 2MB, 4: 12MB} # 配额强制执行在 fs_write
```

## 键盘换算

`host.py` 将 Windows 控制台输入换算为 OC 的 LWJGL 扫描码:

- 普通字符 → `(cp, DIK[ch])`, 符号查 `SHIFTED` 回退
- Enter → `(13, 0x1C)`, Tab → `(9, 0x0F)`, Backspace → `(8, 0x0E)`
- 方向键 → `\x00`/`\xe0` 前缀 + 第二字节查 `SPECIAL`
- Ctrl+字母 → 合成 control_down + key + control_up
- Ctrl+\\ → `hard_irq = True`(硬中断, machine.lua 的 `hardCheck` 抛出)
- Ctrl+] → `quit(0)`(强制退出模拟器)
- Ctrl+Break → `hard_irq = True`

## GPU→终端渲染

machine.lua 的 gpu_api 维护一个字符 buffer(`chars[n]`/`fgs[n]`/`bgs[n]`),每次 `set/fill/copy` 操作生成 ANSI escape 码发给 `host_write`:

- `set`: 逐码点解码 UTF-8, 计算显示宽度, 写 cell + rowAnsi 刷新
- `fill`: 全屏空白用 `ESC[2J`, 行局部用 `ESC[K`; 宽字符正确跨越两列
- `copy`: 全宽垂直位移用 DECSTBM 滚屏; 其他情况逐行重绘

## stdin 门控

管道输入不能随意外投——会被 `os.sleep`/`event.pull` 吃掉。实现逐行门控:

1. 检测软件光标闪烁(同一 cell 连续 2+ 次 gpu 写, 间隔 0.15~2s)
2. 或 GPU 静默超过 3 秒
3. 条件满足时, `host_next_stdin` 获取一行 → push `clipboard` 信号

## 添加新组件

参考 [components.md](components.md)。在 machine.lua 中:

1. 定义地址常量 + API 表
2. `register(addr, "type", api, slot)`
3. 添加到 `getDeviceInfo` 返回表

## 添加新磁盘

1. host.py: `self.roots` + `self.limits` 加条目
2. machine.lua: `register(新uuid, "filesystem", makeFilesystem(root_id, label, size), slot)`

## 调试

- `--debug`: machine.lua 的 `EMU_DEBUG=true`, 组件调用写 `emu/emu.log`
- `--type "cmd\n" --type-at N`: 脚本化键盘输入
- `--quit-at N`: N 秒后自动退出
- Mock 服务器: `python emu/mock_deepseek.py`, 监听 127.0.0.1:18923

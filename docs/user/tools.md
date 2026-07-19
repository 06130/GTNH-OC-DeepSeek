# 工具与 Skill 参考

## 内置工具(AI 自动调用)

| 工具名 | 用途 | 示例 |
|---|---|---|
| `oc_list` | 列出所有组件 | `oc_list filter="redstone"` |
| `oc_methods` | 查看组件方法签名 | `oc_methods component="gpu"` |
| `oc_invoke` | 调用组件方法 | `oc_invoke component="gpu" method="getResolution"` |

## 可用 Skill(存放在 `skills/` 目录)

### 基础工具(demo.lua)

| 工具 | 用途 |
|---|---|
| `sys_status` | 服务器状态: 内存/电量/组件数/网络 |
| `calc_add` | 两数相加(示例 skill) |

### 网络工具(network.lua)

| 工具 | 用途 | 需确认 |
|---|---|---|
| `net_status` | 网卡状态: 有线/无线/端口 | 否 |
| `net_open` | 打开监听端口 | 是 |
| `net_close` | 关闭端口 | 是 |
| `net_send` | 向指定地址发送数据 | 是 |
| `net_broadcast` | 广播数据到邻近设备 | 是 |
| `net_set_wake` | 设置唤醒消息 | 是 |
| `relay_status` | 无线中继器状态 | 否 |
| `relay_set_strength` | 设置信号强度 | 是 |
| `relay_set_repeater` | 开关中继转发 | 是 |

### 存储工具(storage.lua)

| 工具 | 用途 |
|---|---|
| `storage_list` | 所有磁盘的挂载点/容量/占用 |
| `storage_df` | 指定路径的磁盘空间 |
| `storage_find` | 递归搜索文件 |

### 远程 RPC(remote.lua)

| 工具 | 用途 | 需确认 |
|---|---|---|
| `remote_discover` | 扫描网络上的 RPC 服务器 | 否 |
| `remote_list` | 列出远端计算机的组件 | 否 |
| `remote_call` | 调用远端组件方法 | 是 |

### AR 眼镜(glasses.lua)

| 工具 | 用途 |
|---|---|
| `glasses_hud_text` | 在 HUD 上显示文字 |
| `glasses_float_text` | 在世界显示浮空文字 |
| `glasses_cube_marker` | 在世界放置标记立方体 |
| `glasses_remove` | 删除渲染对象 |
| `glasses_players` | 列出佩戴者 |
| `glasses_message` | 向玩家私聊(需确认) |

## 自定义 Skill

在 `skills/` 目录放一个 `.lua` 文件即可。模板:

```lua
return {
  {
    name = "my_tool",
    description = "工具描述",
    run = function(params)
      -- 可访问 component / fs / internet 等所有 OpenOS API
      return {result = "hello"}
    end,
  },
}
```

更多字段: `parameters`(JSON Schema 参数定义), `confirm=true`(需确认), `prompt="追加提示词"`。

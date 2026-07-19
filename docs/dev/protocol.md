# 前后端通信协议

## ds_server ↔ ds_client(mode JSON)

端口: 服务端 12345, 客户端动态(12346)

### 消息类型

| 方向 | type | 必填字段 | 说明 |
|---|---|---|---|
| C→S | `chat` | sid, msg, rport | 发送聊天消息 |
| C→S | `tool_result` | sid, cid, result/error | 工具执行结果 |
| C→S | `control` | sid, cmd, val | 控制: clear/nick |
| S→C | `chunk` | sid, text | 流式文本片段 |
| S→C | `tool_req` | sid, cid, name, args | 要求客户端执行工具 |
| S→C | `tool_wait` | sid | 等待更多 tool_req |
| S→C | `done` | sid, full_len | 本轮回复完成 |
| S→C | `error` | sid, msg | 错误 |
| S→C | `status` | sid, text | 状态文字 |

### 消息流示例

```
C: {"type":"chat", "sid":"abc123", "player":"Alice", "msg":"检查服务器状态", "rport":12346}
S: {"type":"chunk", "sid":"abc123", "text":"正在查看..."}
S: {"type":"tool_req", "sid":"abc123", "cid":"call_1", "name":"sys_status", "args":"{}"}
S: {"type":"tool_wait", "sid":"abc123"}
C: [执行 sys_status]
C: {"type":"tool_result", "sid":"abc123", "cid":"call_1", "result":"{\"free_kb\":3700,...}"}
S: {"type":"chunk", "sid":"abc123", "text":"服务器内存充足"}
S: {"type":"done", "sid":"abc123", "full_len":30}
[C: 如果配置了 context_path, 此时上下文已落盘并释放内存]
```

### 会话生命周期

1. 客户端发第一条 `chat` → 服务端创建 session
2. 服务端调 DeepSeek API → 流式回传 `chunk`(逐片 SSE 转 modem)
3. 如果 API 返回 `tool_calls`:
   - 服务端发 `tool_req`(逐个)
   - 服务端发 `tool_wait`(等待信号)
   - 客户端执行工具 → 回传 `tool_result`
   - 服务端将结果追加到 history → 再次调 API
4. 最终回复 → 服务端发 `done`
5. 如果配置 `context_path`, 服务端调 `releaseSession`:
   - `saveSession(sid, history)` → 写磁盘
   - `s.history = nil` → 释放内存
6. 30 分钟无活动 → `reapSessions` 删除 session + 磁盘文件

### 重连机制

如果会话断开:
- 客户端重新发 `chat` 使用同一 `sid`
- 服务端 `getSession` 检测到 `s.history == nil` → 从磁盘 `loadSession(sid)` 恢复
- 上下文无缝恢复

## RPC 协议(rpc_server ↔ remote_call)

端口: 13370

```
请求: {"type":"rpc","id":42,"component":"redstone","method":"getOutput","args":[5]}
成功: {"type":"rpc_ok","id":42,"result":15}
失败: {"type":"rpc_err","id":42,"error":"component not found"}
```

### 组件解析

`rpc_server` 不要求完整 UUID。按以下优先级解析 `component` 参数:

1. 地址前缀匹配
2. 类型全名匹配
3. 类型子串匹配

### 白名单

```bash
rpc_server --whitelist=349880db-c3be-...,f114ccc0-05cd-...
```

未在白名单的地址收到 `{"type":"rpc_err","error":"access denied"}`。

### 自动发现

客户端 broadcast `RPC_PING` → rpc_server 响应 `RPC_PONG <自己的modem地址>`。超时 3 秒。

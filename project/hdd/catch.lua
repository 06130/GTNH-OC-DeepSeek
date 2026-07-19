-- catch.lua: 错误导出脚本——包裹待测程序, 崩溃时把完整错误信息
-- (消息 + 栈追踪 + 机器状态)同时写到屏幕和日志文件。
--
-- 用法:
--   catch 程序 参数...                        执行并捕获错误
--   catch --now 程序 参数...                  禁用每 tick 节流(适合短命令)
--   catch --tail=N 程序 参数...               日志文件只保留最后 N 条记录(默认 50)
--   catch --out=/path/errors.log 程序...      指定日志路径(默认 ./errors.log)
--   catch --clear                             清空日志文件
--   catch --replay                            打印日志全部内容
--   catch --replay N                          打印最近 N 条

local component = require("component")
local computer = require("computer")
local fs = require("filesystem")
local process = require("process")
local shell = require("shell")

local args, opts = shell.parse(...)

-- catch 自己的选项(其余透传给子程序)
local catchKeys = {out = true, tail = true, now = true, clear = true, replay = true}

local self_dir = fs.path(os.getenv("_") or "/catch.lua") or "/"
local log_path = opts.out or fs.concat(self_dir, "errors.log")
local tail_limit = tonumber(opts.tail) or 50

-- 子程序参数: 位置参数从 args[2] 起 + 透传未被 catch 消费的 flag
local child_args = {}
for i = 2, #args do
  child_args[#child_args + 1] = args[i]
end
local child_flags = {}
for k, v in pairs(opts) do
  if not catchKeys[k] then
    if type(v) == "boolean" then
      child_args[#child_args + 1] = "--" .. k
      child_flags[#child_flags + 1] = "--" .. k
    elseif type(v) == "string" then
      child_args[#child_args + 1] = "--" .. k .. "=" .. v
      child_flags[#child_flags + 1] = "--" .. k .. "=" .. v
    elseif type(v) == "number" then
      local s = "--" .. k .. "=" .. tostring(v)
      child_args[#child_args + 1] = s
      child_flags[#child_flags + 1] = s
    end
  end
end

-- 清空
if opts.clear then
  local f = io.open(log_path, "w")
  if f then f:close() print("已清空: " .. log_path) end
  return 0
end

-- 回放
if opts.replay then
  local n = tonumber(opts.replay)
  local f = io.open(log_path, "r")
  if not f then io.stderr:write("日志文件不存在\n") return 1 end
  local lines = {}
  for line in f:lines() do lines[#lines + 1] = line end
  f:close()
  local start = n and math.max(1, #lines - n + 1) or 1
  for i = start, #lines do io.write(lines[i], "\n") end
  return 0
end

-- 无参数
if #args == 0 then
  print("用法: catch 待测程序 参数...")
  print("选项: --out=路径  --tail=N  --now  --clear  --replay [N]")
  return 0
end

----------------------------------------------------------------------
-- 执行

local prog_path = shell.resolve(args[1], "lua")
if not prog_path then
  io.stderr:write("找不到程序: " .. tostring(args[1]) .. "\n")
  return 1
end

local code = loadfile(prog_path)
if not code then
  io.stderr:write(string.format("无法加载 %s\n", tostring(prog_path)))
  return 1
end

-- 捕获输出缓冲(不想污染终端可以重定向, 但通常保留)
local ok, err = xpcall(function()
  code(table.unpack(child_args, 1, #child_args))
end, function(msg)
  return tostring(msg) .. "\n" .. debug.traceback(nil, 2)
end)

if ok then
  return 0  -- 正常退出
end

----------------------------------------------------------------------
-- 构建错误报告

local now = os.date("%Y-%m-%d %H:%M:%S")
local entry = {}
entry[#entry + 1] = string.rep("=", 60)
entry[#entry + 1] = string.format("TIME   : %s  (uptime %.1fs)", now, computer.uptime())
entry[#entry + 1] = string.format("MACHINE: %s", computer.address())
entry[#entry + 1] = string.format("MEMORY : %d KB free / %d KB total",
  math.floor(computer.freeMemory() / 1024), math.floor(computer.totalMemory() / 1024))
entry[#entry + 1] = string.format("PROGRAM: %s", prog_path)
entry[#entry + 1] = string.format("ARGS   : %s", table.concat(child_flags, " "))
entry[#entry + 1] = string.rep("-", 60)
entry[#entry + 1] = tostring(err)
entry[#entry + 1] = string.rep("=", 60)
entry[#entry + 1] = ""

local report = table.concat(entry, "\n")

-- 屏幕
io.stderr:write(report)

-- 滚动日志
local lines = {}
local f = io.open(log_path, "r")
if f then
  for line in f:lines() do lines[#lines + 1] = line end
  f:close()
end
lines[#lines + 1] = report
while #lines > tail_limit do table.remove(lines, 1) end
local fw = io.open(log_path, "w")
if fw then
  fw:write(table.concat(lines, "\n") .. "\n")
  fw:close()
  io.stderr:write(string.format("错误已写入: %s  (保留最近 %d 条)\n", log_path, tail_limit))
else
  io.stderr:write("警告: 无法写入日志文件(磁盘只读或已满)\n")
end

return 2

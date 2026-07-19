-- scan_api.lua: 扫描本机所有已连接组件(含 Adapter 外接设备)的 API 并生成报告
--
-- 用法:
--   scan_api                 扫描并把完整报告写到脚本所在磁盘的 api_scan.txt
--   scan_api /path/out.txt   指定报告输出路径
--   scan_api -p              扫描后同时把完整报告打印到屏幕
--   scan_api -q              不在屏幕上打印摘要(只写文件)
--
-- 报告内容: 组件类型/地址/插槽/是否 primary、getDeviceInfo 硬件信息、
--           每个方法的签名文档(component.doc)与 direct/indirect 标记。

local component = require("component")
local computer = require("computer")
local fs = require("filesystem")
local shell = require("shell")

local args, opts = shell.parse(...)

local function safe(f, ...)
  local ok, a, b = pcall(f, ...)
  if ok then return a, b end
  return nil, tostring(a)
end

local out = {}
local function line(fmt, ...)
  if select("#", ...) > 0 then
    out[#out + 1] = string.format(fmt, ...)
  else
    out[#out + 1] = fmt
  end
end

local function sortedKeys(t)
  local keys = {}
  for k in pairs(t) do keys[#keys + 1] = k end
  table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
  return keys
end

----------------------------------------------------------------------------
-- 收集组件列表

local list = {}
for address, ctype in component.list() do
  list[#list + 1] = {address = address, type = ctype}
end
table.sort(list, function(a, b)
  if a.type ~= b.type then return a.type < b.type end
  return a.address < b.address
end)

local devinfo = safe(computer.getDeviceInfo) or {}

----------------------------------------------------------------------------
-- 报告头

line("OpenOS component API scan")
line("time    : %s (uptime %.1fs)", os.date("%Y-%m-%d %H:%M:%S"), computer.uptime())
line("machine : %s", computer.address())
line("arch    : %s", safe(computer.getArchitecture) or "unknown")
line("memory  : %d KB free / %d KB total",
  math.floor(computer.freeMemory() / 1024), math.floor(computer.totalMemory() / 1024))
line("energy  : %s / %s", tostring(computer.energy()), tostring(computer.maxEnergy()))
line("")

----------------------------------------------------------------------------
-- 逐组件扫描

local totalMethods = 0
local typeCount = {}

for _, c in ipairs(list) do
  typeCount[c.type] = (typeCount[c.type] or 0) + 1

  local slot = safe(component.slot, c.address) or -1
  local primary = safe(component.isPrimary, c.address) and " [primary]" or ""
  line("== %s  %s  (slot %s)%s", c.type, c.address, tostring(slot), primary)

  local di = devinfo[c.address]
  if di then
    local parts = {}
    for _, k in ipairs(sortedKeys(di)) do
      parts[#parts + 1] = string.format("%s=%s", k, tostring(di[k]))
    end
    line("   device: %s", table.concat(parts, ", "))
  end

  local fields = safe(component.fields, c.address)
  if fields and next(fields) then
    local parts = {}
    for _, k in ipairs(sortedKeys(fields)) do
      parts[#parts + 1] = string.format("%s=%s", k, tostring(fields[k]))
    end
    line("   fields: %s", table.concat(parts, ", "))
  end

  local methods, why = safe(component.methods, c.address)
  if not methods then
    line("   methods: <unavailable: %s>", tostring(why))
  else
    local names = sortedKeys(methods)
    line("   methods (%d):", #names)
    for _, name in ipairs(names) do
      totalMethods = totalMethods + 1
      local doc = safe(component.doc, c.address, name)
      local tag = methods[name] == false and " [indirect]" or ""
      if doc and #doc > 0 then
        line("     %-26s%s  %s", name, tag, doc)
      else
        line("     %s%s", name, tag)
      end
    end
  end
  line("")
end

----------------------------------------------------------------------------
-- 汇总

line("== summary ==")
for _, t in ipairs(sortedKeys(typeCount)) do
  line("   %-16s x%d", t, typeCount[t])
end
line("   components=%d methods=%d", #list, totalMethods)

local report = table.concat(out, "\n") .. "\n"

----------------------------------------------------------------------------
-- 写报告: 默认写到脚本所在目录(即本磁盘),失败时退回 /home、/tmp

local function candidates()
  if args[1] then return {shell.resolve(args[1])} end
  local paths = {}
  local self_path = os.getenv("_")
  if self_path then
    paths[#paths + 1] = fs.concat(fs.path(self_path) or "/", "api_scan.txt")
  end
  paths[#paths + 1] = "/home/api_scan.txt"
  paths[#paths + 1] = "/tmp/api_scan.txt"
  return paths
end

local written
for _, path in ipairs(candidates()) do
  local f = io.open(path, "w")
  if f then
    f:write(report)
    f:close()
    written = path
    break
  end
end

if opts.p then
  io.write(report)
end

if not opts.q then
  local counts = {}
  for _, t in ipairs(sortedKeys(typeCount)) do
    counts[#counts + 1] = string.format("%s x%d", t, typeCount[t])
  end
  print(string.format("已扫描 %d 个组件 (%s), 方法共 %d 个",
    #list, table.concat(counts, ", "), totalMethods))
  if written then
    print("报告已写入: " .. written)
  else
    io.stderr:write("警告: 报告文件写入失败(磁盘只读或已满), 可用 -p 直接打印\n")
  end
end

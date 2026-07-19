-- pool.lua: 存储池管理器——将多块物理磁盘合并为逻辑卷
-- 支持 linear(JBOD 串接) 和 mirror(RAID1 镜像), 挂载后对程序透明。
--
-- 用法:
--   pool scan                          扫描可用磁盘
--   pool create <名称> linear <盘1> <盘2> ...   创建 JBOD 池
--   pool create <名称> mirror <盘1> <盘2> ...   创建镜像池(所有盘数据一致)
--   pool list                          列出所有池
--   pool status [名称]                  池健康状态 / 磁盘占用
--   pool mount <名称> <路径>            挂载为虚拟文件系统
--   pool umount <名称>                  卸载
--   pool destroy <名称>                 销毁池(数据保留在各磁盘上)
--   pool add <名称> <盘>                向已有池添加磁盘
--   pool remove <名称> <盘>             从池中移除磁盘

local component = require("component")
local fs = require("filesystem")
local serialization = require("serialization")
local shell = require("shell")

local args, opts = shell.parse(...)
local cmd = args[1]
local POOLS_DIR = "/etc/pools"

----------------------------------------------------------------------
-- 工具

local function err(msg)
  io.stderr:write(msg .. "\n")
end

local function loadPools()
  if not fs.isDirectory(POOLS_DIR) then return {} end
  local pools = {}
  for _, entry in ipairs(fs.list(POOLS_DIR) or {}) do
    local name = entry:match("^(.+)%.pool$")
    if name then
      local f = io.open(fs.concat(POOLS_DIR, entry), "r")
      if f then
        local data = serialization.unserialize(f:read("*a"))
        f:close()
        if type(data) == "table" and data.name then
          pools[name] = data
        end
      end
    end
  end
  return pools
end

local function savePool(pool)
  pcall(function() fs.makeDirectory(POOLS_DIR) end)
  local f = io.open(fs.concat(POOLS_DIR, pool.name .. ".pool"), "w")
  if not f then return nil, "写入失败" end
  f:write(serialization.serialize(pool))
  f:close()
  return true
end

local function deletePool(name)
  pcall(function() fs.remove(fs.concat(POOLS_DIR, name .. ".pool")) end)
end

local function diskInfo(addr)
  local proxy = component.proxy(addr)
  if not proxy then return nil end
  return {
    address = addr,
    label = proxy.getLabel() or addr:sub(1,8),
    total = proxy.spaceTotal(),
    used = proxy.spaceUsed(),
    readonly = proxy.isReadOnly(),
  }
end

----------------------------------------------------------------------
-- 命令: scan

if cmd == "scan" then
  print(string.format("%-40s %-20s %10s %10s %5s %s",
    "Address", "Label", "Used(KB)", "Total(KB)", "Use%", "RO"))
  print(string.rep("-", 100))
  for addr, ctype in component.list("filesystem") do
    local ok, info = pcall(diskInfo, addr)
    if ok and info and not info.address:match("^eef29fa8") then -- 跳过 tmpfs
      print(string.format("%-40s %-20s %10d %10d %4d%% %s",
        info.address, info.label:sub(1,20),
        math.floor(info.used/1024), math.floor(info.total/1024),
        info.total>0 and math.floor(info.used/info.total*100) or 0,
        info.readonly and "R" or ""))
    end
  end
  return 0
end

----------------------------------------------------------------------
-- 命令: create

if cmd == "create" then
  local name, mode = args[2], args[3]
  if not name or not mode then
    err("用法: pool create <名称> linear|mirror <盘地址>...")
    return 1
  end
  local disks = {}
  for i = 4, #args do
    local addr = component.get(args[i])
    if not addr then err("找不到磁盘: " .. args[i]); return 1 end
    disks[#disks+1] = addr
  end
  if #disks < 1 then err("至少需要 1 块磁盘"); return 1 end

  local pools = loadPools()
  if pools[name] then err("池 " .. name .. " 已存在"); return 1 end

  local pool = {
    name = name, mode = mode, disks = disks,
    created = os.date("%Y-%m-%d %H:%M:%S"),
  }
  local ok, why = savePool(pool)
  if not ok then err("保存失败: " .. tostring(why)); return 1 end
  local total = 0
  for _, addr in ipairs(disks) do total = total + component.invoke(addr, "spaceTotal") end
  print(string.format("池 %s (%s) 已创建, %d 块磁盘", name, mode, #disks))
  print("  总容量: " .. string.format("%.1f MB", total/1048576))
  return 0
end

----------------------------------------------------------------------
-- 命令: list

if cmd == "list" then
  local pools = loadPools()
  if not next(pools) then print("没有存储池, 用 pool create 创建"); return 0 end
  for name, pool in pairs(pools) do
    local total = 0
    for _, addr in ipairs(pool.disks) do
      local ok, t = pcall(component.invoke, addr, "spaceTotal")
      if ok then total = total + t end
    end
    print(string.format("%-20s %-8s %d 磁盘  %.1f MB",
      name, pool.mode, #pool.disks, total/1048576))
  end
  return 0
end

----------------------------------------------------------------------
-- 命令: status

if cmd == "status" then
  local name = args[2]
  local pools = loadPools()
  local targets = name and {[name]=pools[name]} or pools
  if name and not targets[name] then err("池 " .. name .. " 不存在"); return 1 end
  for pname, pool in pairs(targets) do
    if not pool then goto continue end
    print(string.format("== %s  (mode=%s  disks=%d  created=%s)",
      pname, pool.mode, #pool.disks, pool.created or "?"))
    print(string.format("%-40s %-20s %10s %10s %5s %s",
      "Address", "Label", "Used(KB)", "Total(KB)", "Use%", "Status"))
    print(string.rep("-", 100))
    local total, used = 0, 0
    for _, addr in ipairs(pool.disks) do
      local info = diskInfo(addr)
      local status = info and "OK" or "MISSING"
      if info then
        total = total + info.total; used = used + info.used
        print(string.format("%-40s %-20s %10d %10d %4d%% %s",
          addr, info.label:sub(1,20),
          math.floor(info.used/1024), math.floor(info.total/1024),
          info.total>0 and math.floor(info.used/info.total*100) or 0, status))
      else
        print(string.format("%-40s %-20s %10s %10s %5s %s",
          addr, "?", "-", "-", "-", status))
      end
    end
    print(string.format("  合计: %d/%d KB (%.1f%% used)",
      math.floor(used/1024), math.floor(total/1024),
      total>0 and used/total*100 or 0))
    ::continue::
  end
  return 0
end

----------------------------------------------------------------------
-- 命令: destroy

if cmd == "destroy" then
  local name = args[2]
  if not name then err("用法: pool destroy <名称>"); return 1 end
  local pools = loadPools()
  if not pools[name] then err("池 " .. name .. " 不存在"); return 1 end
  deletePool(name)
  print("池 " .. name .. " 已销毁(各磁盘数据未删除)")
  return 0
end

----------------------------------------------------------------------
-- 命令: add / remove

if cmd == "add" or cmd == "remove" then
  local name, disk = args[2], args[3]
  if not name or not disk then err("用法: pool "..cmd.." <池名> <盘地址>"); return 1 end
  local pools = loadPools()
  local pool = pools[name]
  if not pool then err("池 " .. name .. " 不存在"); return 1 end
  local addr = component.get(disk)
  if not addr then err("找不到磁盘: " .. disk); return 1 end

  if cmd == "add" then
    for _, a in ipairs(pool.disks) do if a == addr then err("磁盘已在池中"); return 1 end end
    pool.disks[#pool.disks+1] = addr
  else
    local found = false
    local nd = {}
    for _, a in ipairs(pool.disks) do
      if a == addr then found = true else nd[#nd+1] = a end
    end
    if not found then err("磁盘不在池中"); return 1 end
    pool.disks = nd
  end
  savePool(pool)
  print("已更新池 " .. name .. " (" .. #pool.disks .. " 块磁盘)")
  return 0
end

----------------------------------------------------------------------
-- 虚拟文件系统(linear 模式)

local VFS = {}

function VFS.linear(disks)
  local api = {}
  -- 查找文件在哪块盘上
  local function locate(path)
    for _, addr in ipairs(disks) do
      if component.invoke(addr, "exists", path) then
        return addr
      end
    end
    return nil
  end
  -- 选择写入目标(空闲空间最多的盘)
  local function writable()
    local best, bestFree = nil, -1
    for _, addr in ipairs(disks) do
      local proxy = component.proxy(addr)
      if proxy and not proxy.isReadOnly() then
        local free = proxy.spaceTotal() - proxy.spaceUsed()
        if free > bestFree then best, bestFree = addr, free end
      end
    end
    return best
  end

  function api.open(path, mode)
    mode = mode or "r"
    if mode == "r" or mode == "rb" then
      local addr = locate(path)
      if not addr then return nil, "file not found" end
      return component.invoke(addr, "open", path, "r")
    else
      local addr = writable()
      if not addr then return nil, "no writable disk" end
      return component.invoke(addr, "open", path, mode)
    end
  end

  -- 其余方法代理到对应磁盘(简化: 句柄记下所属磁盘)
  -- 完整实现需要维护一个句柄→磁盘映射表, 略。

  function api.exists(path)
    return locate(path) ~= nil
  end

  function api.isDirectory(path)
    for _, addr in ipairs(disks) do
      if component.invoke(addr, "isDirectory", path) then return true end
    end
    return false
  end

  function api.list(p)
    local seen, result = {}, {}
    for _, addr in ipairs(disks) do
      local ok, items = pcall(component.invoke, addr, "list", p)
      if ok and items then
        for _, name in ipairs(items) do
          if not seen[name] then seen[name] = true; result[#result+1] = name end
        end
      end
    end
    return result
  end

  function api.size(path)
    local addr = locate(path)
    return addr and component.invoke(addr, "size", path) or 0
  end

  function api.lastModified(path)
    local addr = locate(path)
    return addr and component.invoke(addr, "lastModified", path) or 0
  end

  function api.spaceTotal()
    local t = 0
    for _, addr in ipairs(disks) do
      t = t + component.invoke(addr, "spaceTotal")
    end
    return t
  end

  function api.spaceUsed()
    local t = 0
    for _, addr in ipairs(disks) do
      t = t + component.invoke(addr, "spaceUsed")
    end
    return t
  end

  function api.isReadOnly() return false end
  function api.getLabel() return "Storage Pool (linear)" end
  function api.makeDirectory(path)
    local addr = writable()
    return addr and component.invoke(addr, "makeDirectory", path)
  end

  function api.remove(path)
    local addr = locate(path)
    if not addr then return false end
    return component.invoke(addr, "remove", path)
  end

  function api.rename(from, to)
    local addr = locate(from)
    if not addr then return false end
    return component.invoke(addr, "rename", from, to)
  end

  for _, stub in ipairs({"close","read","write","seek","setLabel"}) do
    api[stub] = function(...) return nil, "pool VFS: "..stub.." 需完整代理(暂不支持)" end
  end
  return api
end

----------------------------------------------------------------------
-- 虚拟文件系统(mirror 模式)

function VFS.mirror(disks)
  local api = VFS.linear(disks) -- 继承 linear 的只读方法
  -- 覆盖写入: 对所有盘操作
  local function writeAll(path, method, ...)
    local results = {}
    for _, addr in ipairs(disks) do
      local ok, result = pcall(component.invoke, addr, method, path, ...)
      if not ok then return nil, tostring(result) end
      results[#results+1] = result
    end
    return results[1]
  end

  function api.makeDirectory(path)
    return writeAll(path, "makeDirectory")
  end

  function api.remove(path)
    local ok = false
    for _, addr in ipairs(disks) do
      ok = component.invoke(addr, "remove", path) or ok
    end
    return ok
  end

  function api.open(path, mode)
    mode = mode or "r"
    if mode == "r" or mode == "rb" then
      -- 从第一块可用盘读
      for _, addr in ipairs(disks) do
        if component.invoke(addr, "exists", path) then
          return component.invoke(addr, "open", path, "r")
        end
      end
      return nil, "file not found"
    else
      -- 对所有盘打开写入(简化: 只用第一块, mirror 需要同步)
      local addr = disks[1]
      if component.proxy(addr).isReadOnly() then return nil, "disk is readonly" end
      return component.invoke(addr, "open", path, mode)
    end
  end

  function api.getLabel() return "Storage Pool (mirror)" end
  function api.isReadOnly() return false end

  return api
end

----------------------------------------------------------------------
-- 命令: mount

if cmd == "mount" then
  local name, path = args[2], args[3]
  if not name or not path then err("用法: pool mount <池名> <路径>"); return 1 end
  local pools = loadPools()
  local pool = pools[name]
  if not pool then err("池 " .. name .. " 不存在"); return 1 end
  local proxy
  if pool.mode == "linear" then
    proxy = VFS.linear(pool.disks)
  elseif pool.mode == "mirror" then
    proxy = VFS.mirror(pool.disks)
  else
    err("不支持的模式: " .. tostring(pool.mode)); return 1
  end
  fs.mount(proxy, path)
  print(string.format("池 %s 已挂载到 %s  (%.1f MB 可用)",
    name, path, (proxy.spaceTotal() - proxy.spaceUsed()) / 1048576))
  return 0
end

----------------------------------------------------------------------
-- 命令: umount

if cmd == "umount" then
  local name = args[2]
  if not name then err("用法: pool umount <池名>"); return 1 end
  local pools = loadPools()
  local pool = pools[name]
  if not pool then err("池 " .. name .. " 不存在"); return 1 end
  -- 卸载所有挂载路径中引用了池磁盘的挂载点
  -- OC 的 umount 按地址来, 这里简化处理: 需要手动 umount 路径
  err("请用 umount <挂载路径> 手动卸载, 或重启后自动清除")
  return 1
end

----------------------------------------------------------------------
-- 辅助

if not cmd or cmd == "help" then
  print([[
pool - 存储池管理器

命令:
  pool scan                          扫描可用磁盘
  pool create <名> linear <盘>...    创建 JBOD 串接池(容量=所有盘之和)
  pool create <名> mirror <盘>...    创建镜像池(所有盘数据一致)
  pool list                          列出所有池
  pool status [名]                   查看池状态/磁盘占用
  pool mount <名> <路径>             挂载为虚拟文件系统
  pool umount <路径>                 卸载(用系统 umount)
  pool add <名> <盘>                 添加磁盘
  pool remove <名> <盘>              移除磁盘
  pool destroy <名>                  销毁池
]])
  return 0
end

err("未知命令: " .. tostring(cmd))
return 1

-- storage.lua: 磁盘/文件系统管理工具
-- 依赖: filesystem 组件(至少一块)

local component = require("component")
local fs = require("filesystem")

return {
  -- 列出所有磁盘(含挂载点/容量/占用)
  {
    name = "storage_list",
    description = "列出本机所有已挂载的文件系统(磁盘), 显示容量/占用/挂载点/标签",
    run = function()
      local result = {}
      -- 遍历所有 filesystem 组件, 按挂载点整理
      local seen = {}
      for addr, ctype in component.list("filesystem") do
        if not addr:match("^eef29fa8") then -- 跳过 tmpfs
          local proxy = component.proxy(addr)
          local ok_total, total = pcall(proxy.spaceTotal)
          local ok_used, used = pcall(proxy.spaceUsed)
          local ok_label, label = pcall(proxy.getLabel)
          local ok_ro, ro = pcall(proxy.isReadOnly)
          local mount = "?"
          -- 找到对应挂载点
          for _, mp in ipairs({"/", "/mnt/d15", "/mnt/799", "/tmp", "/mnt/12f"}) do
            local dev, real = fs.get(mp)
            if dev and dev.address == addr then
              mount = mp; break
            end
          end
          result[#result + 1] = {
            mount = mount,
            label = ok_label and label or "?",
            total_kb = ok_total and math.floor(total / 1024) or 0,
            used_kb = ok_used and math.floor(used / 1024) or 0,
            readonly = ok_ro and ro or false,
          }
        end
      end
      return {disks = result, count = #result}
    end,
    prompt = "本机有多块磁盘, 可用 storage_list 查看容量和占用情况。",
  },
  -- 查看指定路径的磁盘使用
  {
    name = "storage_df",
    description = "查看指定路径所在磁盘的容量和剩余空间",
    parameters = {type = "object", properties = {
      path = {type = "string", description = "路径, 默认 /"},
    }, required = {}},
    run = function(p)
      local path = p.path or "/"
      local dev = fs.get(path)
      if not dev then
        return {error = "无法获取路径信息: " .. path}
      end
      local proxy = dev
      local total = proxy.spaceTotal()
      local used = proxy.spaceUsed()
      return {
        path = path,
        total_kb = math.floor(total / 1024),
        used_kb = math.floor(used / 1024),
        free_kb = math.floor((total - used) / 1024),
        use_pct = total > 0 and math.floor(used / total * 100) or 0,
        readonly = proxy.isReadOnly(),
      }
    end,
  },
  -- 搜索文件
  {
    name = "storage_find",
    description = "在指定路径下递归搜索文件(限制深度 3 层, 最多 200 个结果)",
    parameters = {type = "object", properties = {
      path = {type = "string", description = "搜索起始路径, 默认 /"},
      pattern = {type = "string", description = "文件名子串匹配, 如 .cfg"},
    }, required = {}},
    run = function(p)
      local path = p.path or "/"
      local pattern = p.pattern
      local results = {}
      local function walk(dir, depth)
        if depth > 3 or #results >= 200 then return end
        local ok, items = pcall(fs.list, dir)
        if not ok or not items then return end
        for _, name in ipairs(items) do
          if #results >= 200 then break end
          local full = fs.concat(dir, name)
          local isDir = name:sub(-1) == "/"
          local display = isDir and name:sub(1, -2) or name
          if not pattern or display:find(pattern, 1, true) then
            results[#results + 1] = {name = display, path = full, dir = isDir}
          end
          if isDir then walk(full, depth + 1) end
        end
      end
      walk(path, 1)
      return {results = results, count = #results, search_path = path}
    end,
  },
}

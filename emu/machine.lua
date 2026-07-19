-- OpenComputers machine-layer emulation for running OpenOS outside the game.
-- Runs inside lupa (real Lua 5.3). The Python host (host.py) provides:
--   host_uptime() -> number (seconds since boot)
--   host_sleep(seconds)
--   host_write(bytes)            -- raw ANSI/VT output to the real terminal
--   host_term_size() -> cols, rows
--   host_poll_key() -> kind, a, b  -- kind: 1=key_down, 0=key_up, 2=clipboard; nil if none
--   host_shutdown(reboot)        -- never returns (exit code 42 on reboot)
--   host_exit(code)              -- never returns
--   host_log(bytes)
--   fs_open(root, path, mode) / fs_read(h, n) / fs_write(h, data) / fs_seek(h, whence, off)
--   fs_close(h) / fs_list(root, path) / fs_exists / fs_isdir / fs_size / fs_mtime
--   fs_mkdir / fs_remove / fs_rename / fs_space(root)
-- Globals set by host: EMU_BOOT_ADDR, EMU_DEBUG

local host_uptime, host_sleep, host_write = host_uptime, host_sleep, host_write
local host_term_size, host_poll_key = host_term_size, host_poll_key
local host_shutdown, host_exit, host_log = host_shutdown, host_exit, host_log

local BOOT_ADDR   = EMU_BOOT_ADDR
local HDD_ADDR    = EMU_HDD_ADDR
local FS3_ADDR    = "799f9b82-3a20-41d9-9524-822a000ebe5d"  -- 12 MB data disk
local TMP_ADDR    = "eef29fa8-66d4-4c28-9cb2-6a25dd06c9b2"
local MODEM_ADDR  = "349880db-c3be-44df-975d-80e814f621b1"
local RELAY_ADDR  = "f114ccc0-05cd-43d1-9937-30ad945e1e24"
local GPU_ADDR    = "6ad48d0c-2e35-4d7f-8ce5-a5ef2e69cd10"
local SCREEN_ADDR = "0e94ce2b-9b3c-4b23-8b93-3ce33a1774fd"
local KB_ADDR     = "9e12aa74-cdbb-4d68-8b32-c26fe779cbee"
local EEPROM_ADDR = "c0ffee00-2f0e-4c93-9f6e-0dead0eeeb01"
local INTERNET_ADDR = "7a393a39-f3b4-4873-bf88-65dd661da3b6"
local COMPUTER_ADDR = "ca7e11aa-e5f7-4f5f-a2cc-e2ff92b2aa88"

local TOTAL_MEMORY = 4096 * 1024   -- upgraded server (was 2048)
local VENDOR = "MightyPirates GmbH & Co. KG"

local function log(...)
  if not EMU_DEBUG then return end
  local parts = {}
  for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
  host_log(table.concat(parts, " "))
end

local function checkArg(n, have, ...)
  have = type(have)
  local function check(want, ...)
    if not want then
      return false
    else
      return have == want or check(...)
    end
  end
  if not check(...) then
    local msg = string.format("bad argument #%d (%s expected, got %s)",
                              n, table.concat({...}, " or "), have)
    error(msg, 3)
  end
end

----------------------------------------------------------------------------
-- unicode API (UTF-8 based, tolerant of invalid bytes)

local unicode = {}
do
  -- sorted ranges of East Asian wide/fullwidth codepoints
  local wide = {
    {0x1100, 0x115F}, {0x2329, 0x232A}, {0x2E80, 0x303E}, {0x3041, 0x33FF},
    {0x3400, 0x4DBF}, {0x4E00, 0x9FFF}, {0xA000, 0xA4CF}, {0xA960, 0xA97F},
    {0xAC00, 0xD7A3}, {0xF900, 0xFAFF}, {0xFE10, 0xFE19}, {0xFE30, 0xFE6F},
    {0xFF00, 0xFF60}, {0xFFE0, 0xFFE6}, {0x1F300, 0x1F64F}, {0x1F900, 0x1F9FF},
    {0x20000, 0x2FFFD}, {0x30000, 0x3FFFD},
  }

  local function cpWidth(cp)
    for i = 1, #wide do
      local r = wide[i]
      if cp < r[1] then break end
      if cp <= r[2] then return 2 end
    end
    return 1
  end

  -- decode char starting at byte i; returns codepoint, next byte index
  local function decode(s, i)
    local b = s:byte(i)
    if not b then return nil end
    if b < 0x80 then return b, i + 1 end
    local len, cp
    if b >= 0xF0 then len, cp = 4, b % 8
    elseif b >= 0xE0 then len, cp = 3, b % 16
    elseif b >= 0xC0 then len, cp = 2, b % 32
    else return b, i + 1 end -- stray continuation byte
    for k = 1, len - 1 do
      local c = s:byte(i + k)
      if not c or c < 0x80 or c >= 0xC0 then return b, i + 1 end
      cp = cp * 64 + (c % 64)
    end
    return cp, i + len
  end

  -- array of char byte-start positions
  local function positions(s)
    local pos, i = {}, 1
    while i <= #s do
      pos[#pos + 1] = i
      local _, ni = decode(s, i)
      i = ni
    end
    return pos
  end

  function unicode.char(...)
    local ok, s = pcall(utf8.char, ...)
    if ok then return s end
    return "?"
  end

  function unicode.len(s)
    checkArg(1, s, "string")
    return #positions(s)
  end

  function unicode.sub(s, i, j)
    checkArg(1, s, "string")
    checkArg(2, i, "number")
    checkArg(3, j, "number", "nil")
    i = math.floor(i)
    j = math.floor(j or -1)
    local pos = positions(s)
    local n = #pos
    if i < 0 then i = math.max(n + i + 1, 1) elseif i == 0 then i = 1 end
    if j < 0 then j = n + j + 1 elseif j > n then j = n end
    if n == 0 or i > j then return "" end
    local sb = pos[i]
    if not sb then return "" end
    local eb = j < n and pos[j + 1] - 1 or #s
    return s:sub(sb, eb)
  end

  function unicode.upper(s) checkArg(1, s, "string") return s:upper() end
  function unicode.lower(s) checkArg(1, s, "string") return s:lower() end

  function unicode.reverse(s)
    checkArg(1, s, "string")
    local pos = positions(s)
    local out = {}
    for k = #pos, 1, -1 do
      local sb = pos[k]
      local eb = pos[k + 1] and pos[k + 1] - 1 or #s
      out[#out + 1] = s:sub(sb, eb)
    end
    return table.concat(out)
  end

  function unicode.charWidth(s)
    checkArg(1, s, "string")
    local cp = decode(s, 1)
    if not cp then return 1 end
    return cpWidth(cp)
  end

  function unicode.isWide(s)
    return unicode.charWidth(s) == 2
  end

  function unicode.wlen(s)
    checkArg(1, s, "string")
    local w, i = 0, 1
    while i <= #s do
      local cp, ni = decode(s, i)
      w = w + cpWidth(cp)
      i = ni
    end
    return w
  end

  -- longest prefix whose width is strictly less than count.
  -- Real OC throws a Java StringIndexOutOfBoundsException when count
  -- exceeds the string's total width; reproduce that strictness here.
  function unicode.wtrunc(s, count)
    checkArg(1, s, "string")
    checkArg(2, count, "number")
    local w, i = 0, 1
    while i <= #s do
      local cp, ni = decode(s, i)
      w = w + cpWidth(cp)
      if w >= count then return s:sub(1, i - 1) end
      i = ni
    end
    local n = 0
    for _ in s:gmatch("[^\128-\191]") do n = n + 1 end
    error(string.format("Index %d out of bounds for length %d", n, n), 2)
  end

  -- expose decoder for the gpu renderer
  unicode._decode, unicode._cpWidth = decode, cpWidth
end

-- Emulator kill switch (Ctrl+\ / Ctrl+Break): raise in the running program,
-- mirroring what OpenOS's own hard interrupt does (data.signal == error).
local function hardCheck()
  if host_take_hard_interrupt() then
    error("interrupted", 0)
  end
end

----------------------------------------------------------------------------
-- signal queue

local sig_queue, sig_head, sig_tail = {}, 1, 0

local function pushSignal(name, ...)
  checkArg(1, name, "string")
  if sig_tail - sig_head >= 511 then return false end
  sig_tail = sig_tail + 1
  sig_queue[sig_tail] = table.pack(name, ...)
  return true
end

local function popSignal()
  if sig_head > sig_tail then return nil end
  local t = sig_queue[sig_head]
  sig_queue[sig_head] = nil
  sig_head = sig_head + 1
  return t
end

local function drainHostKeys()
  while true do
    local kind, a, b = host_poll_key()
    if kind == nil then break end
    if kind == 1 then
      pushSignal("key_down", KB_ADDR, a, b, "debugger")
    elseif kind == 0 then
      pushSignal("key_up", KB_ADDR, a, b, "debugger")
    elseif kind == 2 then
      pushSignal("clipboard", KB_ADDR, a, "debugger")
    end
  end
end

-- "Stdin gating": deliver piped stdin one line at a time, only when OpenOS
-- appears to be waiting at an interactive read (software cursor blink
-- detected, or GPU silent for a few seconds). Undisciplined delivery gets
-- eaten by os.sleep / event.pull loops inside running programs.
local gpu_last_act = 0
local blink_x, blink_y, blink_count, blink_last = -1, -1, 0, 0

local function gpuBlink(x, y)
  local now = host_uptime()
  local gap = now - blink_last
  blink_last = now
  if x == blink_x and y == blink_y and gap >= 0.15 and gap <= 2.0 then
    blink_count = blink_count + 1
  elseif gap >= 0.15 then
    blink_x, blink_y, blink_count = x, y, 0
  end
  -- gap < 0.15 at the same cell: cursor save/restore churn, keep the count
end

local function gpuBulk()
  gpu_last_act = host_uptime()
  blink_count = 0
end

local function stdinFeed()
  if sig_head <= sig_tail then return end -- signals pending, don't pile on
  if blink_count < 2 and host_uptime() - gpu_last_act < 3.0 then return end
  local line = host_next_stdin()
  if not line then return end
  blink_count = 0
  gpu_last_act = host_uptime()
  pushSignal("clipboard", KB_ADDR, line, "debugger")
end

----------------------------------------------------------------------------
-- component registry

local components = {}  -- address -> {type=..., api=..., slot=...}
local component = {}

local proxy_cache = setmetatable({}, {__mode = "v"})

function component.list(filter, exact)
  checkArg(1, filter, "string", "nil")
  local result = {}
  for address, c in pairs(components) do
    if filter == nil
      or (exact and c.type == filter)
      or (not exact and c.type:find(filter, 1, true))
    then
      result[address] = c.type
    end
  end
  local key
  return setmetatable(result, {__call = function()
    local value
    key, value = next(result, key)
    return key, value
  end})
end

function component.type(address)
  checkArg(1, address, "string")
  local c = components[address]
  if c then return c.type end
  return nil, "no such component"
end

function component.slot(address)
  checkArg(1, address, "string")
  local c = components[address]
  if c then return c.slot or -1 end
  return nil, "no such component"
end

function component.methods(address)
  checkArg(1, address, "string")
  local c = components[address]
  if not c then return nil, "no such component" end
  local result = {}
  for name in pairs(c.api) do result[name] = true end
  return result
end

function component.doc(address, method)
  checkArg(1, address, "string")
  checkArg(2, method, "string")
  local c = components[address]
  if not c then return nil, "no such component" end
  return nil
end

function component.fields(address)
  checkArg(1, address, "string")
  local c = components[address]
  if not c then return nil, "no such component" end
  return {}
end

function component.invoke(address, method, ...)
  checkArg(1, address, "string")
  checkArg(2, method, "string")
  local c = components[address]
  if not c then error("no such component", 2) end
  local f = c.api[method]
  if not f then error("no such method (" .. c.type .. "." .. method .. ")", 2) end
  return f(...)
end

function component.proxy(address)
  checkArg(1, address, "string")
  local c = components[address]
  if not c then return nil, "no such component" end
  local cached = proxy_cache[address]
  if cached then return cached end
  local proxy = {address = address, type = c.type, slot = c.slot or -1, fields = {}}
  for name, f in pairs(c.api) do proxy[name] = f end
  proxy_cache[address] = proxy
  return proxy
end

local function register(address, ctype, api, slot)
  components[address] = {type = ctype, api = api, slot = slot or -1}
end

----------------------------------------------------------------------------
-- filesystem components (backed by host fs_* functions)

local function makeFilesystem(root, label, total)
  local api = {}
  local current_label = label

  function api.open(path, mode)
    checkArg(1, path, "string")
    checkArg(2, mode, "string", "nil")
    return fs_open(root, path, mode or "r")
  end

  function api.read(handle, count)
    checkArg(1, handle, "number")
    checkArg(2, count, "number")
    if count ~= count or count == math.huge then count = 2 ^ 20 end
    return fs_read(handle, math.max(0, math.min(count, 2 ^ 20)))
  end

  function api.write(handle, data)
    checkArg(1, handle, "number")
    checkArg(2, data, "string")
    return fs_write(handle, data)
  end

  function api.seek(handle, whence, offset)
    checkArg(1, handle, "number")
    checkArg(2, whence, "string")
    checkArg(3, offset, "number")
    if whence ~= "set" and whence ~= "cur" and whence ~= "end" then
      error("invalid mode", 2)
    end
    return fs_seek(handle, whence, math.floor(offset))
  end

  function api.close(handle)
    checkArg(1, handle, "number")
    return fs_close(handle)
  end

  function api.list(path)
    checkArg(1, path, "string")
    local joined, err = fs_list(root, path)
    if not joined then return nil, err end
    local result = {}
    for name in joined:gmatch("[^\n]+") do
      result[#result + 1] = name
    end
    return result
  end

  function api.exists(path) checkArg(1, path, "string") return fs_exists(root, path) end
  function api.isDirectory(path) checkArg(1, path, "string") return fs_isdir(root, path) end
  function api.size(path) checkArg(1, path, "string") return fs_size(root, path) end
  function api.lastModified(path) checkArg(1, path, "string") return fs_mtime(root, path) end
  function api.makeDirectory(path) checkArg(1, path, "string") return fs_mkdir(root, path) end
  function api.remove(path) checkArg(1, path, "string") return fs_remove(root, path) end

  function api.rename(from, to)
    checkArg(1, from, "string")
    checkArg(2, to, "string")
    return fs_rename(root, from, to)
  end

  function api.spaceUsed() return fs_space(root) end
  function api.spaceTotal() return total or 1024 * 1024 * 1024 end
  function api.isReadOnly() return false end
  function api.getLabel() return current_label end
  function api.setLabel(value)
    checkArg(1, value, "string")
    current_label = value
    return current_label
  end

  return api
end

----------------------------------------------------------------------------
-- gpu + screen (renders to the real terminal via ANSI/VT escape codes)

local gpu_api, screen_api
do
  local cols, rows = host_term_size()
  local MAXW = math.min(cols or 80, 160)
  local MAXH = math.min(rows or 25, 50)

  local W, H = MAXW, MAXH
  local VW, VH = W, H
  local fg, bg = 0xFFFFFF, 0x000000
  local bound_screen = nil

  -- cell buffers; chars[i] == "" means shadow cell (right half of a wide char)
  local chars, fgs, bgs = {}, {}, {}

  local function clearBuffer()
    for i = 1, W * H do
      chars[i], fgs[i], bgs[i] = " ", fg, bg
    end
  end
  clearBuffer()

  local out_fg, out_bg = -1, -1  -- colors currently active in the terminal

  local function sgr(f, b)
    if f == out_fg and b == out_bg then return "" end
    out_fg, out_bg = f, b
    return string.format("\27[38;2;%d;%d;%d;48;2;%d;%d;%dm",
      math.floor(f / 65536) % 256, math.floor(f / 256) % 256, f % 256,
      math.floor(b / 65536) % 256, math.floor(b / 256) % 256, b % 256)
  end

  local function move(x, y)
    return string.format("\27[%d;%dH", y, x)
  end

  -- rebuild terminal output for row y, cells x1..x2, from the buffer
  local function rowAnsi(parts, y, x1, x2)
    x1, x2 = math.max(1, x1), math.min(W, x2)
    if x1 > x2 then return end
    parts[#parts + 1] = move(x1, y)
    for x = x1, x2 do
      local i = (y - 1) * W + x
      local c = chars[i]
      if c == "" then -- shadow cell
        if x == x1 then parts[#parts + 1] = sgr(fgs[i], bgs[i]) ; parts[#parts + 1] = " " end
        -- otherwise covered by the wide char to the left
      else
        parts[#parts + 1] = sgr(fgs[i], bgs[i])
        parts[#parts + 1] = c
      end
    end
  end

  local decode, cpWidth = unicode._decode, unicode._cpWidth

  gpu_api = {}

  function gpu_api.bind(address, reset)
    checkArg(1, address, "string")
    if not components[address] or components[address].type ~= "screen" then
      return nil, "invalid screen"
    end
    bound_screen = address
    return true
  end

  function gpu_api.getScreen() return bound_screen end

  function gpu_api.maxResolution() return MAXW, MAXH end
  function gpu_api.getResolution() return W, H end

  function gpu_api.setResolution(w, h)
    checkArg(1, w, "number")
    checkArg(2, h, "number")
    w, h = math.floor(w), math.floor(h)
    if w < 1 or h < 1 or w > MAXW or h > MAXH then
      error("unsupported resolution", 2)
    end
    local changed = w ~= W or h ~= H
    W, H, VW, VH = w, h, w, h
    clearBuffer()
    host_write(sgr(fg, bg) .. "\27[2J\27[H")
    if changed then
      pushSignal("screen_resized", bound_screen or SCREEN_ADDR, w, h)
    end
    return changed
  end

  function gpu_api.getViewport() return VW, VH end

  function gpu_api.setViewport(w, h)
    checkArg(1, w, "number")
    checkArg(2, h, "number")
    if w < 1 or h < 1 or w > W or h > H then
      error("unsupported viewport size", 2)
    end
    local changed = w ~= VW or h ~= VH
    VW, VH = w, h
    return changed
  end

  function gpu_api.getDepth() return 8 end
  function gpu_api.setDepth(depth) return "EightBit" end
  function gpu_api.maxDepth() return 8 end

  function gpu_api.setForeground(value, palette)
    checkArg(1, value, "number")
    local old = fg
    fg = math.floor(value) % 0x1000000
    return old
  end

  function gpu_api.setBackground(value, palette)
    checkArg(1, value, "number")
    local old = bg
    bg = math.floor(value) % 0x1000000
    return old
  end

  function gpu_api.getForeground() return fg, false end
  function gpu_api.getBackground() return bg, false end

  function gpu_api.get(x, y)
    checkArg(1, x, "number")
    checkArg(2, y, "number")
    x, y = math.floor(x), math.floor(y)
    if x < 1 or x > W or y < 1 or y > H then
      error("index out of bounds", 2)
    end
    local i = (y - 1) * W + x
    local c = chars[i]
    if c == "" then c = " " end
    return c, fgs[i], bgs[i]
  end

  function gpu_api.set(x, y, value, vertical)
    hardCheck()
    checkArg(1, x, "number")
    checkArg(2, y, "number")
    checkArg(3, value, "string")
    x, y = math.floor(x), math.floor(y)
    if vertical then
      local yy = y
      local i = 1
      while i <= #value and yy <= H do
        local cp, ni = decode(value, i)
        local ch = value:sub(i, ni - 1)
        if yy >= 1 then
          gpu_api.set(x, yy, ch)
        end
        i = ni
        yy = yy + 1
      end
      return true
    end

    if y < 1 or y > H or x > W then return true end
    local parts = {}
    local emit_from = nil
    local written = 0
    local xx = x
    local i = 1
    while i <= #value and xx <= W do
      local cp, ni = decode(value, i)
      local ch = value:sub(i, ni - 1)
      local cw = cpWidth(cp)
      if xx + cw - 1 > W then break end       -- wide char does not fit
      if xx >= 1 then
        emit_from = emit_from or xx
        written = written + 1
        local idx = (y - 1) * W + xx
        chars[idx], fgs[idx], bgs[idx] = ch, fg, bg
        if cw == 2 then
          chars[idx + 1], fgs[idx + 1], bgs[idx + 1] = "", fg, bg
        end
        -- if we overwrote the right half of a wide char, blank its left half
        if xx > 1 then
          local left = (y - 1) * W + xx - 1
          if chars[left] ~= "" and unicode._cpWidth((unicode._decode(chars[left], 1)) or 32) == 2 then
            chars[left] = " "
            emit_from = math.min(emit_from, xx - 1)
          end
        end
      end
      i = ni
      xx = xx + cw
    end
    -- if we cut a wide char in half at the end, blank its shadow
    if xx <= W then
      local idx = (y - 1) * W + xx
      if chars[idx] == "" then
        chars[idx] = " "
      end
    end
    if emit_from then
      rowAnsi(parts, y, emit_from, math.min(xx - 1 + 1, W))
      host_write(table.concat(parts))
    end
    if written == 1 then
      gpuBlink(emit_from, y)
    elseif written > 1 then
      gpuBulk()
    end
    return true
  end

  function gpu_api.fill(x, y, w, h, ch)
    hardCheck()
    gpuBulk()
    checkArg(1, x, "number")
    checkArg(2, y, "number")
    checkArg(3, w, "number")
    checkArg(4, h, "number")
    checkArg(5, ch, "string")
    x, y, w, h = math.floor(x), math.floor(y), math.floor(w), math.floor(h)
    local cp = decode(ch, 1)
    if not cp then return nil, "invalid fill value" end
    local cw = cpWidth(cp)
    local first = unicode.sub(ch, 1, 1)

    local x1, y1 = math.max(1, x), math.max(1, y)
    local x2, y2 = math.min(W, x + w - 1), math.min(H, y + h - 1)
    if x1 > x2 or y1 > y2 then return true end

    -- full-screen blank: use a plain clear
    if first == " " and x1 == 1 and y1 == 1 and x2 == W and y2 == H then
      for i = 1, W * H do chars[i], fgs[i], bgs[i] = " ", fg, bg end
      host_write(sgr(fg, bg) .. "\27[2J")
      return true
    end

    local parts = {}
    for yy = y1, y2 do
      local xx = x1
      while xx <= x2 do
        local idx = (yy - 1) * W + xx
        if xx + cw - 1 <= x2 then
          chars[idx], fgs[idx], bgs[idx] = first, fg, bg
          if cw == 2 then
            chars[idx + 1], fgs[idx + 1], bgs[idx + 1] = "", fg, bg
          end
        else
          chars[idx], fgs[idx], bgs[idx] = " ", fg, bg
        end
        xx = xx + cw
      end
      if first == " " and x2 == W then
        parts[#parts + 1] = move(x1, yy) .. sgr(fg, bg) .. "\27[K"
      else
        rowAnsi(parts, yy, x1, x2)
      end
    end
    host_write(table.concat(parts))
    return true
  end

  function gpu_api.copy(x, y, w, h, tx, ty)
    hardCheck()
    gpuBulk()
    checkArg(1, x, "number")
    checkArg(2, y, "number")
    checkArg(3, w, "number")
    checkArg(4, h, "number")
    checkArg(5, tx, "number")
    checkArg(6, ty, "number")
    x, y, w, h = math.floor(x), math.floor(y), math.floor(w), math.floor(h)
    tx, ty = math.floor(tx), math.floor(ty)
    if w <= 0 or h <= 0 or (tx == 0 and ty == 0) then return true end

    -- copy inside the cell buffer (iterate in a safe order)
    local ys, ye, ystep = y, y + h - 1, 1
    if ty > 0 then ys, ye, ystep = y + h - 1, y, -1 end
    for sy = ys, ye, ystep do
      local dy = sy + ty
      if dy >= 1 and dy <= H and sy >= 1 and sy <= H then
        local xs, xe, xstep = x, x + w - 1, 1
        if tx > 0 then xs, xe, xstep = x + w - 1, x, -1 end
        for sx = xs, xe, xstep do
          local dx = sx + tx
          if dx >= 1 and dx <= W and sx >= 1 and sx <= W then
            local si = (sy - 1) * W + sx
            local di = (dy - 1) * W + dx
            chars[di], fgs[di], bgs[di] = chars[si], fgs[si], bgs[si]
          end
        end
      end
    end

    local parts = {}
    if tx == 0 and x <= 1 and x + w - 1 >= W then
      -- full-width vertical move: let the terminal scroll a region, then
      -- repaint only the rows that the scroll left behind
      local top = math.max(1, math.min(y, y + ty))
      local bottom = math.min(H, math.max(y + h - 1, y + h - 1 + ty))
      local n = math.min(math.abs(ty), bottom - top + 1)
      parts[#parts + 1] = string.format("\27[%d;%dr", top, bottom)
      parts[#parts + 1] = ty < 0 and string.format("\27[%dS", n)
                                  or string.format("\27[%dT", n)
      parts[#parts + 1] = "\27[r"
      -- repaint rows vacated by the scroll (they still hold old buffer data)
      if ty < 0 then
        for yy = math.max(top, bottom - n + 1), bottom do rowAnsi(parts, yy, 1, W) end
      else
        for yy = top, math.min(bottom, top + n - 1) do rowAnsi(parts, yy, 1, W) end
      end
    else
      local dy1 = math.max(1, y + ty)
      local dy2 = math.min(H, y + h - 1 + ty)
      for yy = dy1, dy2 do
        rowAnsi(parts, yy, x + tx, x + w - 1 + tx)
      end
    end
    host_write(table.concat(parts))
    return true
  end

  screen_api = {
    getKeyboards = function() return {KB_ADDR} end,
    getAspectRatio = function() return 1.0, 1.0 end,
    isOn = function() return true end,
    turnOn = function() return false end,
    turnOff = function() return false end,
    isPrecise = function() return false end,
    setPrecise = function(v) return false end,
    isTouchModeInverted = function() return false end,
    setTouchModeInverted = function(v) return false end,
  }
end

----------------------------------------------------------------------------
-- eeprom component

local eeprom_api
do
  local code = "-- Emulated Lua BIOS. The real BIOS lives in host.py/machine.lua;\n" ..
               "-- this stub only exists so that tools like `flash` have data to read.\n"
  local data = BOOT_ADDR
  local label = "EEPROM (Lua BIOS)"
  eeprom_api = {
    get = function() return code end,
    set = function(value) checkArg(1, value, "string", "nil") code = value or "" return true end,
    getData = function() return data end,
    setData = function(value) checkArg(1, value, "string", "nil") data = value or "" return true end,
    getLabel = function() return label end,
    setLabel = function(value) checkArg(1, value, "string") label = value return label end,
    getSize = function() return 4096 end,
    getDataSize = function() return 256 end,
    getChecksum = function() return "00000000" end,
    makeReadonly = function() return false end,
  }
end

----------------------------------------------------------------------------
-- internet component (real HTTP/TCP via host threads)

local internet_api
do
  local function encodeHeaders(headers)
    if not headers then return nil end
    local parts = {}
    for k, v in pairs(headers) do
      parts[#parts + 1] = tostring(k) .. "\1" .. tostring(v)
    end
    return table.concat(parts, "\2")
  end

  local function decodeHeaders(data)
    local result = {}
    if data and #data > 0 then
      for entry in data:gmatch("[^\2]+") do
        local k, v = entry:match("^([^\1]*)\1(.*)$")
        if k and #k > 0 then
          result[k] = result[k] or {}
          table.insert(result[k], v)
        end
      end
    end
    return result
  end

  internet_api = {
    isHttpEnabled = function() return true end,
    isTcpEnabled = function() return true end,
  }

  function internet_api.request(url, post, headers, method)
    checkArg(1, url, "string")
    checkArg(2, post, "string", "nil")
    checkArg(3, headers, "table", "nil")
    checkArg(4, method, "string", "nil")
    local id, err = inet_request(url, post, encodeHeaders(headers), method)
    if not id then return nil, err end
    return {
      finishConnect = function() return inet_finish(id) end,
      read = function(n)
        checkArg(1, n, "number", "nil")
        return inet_read(id, n or 8192)
      end,
      response = function()
        local code, message, raw = inet_response(id)
        if not code then return nil end
        return code, message, decodeHeaders(raw)
      end,
      close = function() return inet_close(id) end,
    }
  end

  function internet_api.connect(address, port)
    checkArg(1, address, "string")
    checkArg(2, port, "number", "nil")
    local host = address
    if not port then
      local h, p = address:match("^(.*):(%d+)$")
      if not h then return nil, "address could not be parsed or no valid port given" end
      host, port = h, tonumber(p)
    end
    local id, err = inet_connect(host, port)
    if not id then return nil, err end
    return {
      finishConnect = function() return inet_finish(id) end,
      read = function(n)
        checkArg(1, n, "number", "nil")
        return inet_read(id, n or 8192)
      end,
      write = function(data)
        checkArg(1, data, "string")
        return inet_write(id, data)
      end,
      close = function() return inet_close(id) end,
      id = function() return tostring(id) end,
    }
  end
end

----------------------------------------------------------------------------
-- computer API

local computer = {}

computer.address = function() return COMPUTER_ADDR end
computer.tmpAddress = function() return TMP_ADDR end
computer.uptime = host_uptime

local mem_baseline = 0

function computer.freeMemory()
  local used = math.max(0, math.floor(collectgarbage("count") * 1024) - mem_baseline)
  return math.max(0, computer.totalMemory() - used)
end

function computer.totalMemory() return TOTAL_MEMORY end
function computer.energy() return 2700.0 end
function computer.maxEnergy() return 2700.0 end

computer.pushSignal = pushSignal

local pending_stop = false

function computer.pullSignal(timeout)
  local deadline = host_uptime() + (tonumber(timeout) or math.huge)
  while true do
    if pending_stop then host_shutdown(false) end
    hardCheck()
    drainHostKeys()
    stdinFeed()
    local signal = popSignal()
    if signal then
      return table.unpack(signal, 1, signal.n)
    end
    local remaining = deadline - host_uptime()
    if remaining <= 0 then return end
    host_sleep(remaining < 0.02 and remaining or 0.02)
  end
end

function computer.beep(frequency, duration)
  host_write("\7")
end

function computer.shutdown(reboot)
  host_shutdown(not not reboot)
end

function computer.getDeviceInfo()
  -- field values mirror the upgraded server machine (api_scan.txt)
  return {
    [COMPUTER_ADDR] = {class = "system", description = "Server", vendor = VENDOR, product = "Blader", capacity = "17"},
    [EEPROM_ADDR] = {class = "memory", description = "EEPROM", vendor = VENDOR, product = "FlashStick2k", capacity = "4096", size = "4096"},
    [BOOT_ADDR] = {class = "volume", description = "Filesystem", vendor = VENDOR, product = "MPFS.21.6", capacity = "1073741", size = "1048576", clock = "80/80/40"},
    [HDD_ADDR] = {class = "volume", description = "Filesystem", vendor = VENDOR, product = "MPFS.21.6", capacity = "2147483", size = "2097152", clock = "140/140/60"},
    [FS3_ADDR] = {class = "volume", description = "Filesystem", vendor = VENDOR, product = "MPFS.21.6", capacity = "12884901", size = "12582912", clock = "300/300/120"},
    [TMP_ADDR] = {class = "volume", description = "Filesystem", vendor = VENDOR, product = "MPFS.21.6", capacity = "67108", size = "65536", clock = "260/260/100"},
    [GPU_ADDR] = {class = "display", description = "Graphics controller", vendor = VENDOR, product = "MPG3000 GTZ", capacity = "8000", width = "8"},
    [SCREEN_ADDR] = {class = "display", description = "Text buffer", vendor = VENDOR, product = "Text Screen V0", capacity = "8000", width = "8"},
    [KB_ADDR] = {class = "input", description = "Keyboard", vendor = VENDOR, product = "Fancytyper MX-Stone"},
    [INTERNET_ADDR] = {class = "communication", description = "Internet modem", vendor = VENDOR, product = "SuperLink X-D4NK"},
    [MODEM_ADDR] = {class = "network", description = "Ethernet controller", vendor = VENDOR, product = "42i520 (MPN-01)", capacity = "8192", size = "16", width = "8", version = "1.0"},
    [RELAY_ADDR] = {class = "network", description = "Wireless access point", vendor = VENDOR, product = "Relay"},
  }
end

function computer.getProgramLocations() return {} end
function computer.users() return end
function computer.addUser(name) return nil, "not supported in emulator" end
function computer.removeUser(name) return false end
function computer.getArchitecture() return "Lua 5.3" end
function computer.setArchitecture(arch) return nil, "not supported in emulator" end

-- BIOS-provided functions (normally defined by the Lua BIOS EEPROM)
function computer.getBootAddress()
  return eeprom_api.getData()
end
function computer.setBootAddress(address)
  return eeprom_api.setData(address)
end

----------------------------------------------------------------------------
-- glasses component (OpenGlasses AR stub)
-- Method surface reproduced from an in-game probe (glasses_api.txt): widget
-- methods are callable tables, per-type sets match exactly. No rendering;
-- state is kept and calls are written to emu.log with --debug.

local glasses_api
do
  local widgets = {}
  local next_widget_id = 1

  local function cb(fn)
    -- OpenGlasses exposes widget methods as callable tables, mimic that
    return setmetatable({}, {__call = function(_, ...) return fn(...) end})
  end

  local function glog(id, name, ...)
    if not EMU_DEBUG then return end
    local parts = {}
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring((select(i, ...))) end
    host_log(string.format("[glasses] #%d %s(%s)", id, name, table.concat(parts, ", ")))
  end

  -- caps: color, pos2, pos3, rot, scale, text, size, verts=N, item,
  --       through, vdist, look
  local function makeWidget(caps)
    local id = next_widget_id
    next_widget_id = next_widget_id + 1
    local st = {
      visible = true, alpha = 1.0, scale = 1.0, color = {1, 1, 1},
      pos = {0, 0, 0}, rot = {0}, text = "", size = {0, 0},
      vertices = {}, item = "", through = false, vdist = 0, look = false,
    }
    local w = {}
    local function method(name, fn)
      w[name] = cb(function(...)
        glog(id, name, ...)
        return fn(...)
      end)
    end

    method("getID", function() return id end)
    method("isVisible", function() return st.visible end)
    method("setVisible", function(v) st.visible = not not v return true end)

    if caps.color then
      method("setColor", function(r, g, b) st.color = {r, g, b} return true end)
      method("getColor", function() return table.unpack(st.color) end)
      method("setAlpha", function(a) st.alpha = a return true end)
      method("getAlpha", function() return st.alpha end)
    end
    if caps.pos2 then
      method("setPosition", function(x, y) st.pos = {x, y} return true end)
      method("getPosition", function() return st.pos[1], st.pos[2] end)
    end
    if caps.pos3 then
      method("set3DPos", function(x, y, z) st.pos = {x, y, z} return true end)
      method("get3DPos", function() return table.unpack(st.pos) end)
    end
    if caps.rot then
      method("setRotation", function(...) st.rot = table.pack(...) return true end)
      method("getRotation", function() return table.unpack(st.rot, 1, st.rot.n or #st.rot) end)
    end
    if caps.scale then
      method("setScale", function(s) st.scale = s return true end)
      method("getScale", function() return st.scale end)
    end
    if caps.text then
      method("setText", function(t) st.text = tostring(t) return true end)
      method("getText", function() return st.text end)
    end
    if caps.size then
      method("setSize", function(a, b) st.size = {a, b} return true end)
      method("getSize", function() return st.size[1], st.size[2] end)
    end
    if caps.verts then
      method("setVertex", function(i, ...)
        st.vertices[math.floor(tonumber(i) or 0)] = table.pack(...)
        return true
      end)
      method("getVertexCount", function() return caps.verts end)
    end
    if caps.item then
      method("setItem", function(...) st.item = tostring((...)) return true end)
      method("getItem", function() return st.item end)
    end
    if caps.through then
      method("setVisibleThroughObjects", function(v) st.through = not not v return true end)
      method("isVisibleThroughObjects", function() return st.through end)
    end
    if caps.vdist then
      method("setViewDistance", function(d) st.vdist = d return true end)
      method("getViewDistance", function() return st.vdist end)
    end
    if caps.look then
      method("setLookingAt", function(...) st.look = ... return true end)
      method("getLookingAt", function() return st.look end)
    end

    widgets[id] = w
    return w
  end

  local types = {
    addTextLabel    = {color = true, pos2 = true, rot = true, scale = true, text = true},
    addRect         = {color = true, pos2 = true, size = true},
    addDot          = {color = true, pos2 = true, scale = true},
    addQuad         = {color = true, verts = 4},
    addTriangle     = {color = true, verts = 3},
    addItem         = {pos2 = true, rot = true, scale = true, item = true},
    addFloatingText = {color = true, pos3 = true, scale = true, text = true,
                       through = true, vdist = true, look = true},
    addCube3D       = {color = true, pos3 = true, scale = true,
                       through = true, vdist = true, look = true},
    addDot3D        = {color = true, pos3 = true, scale = true,
                       through = true, vdist = true},
    addLine3D       = {color = true, scale = true, verts = 2, through = true},
    addQuad3D       = {color = true, verts = 4, through = true},
    addTriangle3D   = {color = true, verts = 3, through = true},
  }

  glasses_api = {}
  for name, caps in pairs(types) do
    glasses_api[name] = function()
      return makeWidget(caps)
    end
  end

  function glasses_api.getBindPlayers() return "debugger" end

  function glasses_api.getObjectCount()
    local n = 0
    for _ in pairs(widgets) do n = n + 1 end
    return n
  end

  function glasses_api.newUniqueKey()
    return math.random(1, 2 ^ 30)
  end

  function glasses_api.removeObject(id)
    checkArg(1, id, "number")
    if widgets[id] then
      widgets[id] = nil
      return true
    end
    return false
  end

  function glasses_api.removeAll()
    widgets = {}
  end

  function glasses_api.sendChatAs(player, message)
    checkArg(1, player, "string")
    checkArg(2, message, "string")
    if EMU_DEBUG then host_log("[glasses] sendChatAs " .. player .. ": " .. message) end
    return true
  end

  function glasses_api.sendMessageTo(player, message)
    checkArg(1, player, "string")
    checkArg(2, message, "string")
    if EMU_DEBUG then host_log("[glasses] sendMessageTo " .. player .. ": " .. message) end
    return true
  end
end

----------------------------------------------------------------------------
-- register components (slots match the scanned in-game machine)

local computer_component_api = {
  beep = function(frequency, duration) return computer.beep(frequency, duration) end,
  getDeviceInfo = function() return computer.getDeviceInfo() end,
  getProgramLocations = function() return computer.getProgramLocations() end,
  isRunning = function() return true end,
  start = function() return false end,
  stop = function() pending_stop = true return true end,
}

register(BOOT_ADDR, "filesystem", makeFilesystem(1, "OpenOS", 1024 * 1024), 10)
register(TMP_ADDR, "filesystem", makeFilesystem(2, "tmpfs", 64 * 1024))
register(HDD_ADDR, "filesystem", makeFilesystem(3, "hdd", EMU_HDD_SIZE), 11)
register(FS3_ADDR, "filesystem", makeFilesystem(4, "data", 12 * 1024 * 1024))
register(GPU_ADDR, "gpu", gpu_api, 0)
register(SCREEN_ADDR, "screen", screen_api)
register(KB_ADDR, "keyboard", {})
register(EEPROM_ADDR, "eeprom", eeprom_api, 9)
register(INTERNET_ADDR, "internet", internet_api, 14)
register(COMPUTER_ADDR, "computer", computer_component_api)
register("d5f67820-4a6a-42a6-a991-80eb036d39dd", "glasses", glasses_api)
register(MODEM_ADDR, "modem", modem_api, 15)
register(RELAY_ADDR, "relay", relay_api)

----------------------------------------------------------------------------
-- sandbox (what machine.lua provides to init.lua in real OpenComputers)

local sandbox
sandbox = {
  assert = assert,
  error = error,
  getmetatable = getmetatable,
  ipairs = ipairs,
  next = next,
  pairs = pairs,
  pcall = pcall,
  rawequal = rawequal,
  rawget = rawget,
  rawlen = rawlen,
  rawset = rawset,
  select = select,
  setmetatable = setmetatable,
  tonumber = tonumber,
  tostring = tostring,
  type = type,
  xpcall = xpcall,
  checkArg = checkArg,
  collectgarbage = collectgarbage,
  _VERSION = _VERSION,

  coroutine = coroutine,
  string = string,
  table = table,
  math = math,
  debug = debug,
  utf8 = utf8,
  bit32 = bit32, -- may be nil on plain 5.3; OpenOS falls back to /lib/bit32.lua

  os = {
    clock = os.clock,
    -- OC's machine layer tolerates float timestamps (OpenOS passes ms/1000)
    date = function(format, t)
      return os.date(format, t and math.floor(t) or nil)
    end,
    difftime = os.difftime,
    time = function(t)
      if type(t) == "number" then return math.floor(t) end
      return os.time(t)
    end,
  },

  component = component,
  computer = computer,
  unicode = unicode,
}
sandbox._G = sandbox

function sandbox.load(ld, source, mode, env)
  return load(ld, source, mode, env or sandbox)
end

----------------------------------------------------------------------------
-- boot: read /init.lua from the boot filesystem and run it (BIOS behavior)

local function crash(reason)
  local msg = "machine crashed!\n" .. tostring(reason)
  host_log(msg)
  host_write("\27[0m\27[99;1H\r\n" .. msg:gsub("\n", "\r\n") .. "\r\n")
  host_exit(1)
end

local function readInit()
  local handle, reason = component.invoke(BOOT_ADDR, "open", "/init.lua")
  if not handle then
    return nil, "no init.lua in boot filesystem: " .. tostring(reason)
  end
  local buffer = ""
  repeat
    local data = component.invoke(BOOT_ADDR, "read", handle, math.huge)
    buffer = buffer .. (data or "")
  until not data
  component.invoke(BOOT_ADDR, "close", handle)
  return buffer
end

local code, reason = readInit()
if not code then crash(reason) end

local init, load_err = load(code, "=init.lua", "bt", sandbox)
if not init then crash(load_err) end

collectgarbage("collect")
mem_baseline = math.floor(collectgarbage("count") * 1024)

local ok, err = xpcall(init, function(msg)
  return tostring(msg) .. "\n" .. debug.traceback(nil, 2)
end)
if not ok then
  crash(err)
else
  -- init.lua returned (normally it never does): treat as power-off
  host_shutdown(false)
end

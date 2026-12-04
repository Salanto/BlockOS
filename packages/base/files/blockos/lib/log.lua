--- The system log: one small file, rotated once (one old copy). Writing never raises:
-- a full disk must not stop whatever is logging.
-- @module log

local config = import("config")
local paths = import("paths")

local log = {}

config.define("blockos.log.max_size", {
  description = "Bytes the system log may grow to before it is rotated (one old copy).",
  default = 8192,
  type = "number",
})

--- Real time as text (os.date with no argument is the in-game day).
local function now_text()
  return os.date("!%Y-%m-%d %H:%M:%S", math.floor(os.epoch("utc") / 1000))
end

local function rotate(path)
  local max_size = config.get("blockos.log.max_size")
  if fs.exists(path) and fs.getSize(path) > max_size then
    local old = path .. ".1"
    if fs.exists(old) then
      fs.delete(old)
    end
    fs.move(path, old)
  end
end

--- Append one line.
-- @tparam string level "INFO", "WARN" or "ERROR"
-- @tparam string source Who logs, e.g. a service name.
-- @tparam string format string.format pattern
function log.write(level, source, format, ...)
  local ok, message = pcall(string.format, format, ...)
  if not ok then
    message = tostring(format)
  end
  pcall(function()
    local path = paths.log()
    local dir = fs.getDir(path)
    if not fs.exists(dir) then
      fs.makeDir(dir)
    end
    rotate(path)
    local handle = fs.open(path, "ab")
    handle.write(string.format("%s [%s] %s: %s\n", now_text(), level, source, message))
    handle.close()
  end)
end

--- A logger for one source: { info, warn, error }, each function(format, ...).
-- @tparam string source
-- @treturn table
function log.for_source(source)
  return {
    info = function(format, ...) log.write("INFO", source, format, ...) end,
    warn = function(format, ...) log.write("WARN", source, format, ...) end,
    error = function(format, ...) log.write("ERROR", source, format, ...) end,
  }
end

return log

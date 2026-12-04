-- BlockOS loader, installed as /startup.lua.
--
-- It is the only BlockOS code that runs before /blockos is known to be whole, so it is
-- self-contained (no import). It:
--   1. finishes an install whose swap was cut short (see installer), or drops one that
--      never got that far,
--   2. runs the supervisor (/blockos/boot.lua),
--   3. when the supervisor crashes or returns: logs it, waits and reboots, waiting longer
--      after each crash in a row. It never leaves a plain shell behind.
--
-- There is no rollback and no safe mode: a bad version is fixed by installing a better
-- one from the server.
--
-- Tests load this file with ("--test", prefix) and get its steps as functions.

local mode, prefix = ...
prefix = prefix or ""

local ROOT = prefix .. "/blockos"
local STAGING = prefix .. "/blockos.new"
local OLD = prefix .. "/blockos.old"
local SWAP_STATE = prefix .. "/etc/blockos/swap"
local CRASHES = prefix .. "/etc/blockos/crashes"
local LOG_FILE = prefix .. "/var/log/blockos.log"

--- Seconds to wait before the first reboot after a crash; doubles per crash in a row.
local FIRST_DELAY = 5
--- The longest wait between reboots.
local MAX_DELAY = 300
--- A crash this long (ms) after the previous one starts the count again.
local RESET_MS = 10 * 60 * 1000

local function read_file(path)
  if not fs.exists(path) then
    return nil
  end
  local handle = fs.open(path, "rb")
  if not handle then
    return nil
  end
  local data = handle.readAll()
  handle.close()
  return data
end

-- Write a small file; a failure (full disk) is ignored: the boot must go on.
local function write_file(path, data)
  pcall(function()
    local dir = fs.getDir(path)
    if not fs.exists(dir) then
      fs.makeDir(dir)
    end
    local handle = fs.open(path, "wb")
    handle.write(data)
    handle.close()
  end)
end

local function delete(path)
  if fs.exists(path) then
    fs.delete(path)
  end
end

--- Finish or drop an install. The installer writes "swap" only once the new tree in
-- STAGING is complete and checked, then moves ROOT to OLD, STAGING to ROOT, deletes
-- OLD and the state. Every step can be cut short; this picks up where it stopped.
local function finish_swap()
  if read_file(SWAP_STATE) == "swap" then
    if fs.exists(STAGING) then
      if fs.exists(ROOT) then
        delete(OLD)
        fs.move(ROOT, OLD)
      end
      fs.move(STAGING, ROOT)
    end
  else
    delete(STAGING) -- an install that stopped before it was ready: drop it
    if not fs.exists(ROOT) and fs.exists(OLD) then
      fs.move(OLD, ROOT) -- never left without a tree
    end
  end
  delete(OLD)
  delete(SWAP_STATE)
end

--- Count a crash and say how long to wait before rebooting.
-- @tparam number now Real time in ms (os.epoch("utc")).
-- @treturn number Seconds.
local function record_crash(now)
  local count, last = (read_file(CRASHES) or ""):match("^(%d+) (%d+)$")
  count, last = tonumber(count) or 0, tonumber(last) or 0
  if now - last > RESET_MS then
    count = 0
  end
  count = count + 1
  write_file(CRASHES, count .. " " .. math.floor(now))
  return math.min(FIRST_DELAY * 2 ^ (count - 1), MAX_DELAY)
end

local function log_crash(message)
  pcall(function()
    local dir = fs.getDir(LOG_FILE)
    if not fs.exists(dir) then
      fs.makeDir(dir)
    end
    local time = os.date("!%Y-%m-%d %H:%M:%S", math.floor(os.epoch("utc") / 1000))
    local handle = fs.open(LOG_FILE, "ab")
    handle.write(time .. " [ERROR] loader: " .. tostring(message) .. "\n")
    handle.close()
  end)
end

if mode == "--test" then
  return { finish_swap = finish_swap, record_crash = record_crash }
end

-- Ctrl+T must not end the wait: that would leave a plain shell.
local function wait_without_terminate(seconds)
  local timer = os.startTimer(seconds)
  while true do
    local event, id = os.pullEventRaw()
    if event == "timer" and id == timer then
      return
    end
  end
end

local swapped, swap_error = pcall(finish_swap)
if not swapped then
  log_crash("finishing an install: " .. tostring(swap_error))
end

local ok, err = pcall(function()
  local supervisor, load_error = loadfile(ROOT .. "/boot.lua", nil, _ENV)
  if not supervisor then
    error(load_error, 0)
  end
  supervisor(ROOT)
end)
local message = ok and "the supervisor stopped" or tostring(err)
log_crash(message)
local delay = record_crash(os.epoch("utc"))
pcall(function()
  term.redirect(term.native())
  term.setTextColour(colours.white)
  term.setBackgroundColour(colours.black)
  term.clear()
  term.setCursorPos(1, 1)
end)
printError("BlockOS crashed: " .. message)
print("Restarting in " .. delay .. " seconds.")
wait_without_terminate(delay)
os.reboot()

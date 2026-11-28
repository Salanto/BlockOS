-- desktop_app: runs an app in a desktop window (a program, not a module). Started by the
-- desktop through the shell: desktop_app.lua [--keep] <title> <command...>.
--
-- If the app fails (not found, or it stopped with an error) its message stays on screen
-- and a toast says so, instead of the window vanishing. --keep leaves the output of a
-- command that only prints until a key. Modifier keys alone (Ctrl, Shift, Alt) never
-- close it, so Ctrl+Tab to another window does not.
local args = { ... }
local keep_open = args[1] == "--keep"
if keep_open then
  table.remove(args, 1)
end
local title = table.remove(args, 1) or "App"

local MODIFIERS = {
  [keys.leftCtrl] = true, [keys.rightCtrl] = true,
  [keys.leftShift] = true, [keys.rightShift] = true,
  [keys.leftAlt] = true, [keys.rightAlt] = true,
}

local function wait_for_key()
  local ui = import("ui")
  ui.print("")
  ui.print("Press a key to close", "dim")
  while true do
    local _, key = os.pullEvent("key")
    if not MODIFIERS[key] then
      return
    end
  end
end

local ok = shell.run(table.unpack(args))
if not ok then
  import("ui").print(title .. " stopped.", "error")
  local found, desktop = pcall(import, "desktop")
  if found then
    desktop.notify(title .. " stopped: see its window", "warn")
  end
end
if keep_open or not ok then
  wait_for_key()
end

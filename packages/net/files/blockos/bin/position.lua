-- position: where this computer is, and how it knows.
--
--   position                  the position now: from GPS, or the one it saved
--   position save             ask GPS now and keep it (put a wireless modem on for this)
--   position set <x> <y> <z>  give it by hand (look at the computer, F3: Targeted Block)
--   position clear            forget the saved position
--
-- A computer that never moves saves its position by itself whenever it has a GPS fix (at
-- boot, or when a wireless or ender modem is attached), so a modem put on once is enough:
-- it can come off again. Turtles and pocket computers always need GPS.

local args = { ... }
local ui = blockos.ui
local net = import("net")

local function fail(message)
  ui.print(tostring(message), "error")
end

local function is_admin()
  if blockos.user and blockos.user.is_admin then
    return true
  end
  fail("Only administrators can change this.")
  return false
end

local function format(pos)
  return string.format("%d %d %d", pos.x, pos.y, pos.z)
end

local action = args[1]
if action == nil then
  ui.title("Position")
  local pos, source = net.position(2)
  if pos then
    ui.field("Here", format(pos), nil, 8)
    ui.field("From", source == "gps" and "GPS (saved too)" or "saved (no GPS right now)", nil, 8)
  else
    ui.print(source, "warn")
  end
  if not net.is_stationary() then
    ui.print("Turtles and pocket computers always use GPS (they move).", "dim")
  elseif not pos then
    ui.print("Put a wireless or ender modem on it for a moment, or: position set <x> <y> <z>",
      "dim")
  end
elseif action == "save" then
  if not net.is_stationary() then
    return fail("Turtles and pocket computers move: they use GPS every time.")
  end
  local pos, source = net.position(3)
  if pos and source == "gps" then
    ui.print("Saved " .. format(pos) .. ". The modem may come off now.", "ok")
  else
    fail("No GPS fix: put a wireless or ender modem on this computer, in range of the GPS"
      .. " hosts, and try again.")
  end
elseif action == "set" and args[2] then
  if not is_admin() then
    return
  end
  local pos, err = net.parse_position(table.concat(args, " ", 2))
  if not pos then
    return fail(err)
  end
  net.save_position(pos)
  ui.print("This computer is at " .. format(pos) .. ".", "ok")
elseif action == "clear" then
  if is_admin() then
    net.save_position(nil)
    ui.print("Saved position forgotten.", "ok")
  end
else
  print("Usage: position | position save | position set <x> <y> <z> | position clear")
end

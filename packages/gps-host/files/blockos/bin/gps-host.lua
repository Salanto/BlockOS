-- gps-host: make this computer one of the network's GPS hosts.
--
--   gps-host                  whether it hosts, its position and modem, requests answered
--   gps-host set <x> <y> <z>  this computer's own coordinates (look at it, F3: Targeted Block)
--   gps-host set auto         take them from the other GPS hosts (for the fifth and later)
--   gps-host clear            stop hosting
--
-- Every host checks itself every 10 minutes against the others and warns (a notice, an
-- alert in a domain) when they place it somewhere else than its setting.
--
-- Four hosts, not all at the same height, give every computer with a wireless or ender
-- modem its position (`gps locate`).

local args = { ... }
local ui = blockos.ui
local gps_host = import("gps_host")

local function fail(message)
  ui.print(tostring(message), "error")
end

local function usage()
  print("Usage: gps-host                  status")
  print("       gps-host set <x> <y> <z>  this computer's coordinates (F3: Targeted Block)")
  print("       gps-host set auto         from the other GPS hosts")
  print("       gps-host clear            stop hosting")
end

local function changed()
  os.queueEvent(gps_host.EVENT)
end

local function show_status()
  local state = import("services").get("gps.host")
  ui.title("GPS host")
  local pos = gps_host.position()
  ui.field("Position", pos and gps_host.format(pos) or "not set", nil, 9)
  ui.field("Modem", gps_host.find_modem() or "none (needs wireless or ender)", nil, 9)
  if not state then
    ui.print("The gps-host service is not running (turtles and pockets never host).", "warn")
    return
  end
  if state.problem then
    ui.print(state.problem, "warn")
  else
    ui.field("Answered", tostring(state.served) .. " request(s) since boot", nil, 9)
  end
  -- The self-check: where the other hosts place this computer.
  if state.check == "ok" then
    ui.field("Check", "the other hosts agree", nil, 9)
  elseif state.check == "off" then
    ui.print(gps_host.off_text(pos, state.located, state.gap), "warn")
  elseif state.check == "unchecked" then
    ui.field("Check", "not possible yet (needs 3 other hosts in range)", nil, 9)
  elseif pos and not state.problem then
    ui.field("Check", "the first one runs within a minute of starting", nil, 9)
  end
  if not pos then
    ui.print("Set it: gps-host set <x> <y> <z>", "dim")
  end
end

local function require_admin()
  if blockos.user and blockos.user.is_admin then
    return true
  end
  fail("Only administrators can change this.")
  return false
end

local function set_position(words)
  if not require_admin() then
    return
  end
  local pos, err
  if words[2] == "auto" then
    local x, y, z = gps.locate(3)
    if not x then
      return fail("No answer from other GPS hosts: type the coordinates instead.")
    end
    pos = { x = math.floor(x + 0.5), y = math.floor(y + 0.5), z = math.floor(z + 0.5) }
  else
    pos, err = gps_host.parse(table.concat(words, " ", 2))
    if not pos then
      return fail(err)
    end
  end
  blockos.config.set(gps_host.SETTING, gps_host.format(pos))
  changed()
  ui.print("This computer hosts GPS at " .. gps_host.format(pos) .. ".", "ok")
  if not gps_host.find_modem() then
    ui.print("It still needs a wireless or ender modem.", "warn")
  end
end

local action = args[1]
if action == nil then
  show_status()
elseif action == "set" and args[2] then
  set_position(args)
elseif action == "clear" then
  if require_admin() then
    blockos.config.set(gps_host.SETTING, nil)
    changed()
    ui.print("No longer a GPS host.", "ok")
  end
else
  usage()
end

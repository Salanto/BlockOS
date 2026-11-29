-- gps-host: make this computer one of the network's GPS hosts.
--
--   gps-host                  whether it hosts, its position and modem, requests answered
--   gps-host set <x> <y> <z>  this computer's own coordinates (look at it, F3: Targeted Block)
--   gps-host set auto         take them from the other GPS hosts (for the fifth and later)
--   gps-host clear            stop hosting
--   gps-host check            ask once and list every answer: which host is off
--
-- Every host checks itself every 10 minutes against the others and warns (a notice, an
-- alert in a domain) when a measured distance does not fit the settings.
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
  print("       gps-host check            list every host's answer: which one is off")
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
    ui.field("Check", "the " .. #state.rows .. " other host(s) agree", nil, 9)
  elseif state.check == "off" then
    ui.print(gps_host.off_text(pos, state.rows), "warn")
  elseif state.check == "unchecked" then
    ui.field("Check", "no other host answered (out of range, or not running?)", nil, 9)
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

-- One GPS request; every answer with the distance it should have from our setting.
local function check()
  local pos = gps_host.position()
  local side = gps_host.find_modem()
  if not side then
    return fail("No wireless or ender modem on this computer.")
  end
  local opened = not peripheral.call(side, "isOpen", gps_host.CHANNEL)
  if opened then
    peripheral.call(side, "open", gps_host.CHANNEL)
  end
  peripheral.call(side, "transmit", gps_host.CHANNEL, gps_host.CHANNEL, "PING")
  local answers = {}
  local timer = os.startTimer(2)
  while true do
    local event, a, b, c, d, e = os.pullEvent()
    if event == "timer" and a == timer then
      break
    end
    local is_answer = event == "modem_message" and a == side and b == gps_host.CHANNEL
      and c == gps_host.CHANNEL and type(d) == "table" and #d == 3 and e ~= nil
    if is_answer and tonumber(d[1]) and tonumber(d[2]) and tonumber(d[3]) then
      answers[#answers + 1] = { x = tonumber(d[1]), y = tonumber(d[2]), z = tonumber(d[3]),
        distance = e }
    end
  end
  if opened then
    peripheral.call(side, "close", gps_host.CHANNEL)
  end
  ui.title("GPS answers heard here")
  if #answers == 0 then
    return ui.print("No host answered (out of range, or not running?).", "warn")
  end
  if not pos then
    for _, answer in ipairs(answers) do
      ui.print(string.format("%s says %s %s %s, %.2f blocks away", "a host", answer.x, answer.y,
        answer.z, answer.distance))
    end
    return ui.print("This computer has no position set to compare with.", "dim")
  end
  ui.print("This computer is set to " .. gps_host.format(pos) .. ".")
  local rows = gps_host.compare(pos, answers)
  for _, row in ipairs(rows) do
    local is_off = row.gap > 0.1
    ui.print(string.format("%s%s %s %s: measured %.2f, expected %.2f", is_off and "! " or "  ",
      row.x, row.y, row.z, row.measured, row.expected), is_off and "warn" or "text")
  end
  local off = 0
  for _, row in ipairs(rows) do
    if row.gap > 0.1 then
      off = off + 1
    end
  end
  if off == 0 then
    ui.print(#rows .. " answer(s), all where they should be.", "ok")
  elseif off == #rows then
    ui.print("Every answer is off: this computer's own setting is probably wrong (or it moved).",
      "warn")
  else
    ui.print("The rows marked ! are off: check those hosts (or an extra GPS source there).",
      "warn")
  end
end

local action = args[1]
if action == "check" then
  check()
elseif action == nil then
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

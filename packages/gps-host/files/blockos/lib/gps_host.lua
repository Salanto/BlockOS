--- GPS hosting (package gps-host): this computer answers CC's GPS requests like the rom's
-- `gps host` program, from a position set once (`gps-host set x y z`), as a service, so a
-- GPS host can run BlockOS like every other computer (managed, updated, reporting).
--
-- The protocol is CC:Tweaked's (rom/programs/gps.lua, apis/gps.lua): a client transmits
-- "PING" on channel 65534 (gps.CHANNEL_GPS), reply channel 65534, from a wireless modem;
-- every host that hears it answers on the reply channel, from 65534, with a plain table
-- { x, y, z }. Only wireless messages carry a distance, so only those are answered. Four
-- hosts, not all in one plane, give clients an exact position.
-- @module gps_host

local gps_host = {}

--- The channel GPS requests and answers use (gps.CHANNEL_GPS).
gps_host.CHANNEL = 65534
--- The setting that holds this computer's position: "x y z".
gps_host.SETTING = "blockos.gps_host.position"
--- Queued by the command after a change, so the service picks it up at once.
gps_host.EVENT = "blockos_gps_host"

import("config").define(gps_host.SETTING, {
  description = "This computer's position as a GPS host: \"x y z\" (gps-host set).",
  type = "string",
})

--- Seconds between self-checks (the first comes after a random part of this, so hosts
-- started together do not all check at once).
gps_host.CHECK_SECONDS = 600
--- How far (blocks) a measured distance may differ from the one the settings give.
gps_host.CHECK_TOLERANCE = 0.5

--- Check this host's setting against the other hosts' answers. Every answer says where
-- that host is set and comes with the distance the modem measured; with both settings
-- right, the measured distance is the distance between the two settings. No locating
-- (that needs four other hosts), so it works with one other host already, and it names the
-- host that is wrong.
-- @tparam table set { x, y, z } this host's setting
-- @tparam table answers { { x, y, z, distance } } heard for one request
-- @treturn string "ok", "off" or "unchecked" (nobody answered)
-- @treturn table rows (gps_host.compare), worst first
function gps_host.check(set, answers)
  if #answers == 0 then
    return "unchecked", {}
  end
  local rows = gps_host.compare(set, answers)
  return rows[1].gap > gps_host.CHECK_TOLERANCE and "off" or "ok", rows
end

--- The notice for a check that found differences.
-- @tparam table set
-- @tparam table rows From gps_host.check, worst first.
-- @treturn string
function gps_host.off_text(set, rows)
  local off = 0
  for _, row in ipairs(rows) do
    if row.gap > gps_host.CHECK_TOLERANCE then
      off = off + 1
    end
  end
  if off == #rows and #rows > 1 then
    return string.format("GPS check: every other host measures a different distance to this"
      .. " one than its setting %s gives. This host's setting is probably wrong (or it moved).",
      gps_host.format(set))
  end
  local worst = rows[1]
  return string.format("GPS check: %d of %d other host(s) disagree with this one; worst: the"
    .. " host set to %s %s %s (measured %.1f blocks, the settings give %.1f). Fix that host's"
    .. " setting; 'gps-host check' lists them all.", off, #rows, worst.x, worst.y, worst.z,
    worst.measured, worst.expected)
end

--- Every answer to one GPS request, against this host's setting: for each host that
-- answered, where it says it is, the distance the modem measured, and the distance there
-- should be from this host's setting. One row off: that host is wrong; every row off: this
-- one is (or it was moved).
-- @tparam table set { x, y, z } this host's setting
-- @tparam table answers { { x, y, z, distance } }
-- @treturn table rows { x, y, z, measured, expected, gap }, worst first
function gps_host.compare(set, answers)
  local rows = {}
  for _, answer in ipairs(answers) do
    local dx, dy, dz = answer.x - set.x, answer.y - set.y, answer.z - set.z
    local expected = math.sqrt(dx * dx + dy * dy + dz * dz)
    rows[#rows + 1] = { x = answer.x, y = answer.y, z = answer.z, measured = answer.distance,
      expected = expected, gap = math.abs(answer.distance - expected) }
  end
  table.sort(rows, function(a, b) return a.gap > b.gap end)
  return rows
end

--- Read a position typed by a person: "x y z" or "x, y, z".
-- @tparam string text
-- @treturn[1] table { x, y, z }
-- @treturn[2] nil
-- @treturn[2] string error message
function gps_host.parse(text)
  local x, y, z = tostring(text or ""):match(
    "^%s*(%-?[%d%.]+)[%s,]+(%-?[%d%.]+)[%s,]+(%-?[%d%.]+)%s*$")
  x, y, z = tonumber(x), tonumber(y), tonumber(z)
  if not (x and y and z) then
    return nil, "a position is three numbers: x y z"
  end
  return { x = x, y = y, z = z }
end

--- A position as the setting stores it.
-- @tparam table pos { x, y, z }
-- @treturn string
function gps_host.format(pos)
  return string.format("%s %s %s", pos.x, pos.y, pos.z)
end

--- This computer's position from the setting.
-- @tparam[opt] table config The config module (tests pass their own).
-- @treturn table|nil { x, y, z }
function gps_host.position(config)
  local value = (config or import("config")).get(gps_host.SETTING)
  if not value or value == "" then
    return nil
  end
  return gps_host.parse(value)
end

--- The wireless (or ender) modem to answer from: the first on the computer's sides, as
-- the rom's GPS does (a wired modem cannot tell a distance).
-- @tparam[opt] table api The peripheral API (tests pass their own).
-- @treturn string|nil the side
function gps_host.find_modem(api)
  api = api or peripheral
  for _, side in ipairs(redstone.getSides()) do
    if api.getType(side) == "modem" and api.call(side, "isWireless") then
      return side
    end
  end
  return nil
end

--- Answer one modem_message if it is a GPS request heard on our modem.
-- @tparam table message { side, channel, reply_channel, body, distance } of the event
-- @tparam string modem_side Our modem.
-- @tparam table pos { x, y, z }
-- @tparam function transmit function(side, channel, reply_channel, payload)
-- @treturn boolean whether it answered
function gps_host.answer(message, modem_side, pos, transmit)
  local is_request = message.side == modem_side and message.channel == gps_host.CHANNEL
    and message.body == "PING" and message.distance ~= nil
  if not is_request then
    return false
  end
  transmit(modem_side, message.reply_channel, gps_host.CHANNEL, { pos.x, pos.y, pos.z })
  return true
end

return gps_host

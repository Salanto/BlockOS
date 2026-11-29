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

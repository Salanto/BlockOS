--- The rednet relay (`relay on`): passes rednet messages between this computer's modems,
-- so computers on a wired network and computers with only wireless or ender modems reach
-- each other through one computer that has both (the domain controller, say).
--
-- This is rednet's own repeat protocol, as the rom's `repeat` program speaks it (reused,
-- not reinvented): every rednet.send also goes out on CHANNEL_REPEAT (65533); a relay
-- sends each message it has not seen in 30 seconds again, unchanged, on CHANNEL_REPEAT and
-- on the recipient's channel (id % 65500, or 65535 for a broadcast), on all its modems.
-- Receivers drop duplicates by message id, so several relays never loop.
-- @module relay

local relay = {}

--- Rednet's repeat channel, broadcast channel and id channel count (rednet constants).
relay.CHANNEL_REPEAT = 65533
relay.CHANNEL_BROADCAST = 65535
relay.MAX_ID_CHANNELS = 65500
--- Seconds a relayed message id is remembered (as the rom's repeat does).
relay.SEEN_SECONDS = 30
--- The setting that turns the relay on.
relay.SETTING = "blockos.net.relay"
--- Queued by the command after a change.
relay.EVENT = "blockos_relay"

import("config").define(relay.SETTING, {
  description = "Pass rednet messages between this computer's wired and wireless modems"
    .. " (relay on | off).",
  default = false,
  type = "boolean",
})

--- Where to pass a message on, if it should be: the recipient's channel, or nil.
-- @tparam number channel The channel it arrived on.
-- @param message The modem message.
-- @tparam table seen [message id] = clock until which it counts as seen
-- @tparam number now
-- @treturn number|nil the recipient's channel
function relay.route(channel, message, seen, now)
  if channel ~= relay.CHANNEL_REPEAT or type(message) ~= "table" then
    return nil
  end
  local id, recipient = message.nMessageID, message.nRecipient
  if type(id) ~= "number" or id ~= id or type(recipient) ~= "number" then
    return nil
  end
  if seen[id] and seen[id] > now then
    return nil
  end
  seen[id] = now + relay.SEEN_SECONDS
  if recipient == relay.CHANNEL_BROADCAST then
    return recipient
  end
  return recipient % relay.MAX_ID_CHANNELS
end

--- Forget ids seen long enough ago.
-- @tparam table seen
-- @tparam number now
function relay.prune(seen, now)
  for id, until_clock in pairs(seen) do
    if until_clock <= now then
      seen[id] = nil
    end
  end
end

--- The modems to relay between: every modem open for rednet (storage cables a node keeps
-- closed stay quiet).
-- @tparam[opt] table api The peripheral API (tests pass their own).
-- @tparam[opt] function is_open Whether a modem is open for rednet (default rednet.isOpen).
-- @treturn {string...} sides or names
-- @treturn boolean whether wired and wireless are both there (else relaying gains nothing)
function relay.modems(api, is_open)
  api = api or peripheral
  is_open = is_open or rednet.isOpen
  local list, has_wired, has_wireless = {}, false, false
  for _, name in ipairs(api.getNames()) do
    if api.getType(name) == "modem" and is_open(name) then
      list[#list + 1] = name
      if api.call(name, "isWireless") then
        has_wireless = true
      else
        has_wired = true
      end
    end
  end
  table.sort(list)
  return list, has_wired and has_wireless
end

return relay

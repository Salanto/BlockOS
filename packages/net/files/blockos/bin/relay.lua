-- relay: pass rednet messages between this computer's wired and wireless modems, so
-- computers only on cable and computers with only wireless or ender modems reach each
-- other (rednet's own repeat protocol). One or two relays are enough, on computers with
-- both kinds of modem, e.g. the domain controller.
--
--   relay           whether it relays, between which modems, how many messages
--   relay on | off

local args = { ... }
local ui = blockos.ui
local relay = import("relay")

local action = args[1]
if action == "on" or action == "off" then
  if not (blockos.user and blockos.user.is_admin) then
    ui.print("Only administrators can change this.", "error")
    return
  end
  blockos.config.set(relay.SETTING, action == "on")
  os.queueEvent(relay.EVENT)
  local _, is_useful = relay.modems()
  ui.print(action == "on" and "This computer relays rednet now." or "No longer relaying.",
    "ok")
  if action == "on" and not is_useful then
    ui.print("It needs both a wired and a wireless or ender modem to connect anything.",
      "warn")
  end
  return
elseif action ~= nil then
  print("Usage: relay [on | off]")
  return
end

local state = import("services").get("net.relay")
ui.title("Rednet relay")
local is_on = blockos.config.get(relay.SETTING) == true
ui.field("Relay", is_on and "on" or "off ('relay on' to start)", nil, 8)
if is_on and state then
  ui.field("Modems", #state.modems > 0 and table.concat(state.modems, ", ") or "none", nil, 8)
  ui.field("Passed", tostring(state.relayed) .. " message(s) since boot", nil, 8)
  if not state.is_useful then
    ui.print("Wired and wireless are not both here: it connects nothing yet.", "warn")
  end
end

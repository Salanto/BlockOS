-- relay service: rednet's repeat protocol between this computer's modems, while the
-- setting blockos.net.relay is on (`relay on`). See lib/relay.lua.

local PRUNE_SECONDS = 10

local function open_repeat(modems, relay)
  for _, name in ipairs(modems) do
    peripheral.call(name, "open", relay.CHANNEL_REPEAT)
  end
end

local function close_repeat(modems, relay)
  for _, name in ipairs(modems) do
    if peripheral.isPresent(name) then
      peripheral.call(name, "close", relay.CHANNEL_REPEAT)
    end
  end
end

-- Relay until the setting goes off or the modems change (then the caller starts over).
local function relay_round(ctx, state)
  local relay = import("relay")
  local modems, is_useful = relay.modems()
  state.modems, state.is_useful = modems, is_useful
  open_repeat(modems, relay)
  ctx.log.info("relaying rednet between %s", table.concat(modems, ", "))
  local seen = {}
  local prune = os.startTimer(PRUNE_SECONDS)
  while true do
    local event, a, b, c, d = os.pullEvent()
    if event == "modem_message" then
      local channel, reply, message = b, c, d
      local target = relay.route(channel, message, seen, os.clock())
      if target then
        for _, name in ipairs(modems) do
          if peripheral.isPresent(name) then
            peripheral.call(name, "transmit", relay.CHANNEL_REPEAT, reply, message)
            peripheral.call(name, "transmit", target, reply, message)
          end
        end
        state.relayed = state.relayed + 1
      end
    elseif event == "timer" and a == prune then
      relay.prune(seen, os.clock())
      prune = os.startTimer(PRUNE_SECONDS)
    elseif event == "peripheral" or event == "peripheral_detach" or event == relay.EVENT then
      close_repeat(modems, relay)
      return
    end
  end
end

local function run(ctx)
  local relay = import("relay")
  local config = import("config")
  local state = { relayed = 0, modems = {} }
  ctx.provide("net.relay", state)
  while true do
    state.is_on = config.get(relay.SETTING) == true
    if state.is_on then
      relay_round(ctx, state)
    else
      state.modems = {}
      repeat
        local event = os.pullEvent()
      until event == relay.EVENT
    end
  end
end

return {
  name = "relay",
  description = "Passes rednet between wired and wireless modems (relay on)",
  after = { "net" },
  restart = "on-failure",
  run = run,
}

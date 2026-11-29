-- gps-host service: answers GPS requests from this computer's position (gps_host). It
-- waits, with a notice, until a position is set and a wireless or ender modem is attached,
-- and starts again when either changes. Turtles and pocket computers move: never hosts.

local RECHECK_SECONDS = 30

-- What keeps it from hosting, as a notice, or nil when it can.
local function problem(gps_host)
  if not gps_host.position() then
    return "GPS host: no position yet ('gps-host set x y z' with this computer's"
      .. " coordinates)", "warn"
  end
  if not gps_host.find_modem() then
    return "GPS host: needs a wireless or ender modem on this computer", "error"
  end
  return nil
end

-- Wait until something may have changed: a peripheral, the setting, or a while.
local function wait_for_change()
  local timer = os.startTimer(RECHECK_SECONDS)
  while true do
    local event, value = os.pullEvent()
    if event == "peripheral" or event == "peripheral_detach"
      or event == import("gps_host").EVENT or (event == "timer" and value == timer) then
      return
    end
  end
end

-- Answer requests until the modem goes or the position changes.
local function serve(ctx, state, side, pos)
  local gps_host = import("gps_host")
  peripheral.call(side, "open", gps_host.CHANNEL)
  state.side, state.position = side, pos
  ctx.log.info("hosting GPS at %s from the %s modem", gps_host.format(pos), side)
  local function transmit(modem_side, channel, reply_channel, payload)
    peripheral.call(modem_side, "transmit", channel, reply_channel, payload)
  end
  while true do
    local event, a, b, c, d, e = os.pullEvent()
    if event == "modem_message" then
      local message = { side = a, channel = b, reply_channel = c, body = d, distance = e }
      if gps_host.answer(message, side, pos, transmit) then
        state.served = state.served + 1
        state.last_at = os.epoch("utc")
      end
    elseif (event == "peripheral_detach" and a == side) or event == gps_host.EVENT then
      state.side, state.position = nil, nil
      return
    end
  end
end

local function run(ctx)
  local gps_host = import("gps_host")
  local notices = import("notices")
  local state = { served = 0 }
  ctx.provide("gps.host", state)
  while true do
    local text, level = problem(gps_host)
    if text then
      state.problem = text
      notices.set("gps_host", text, level)
      wait_for_change()
    else
      state.problem = nil
      notices.clear("gps_host")
      serve(ctx, state, gps_host.find_modem(), gps_host.position())
    end
  end
end

return {
  name = "gps-host",
  description = "Answers GPS requests from this computer's position",
  after = { "net" },
  restart = "on-failure",
  condition = function()
    local kind = import("device").kind()
    return kind ~= "turtle" and kind ~= "pocket"
  end,
  run = run,
}

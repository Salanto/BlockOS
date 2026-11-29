-- gps-host service: answers GPS requests from this computer's position (gps_host). It
-- waits, with a notice, until a position is set and a wireless or ender modem is attached,
-- and starts again when either changes. Turtles and pocket computers move: never hosts.
--
-- Self-check: every few minutes it sends one GPS request itself and compares each other
-- host's answer with its own setting (gps_host.check): the distance the modem measured
-- must be the distance between the two settings. A moved computer or a typo makes every
-- GPS reading on the network wrong; this names the host. It keeps answering meanwhile.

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

-- The answers to a request we sent ourselves, gathered while the serve loop runs.
local function is_answer(message, side)
  local body = message.body
  return message.side == side and message.channel == import("gps_host").CHANNEL
    and message.reply_channel == import("gps_host").CHANNEL and type(body) == "table"
    and #body == 3 and tonumber(body[1]) and tonumber(body[2]) and tonumber(body[3])
    and message.distance ~= nil
end

-- Compare the answers with our setting and keep the check notice up to date.
local function finish_check(ctx, state, pos, answers)
  local gps_host = import("gps_host")
  local notices = import("notices")
  local result, rows = gps_host.check(pos, answers)
  state.check, state.checked_at, state.rows = result, os.epoch("utc"), rows
  if result == "off" then
    local text = gps_host.off_text(pos, rows)
    ctx.log.warn("%s", text)
    notices.set("gps_host_check", text, "warn")
  else
    notices.clear("gps_host_check")
  end
end

-- Answer requests until the modem goes or the position changes.
local function serve(ctx, state, side, pos)
  local gps_host = import("gps_host")
  local check_timer = os.startTimer(10 + math.random() * 60)
  local answers = nil -- while a check listens: the answers so far
  local listen_timer = nil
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
      elseif answers and is_answer(message, side) then
        local body = message.body
        answers[#answers + 1] = { x = tonumber(body[1]), y = tonumber(body[2]),
          z = tonumber(body[3]), distance = message.distance }
      end
    elseif event == "timer" and a == check_timer then
      -- Ask once ourselves; the answers come in over the next two seconds.
      answers = {}
      transmit(side, gps_host.CHANNEL, gps_host.CHANNEL, "PING")
      listen_timer = os.startTimer(2)
      check_timer = os.startTimer(gps_host.CHECK_SECONDS)
    elseif event == "timer" and a == listen_timer then
      finish_check(ctx, state, pos, answers)
      answers, listen_timer = nil, nil
    elseif (event == "peripheral_detach" and a == side) or event == gps_host.EVENT then
      state.side, state.position = nil, nil
      import("notices").clear("gps_host_check")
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

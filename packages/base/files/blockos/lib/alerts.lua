--- Alerts: the one way to say something needs attention. Any computer of the domain
-- raises one; the server's alerts hub sends it on to Discord and other channels.
--
--   alerts.raise({ source = "reactor", key = "heat", level = "error",
--     title = "Reactor too hot", text = "1840 K" })
--   alerts.raise({ source = "reactor", key = "heat", level = "ok", title = "Reactor cool" })
--
--   source  who raises it ("system" for computers' own problems, "storage", ...)
--   key     names the problem: repeats of an active key are not sent again, `ok` ends it
--   level   info, warn, error, or ok (the problem is over)
--
-- Raising is one message (an event, no answer). Problems of a computer itself (a failed
-- service) need no raise: they go to the server in its status report.
-- @module alerts

local domain = import("domain")
local wire = import("wire")

local alerts = {}

alerts.PROTOCOL = "blockos.alerts"
alerts.TOPIC = "alert"
alerts.LEVELS = { "info", "warn", "error", "ok" }
alerts.SCHEMA = {
  source = { type = "string", max = 32 },
  level = { type = "string", one_of = alerts.LEVELS },
  title = { type = "string", max = 120 },
  text = { type = "string", optional = true, max = 400 },
  key = { type = "string", optional = true, max = 64 },
  host = { type = "string", optional = true, max = 24 },
}

local NAME = { type = "string", max = 24 }

--- The hub's operations (rpc on PROTOCOL; channels for admins, list for any user).
alerts.OPS = {
  list = {},
  channel_set = {
    name = NAME,
    kind = NAME,
    url = { type = "string", max = 300 },
    min_level = { type = "string", optional = true, one_of = { "info", "warn", "error" } },
    sources = { type = "table", optional = true },
  },
  channel_del = { name = NAME },
  test = { name = NAME },
}

--- How alerts leave this computer (tests replace it).
alerts.env = {
  send = function(id, message) rednet.send(id, message, alerts.PROTOCOL) end,
}

--- Build and check an alert event.
-- @tparam table fields
-- @treturn[1] table A wire event.
-- @treturn[2] nil
-- @treturn[2] string what is wrong
function alerts.event(fields)
  local data = {}
  for name in pairs(alerts.SCHEMA) do
    data[name] = fields[name]
  end
  local membership = domain.membership()
  data.host = data.host or (membership and membership.hostname) or nil
  local ok, err = wire.validate(data, alerts.SCHEMA)
  if not ok then
    return nil, err
  end
  return wire.event(alerts.TOPIC, data)
end

--- Raise an alert with the domain's server.
-- @tparam table fields { source, level, title, text?, key? }
-- @treturn[1] true
-- @treturn[2] nil
-- @treturn[2] string error message
function alerts.raise(fields)
  local event, err = alerts.event(fields)
  if not event then
    return nil, err
  end
  local membership = domain.membership()
  if not membership then
    return nil, "this computer is not in a domain"
  end
  alerts.env.send(membership.server_id, event)
  return true
end

--- The alert in a received message, if it is one.
-- @param message
-- @treturn table|nil The alert's fields.
function alerts.parse(message)
  local event = wire.parse(message, "event", alerts.SCHEMA)
  if event and event.topic == alerts.TOPIC then
    return event.data
  end
  return nil
end

return alerts

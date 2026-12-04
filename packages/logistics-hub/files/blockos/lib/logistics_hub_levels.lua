--- The hub's levels: watched items against the totals, and alarms.
-- Part of the hub (see logistics_hub): attached to a hub when it is made.
-- @module logistics_hub_levels

local logistics = import("logistics")
local logistics_alarms = import("logistics_alarms")
local logistics_hub = import("logistics_hub")

local logistics_hub_levels = {}

--- Add this part's functions to a hub.
-- @tparam table hub
-- @tparam table internal What the hub shares with its parts: options, config, log,
--   count_on, is_stale, live_names, record_crossing.
function logistics_hub_levels.attach(hub, internal)
  local options, config, log = internal.options, internal.config, internal.log
  local is_stale = internal.is_stale

  -- The hub is the alert broker for its nodes: level alerts and nodes that stop
  -- reporting go to the network's alert hub (alerts-hub),
  -- which sends them on to Discord, mail and other computers. The services pass
  -- options.raise_alert (alerts.raise). Raising never waits for an answer, but finding
  -- the hub may, so it runs as deferred work where the hub has some.
  local function raise(list)
    local raise_alert = options.raise_alert
    if #list == 0 or not raise_alert then
      return
    end
    local defer = options.defer or function(job) job() end
    defer(function()
      for _, fields in ipairs(list) do
        fields.source = "logistics"
        raise_alert(fields)
      end
    end)
  end

  local function raise_level_alerts(sent)
    local list = {}
    for _, alert in ipairs(sent) do
      local name = alert.label or alert.item
      list[#list + 1] = {
        key = alert.item,
        level = alert.is_low and "warn" or "ok",
        title = name .. (alert.is_low and " is low" or " is stocked again"),
        text = string.format("%d of %d (%s)", alert.count, alert.limit, alert.server),
      }
    end
    raise(list)
  end

  --- Raise an alert for each node that stopped reporting, and resolve it when the
  -- node is back (the controller calls this every couple of seconds). Not while the hub
  -- warms up: nodes saved from before a restart look stale until they report.
  function hub.check_nodes()
    if hub.is_warming() then
      return
    end
    local list = {}
    for name, entry in pairs(hub.nodes) do
      local stale = is_stale(entry)
      if stale ~= (entry.is_alerted_stale == true) then
        entry.is_alerted_stale = stale
        list[#list + 1] = {
          key = ("node/" .. name):sub(1, 64),
          level = stale and "warn" or "ok",
          title = "Storage node " .. name .. (stale and " stopped reporting" or " reports again"),
          text = stale and "its items are out of reach until it is back" or nil,
        }
      end
    end
    raise(list)
  end

  --- Compare the merged totals with the watched items and raise alarms. Waits while the
  -- hub warms up after a restart (levels stay due and are checked once it is done).
  function hub.check_levels()
    if hub.is_warming() then
      hub.levels_due = true
      return
    end
    hub.levels_due, hub.levels_at = false, logistics_hub.env.clock()
    local states, changes = logistics.evaluate(config, hub.totals(), hub.states)
    hub.states = states
    hub.updated = logistics_hub.env.time()

    local wanted = logistics.output_states(config, states)
    hub.applied_outputs = logistics_alarms.apply_redstone(wanted, hub.applied_outputs)
    for _, item in ipairs(changes.went_low) do
      log("%s is low: %d of %d", states[item].label, states[item].count,
        states[item].limit)
    end
    if #changes.went_low > 0 and config.chime then
      logistics_alarms.chime(config.sound)
    end
    local sent = logistics_alarms.send_alerts(options.hostname, states, changes,
      logistics_alarms.EVERYONE)
    for _, alert in ipairs(sent) do
      -- The history shows when it happened (in-game time); not sent on the wire.
      local entry = { time = hub.updated }
      for key, value in pairs(alert) do
        entry[key] = value
      end
      hub.alerts[#hub.alerts + 1] = entry
      if #hub.alerts > logistics_hub.MAX_ALERTS then
        table.remove(hub.alerts, 1)
      end
    end
    raise_level_alerts(sent)
  end

  --- Nobody is counting any more: switch lamps and farms off rather than leave them.
  function hub.stop()
    logistics_alarms.apply_redstone({}, hub.applied_outputs)
    hub.applied_outputs = {}
  end

  function hub.snapshot()
    local sources = 0
    for _, entry in pairs(hub.nodes) do
      sources = sources + (entry.report.sources or 0)
    end
    return {
      title = options.title or "Logistics",
      updated = hub.updated,
      rows = logistics.sorted_rows(hub.states),
      sources = sources,
      nodes = #hub.node_names(),
    }
  end

  hub.list_outputs = logistics_alarms.list_outputs
end

return logistics_hub_levels

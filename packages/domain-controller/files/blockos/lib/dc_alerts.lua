--- The domain controller as an alert broker: joined computers report their problems
-- (notices.problems, in the status report they send anyway), and the controller raises
-- them with the alert hub and resolves them when they are gone. Computers need neither
-- the alerts package nor to find the hub themselves.
--
-- It also raises the controller's own problems (a nearly full disk), and an info alert
-- when a computer stops reporting (often only an unloaded chunk, so channels only hear
-- of it when they take info alerts).
--
-- What it knows (open problems, silent computers) is saved by the controller
-- (broker.state, broker.restore through the `changed` hook): after a restart it still
-- resolves problems raised before it, and says when a silent computer is back.
-- @module dc_alerts

local alerts = import("alerts")

local dc_alerts = {}

--- A computer that has not reported for this long has stopped (3 missed reports at
-- the default 5 min interval, plus some slack).
dc_alerts.OFFLINE_SECONDS = 960

--- Clock (tests replace it).
dc_alerts.env = {
  clock = function() return os.clock() end,
}

--- Create a broker.
-- @tparam function raise function(fields), e.g. an alerts.sender's raise
-- @tparam[opt] function changed function() called when what it knows changed (save it)
-- @treturn table broker
function dc_alerts.new(raise, changed)
  changed = changed or function() end
  -- Everything the broker raises changes what it knows: each public function saves
  -- at its end (flush), once the tracker has taken in the new state too.
  local is_dirty = false
  local function emit(fields)
    raise(fields)
    is_dirty = true
  end
  local function flush()
    if is_dirty then
      is_dirty = false
      changed()
    end
  end
  local tracker = alerts.problem_tracker(emit)
  local broker = { offline = {} } -- [hostname] = true while it does not report
  local started = dc_alerts.env.clock()

  local function offline_key(hostname)
    return hostname .. "/offline"
  end

  --- A computer sent a status report (dc_handlers hook).
  -- @tparam string hostname
  -- @tparam table report The host_update args ({ problems? }).
  function broker.on_report(hostname, report)
    if broker.offline[hostname] then
      broker.offline[hostname] = nil
      emit({ source = alerts.SYSTEM, key = offline_key(hostname), level = alerts.OK,
        title = hostname .. " reports again", host = hostname })
    end
    -- Older computers send no problems: nothing to compare, so nothing changes.
    if report.problems then
      tracker.update(hostname, report.problems)
    end
    flush()
  end

  --- The controller's own problems.
  -- @tparam string hostname The controller's name.
  -- @tparam table problems notices.problems()
  function broker.own_problems(hostname, problems)
    tracker.update(hostname, problems)
    flush()
  end

  --- Raise an info alert for computers that stopped reporting.
  -- @tparam {table...} hosts From Directory:list_hosts ({ hostname, age?, is_stale? });
  --   `age` is nil for computers that have not reported since the controller started:
  --   once it has run longer than OFFLINE_SECONDS, they count as silent that long. Stale
  --   computers (not seen for days) are not raised: they are long gone, not just quiet.
  function broker.check_offline(hosts)
    local uptime = dc_alerts.env.clock() - started
    for _, host in ipairs(hosts) do
      local age = host.age
      if not age and not host.is_stale and uptime > dc_alerts.OFFLINE_SECONDS then
        age = uptime
      end
      local is_silent = age and age > dc_alerts.OFFLINE_SECONDS
      if is_silent and not broker.offline[host.hostname] then
        broker.offline[host.hostname] = true
        emit({ source = alerts.SYSTEM, key = offline_key(host.hostname), level = "info",
          title = host.hostname .. " stopped reporting",
          text = string.format("no report for %d min (an unloaded chunk?)",
            math.floor(age / 60)),
          host = host.hostname })
      end
    end
    flush()
  end

  --- Forget a computer that left the domain.
  -- @tparam string hostname
  function broker.forget(hostname)
    broker.offline[hostname] = nil
    tracker.forget(hostname)
    changed()
  end

  --- What the broker knows, to save it.
  -- @treturn table { problems = tracker state, offline = { [hostname] = true } }
  function broker.state()
    return { problems = tracker.state(), offline = broker.offline }
  end

  --- Take back a saved state (at start, before the first report).
  -- @tparam table saved From broker.state.
  function broker.restore(saved)
    if type(saved) ~= "table" then
      return
    end
    tracker.restore(saved.problems)
    broker.offline = type(saved.offline) == "table" and saved.offline or {}
  end

  return broker
end

return dc_alerts

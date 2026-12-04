--- The alerts hub, on the server: decides which alerts go out and delivers them to
-- channels (Discord webhooks).
--
-- Rules:
--   * an alert is identified by source/key (or source/title without a key)
--   * a repeat of an active alert at the same level is dropped for REPEAT_SECONDS
--   * a new level goes out at once; `ok` ends an active alert (and goes out as
--     "resolved"), an `ok` for nothing active is dropped
--   * a channel takes alerts from its min_level up (ok always, for what it took)
--   * a failed delivery is tried again later, MAX_TRIES times in all
-- @module alerts_hub

local alerts_hub = {}

alerts_hub.REPEAT_SECONDS = 5 * 60
alerts_hub.MAX_TRIES = 5
alerts_hub.RETRY_SECONDS = 30
alerts_hub.MAX_HISTORY = 50
alerts_hub.MAX_QUEUE = 100

local RANK = { info = 1, warn = 2, error = 3 }

--- Real time in seconds (tests replace it).
alerts_hub.env = {
  now = function() return os.epoch("utc") / 1000 end,
}

--- Channel kinds: how to deliver. Each is function(channel, alert) -> true | nil, err.
alerts_hub.kinds = {}

function alerts_hub.kinds.discord(channel, alert)
  -- Discord's own shortcodes: plain ASCII, so the JSON needs no Unicode handling.
  local marks = { info = ":information_source:", warn = ":warning:", error = ":octagonal_sign:",
    ok = ":white_check_mark:" }
  local lines = { string.format("%s **%s**", marks[alert.level] or "", alert.title) }
  if alert.text then
    lines[#lines + 1] = alert.text
  end
  lines[#lines + 1] = string.format("-# %s%s", alert.source,
    alert.host and (" on " .. alert.host) or "")
  local body = textutils.serialiseJSON({ username = "BlockOS",
    content = table.concat(lines, "\n") })
  local response, err = http.post(channel.url, body, { ["Content-Type"] = "application/json" })
  if not response then
    return nil, tostring(err)
  end
  response.close()
  return true
end

-- A copy of an alert: the hub keeps it in several places (active, history, queue), and
-- textutils.serialise refuses one table saved twice.
local function copy(alert)
  local result = {}
  for name, value in pairs(alert) do
    result[name] = value
  end
  return result
end

local function key_of(alert)
  return alert.source .. "/" .. (alert.key or alert.title)
end

--- Create a hub.
-- @tparam[opt] table state What hub.state() returned before (channels, active, history).
-- @treturn table hub
function alerts_hub.new(state)
  state = state or {}
  local hub = {
    channels = state.channels or {}, -- [name] = { kind, url, min_level, sources? }
    active = state.active or {},     -- [key] = { level, time, alert }
    history = state.history or {},   -- newest last
    queue = state.queue or {},       -- { { channel, alert, tries, next_at } }
  }

  --- What to save.
  function hub.state()
    return { channels = hub.channels, active = hub.active, history = hub.history,
      queue = hub.queue }
  end

  local function wants(channel, alert, active_level)
    if channel.sources then
      local listed = false
      for _, source in ipairs(channel.sources) do
        listed = listed or source == alert.source
      end
      if not listed then
        return false
      end
    end
    local level = alert.level == "ok" and active_level or alert.level
    return (RANK[level] or 0) >= (RANK[channel.min_level or "warn"] or 2)
  end

  --- Take an alert in. Returns true when it goes out.
  -- @tparam table alert alerts.SCHEMA fields
  -- @treturn boolean
  function hub.raise(alert)
    alert = copy(alert)
    local now = alerts_hub.env.now()
    local key = key_of(alert)
    local active = hub.active[key]
    local active_level = active and active.level
    if alert.level == "ok" then
      if not active then
        return false
      end
      hub.active[key] = nil
    elseif active and active.level == alert.level
      and now - active.time < alerts_hub.REPEAT_SECONDS then
      return false
    else
      hub.active[key] = { level = alert.level, time = now, alert = alert }
    end
    alert.time = now
    hub.history[#hub.history + 1] = copy(alert)
    while #hub.history > alerts_hub.MAX_HISTORY do
      table.remove(hub.history, 1)
    end
    local names = {}
    for name in pairs(hub.channels) do
      names[#names + 1] = name
    end
    table.sort(names)
    for _, name in ipairs(names) do
      if wants(hub.channels[name], alert, active_level) and #hub.queue < alerts_hub.MAX_QUEUE then
        hub.queue[#hub.queue + 1] = { channel = name, alert = copy(alert), tries = 0,
          next_at = 0 }
      end
    end
    return true
  end

  --- Deliver what is due. Returns how many went out.
  -- @treturn number
  function hub.deliver()
    local now = alerts_hub.env.now()
    local sent, kept = 0, {}
    for _, item in ipairs(hub.queue) do
      local channel = hub.channels[item.channel]
      local send = channel and alerts_hub.kinds[channel.kind]
      -- A channel that went away drops its items.
      if send and item.next_at > now then
        kept[#kept + 1] = item
      elseif send then
        local ok = pcall(function()
          local delivered, err = send(channel, item.alert)
          if not delivered then
            error(err, 0)
          end
        end)
        item.tries = item.tries + 1
        if ok then
          sent = sent + 1
        elseif item.tries < alerts_hub.MAX_TRIES then
          item.next_at = now + alerts_hub.RETRY_SECONDS
          kept[#kept + 1] = item
        end
      end
    end
    hub.queue = kept
    return sent
  end

  --- Add or change a channel.
  -- @tparam string name
  -- @tparam table channel { kind, url, min_level?, sources? }
  function hub.channel_set(name, channel)
    if not alerts_hub.kinds[channel.kind] then
      return nil, "unknown channel kind: " .. tostring(channel.kind)
    end
    if channel.min_level and not RANK[channel.min_level] then
      return nil, "levels are info, warn or error"
    end
    if type(channel.url) ~= "string" or not channel.url:match("^https://") then
      return nil, "a channel needs an https:// webhook address"
    end
    hub.channels[name] = { kind = channel.kind, url = channel.url,
      min_level = channel.min_level, sources = channel.sources }
    return true
  end

  function hub.channel_del(name)
    if not hub.channels[name] then
      return nil, "no channel " .. tostring(name)
    end
    hub.channels[name] = nil
    return true
  end

  --- Send a test alert to one channel now.
  function hub.test(name)
    local channel = hub.channels[name]
    if not channel then
      return nil, "no channel " .. tostring(name)
    end
    return alerts_hub.kinds[channel.kind](channel, { source = "blockos", level = "info",
      title = "Test alert from BlockOS", text = "This channel works." })
  end

  --- Active alerts, oldest first.
  -- @treturn {table...}
  function hub.active_list()
    local list = {}
    for _, entry in pairs(hub.active) do
      list[#list + 1] = entry.alert
    end
    table.sort(list, function(a, b) return (a.time or 0) < (b.time or 0) end)
    return list
  end

  return hub
end

--- The alerts a computer's new problem list raises and resolves, given the old one.
-- @tparam string host
-- @tparam[opt] {table...} old Problems from the last report: { { key, text, level } }
-- @tparam[opt] {table...} new
-- @treturn {table...} alerts.SCHEMA fields
function alerts_hub.problem_alerts(host, old, new)
  local before, now_list = {}, {}
  for _, problem in ipairs(old or {}) do
    before[problem.key] = problem
  end
  for _, problem in ipairs(new or {}) do
    local previous = before[problem.key]
    if not previous or previous.level ~= problem.level then
      now_list[#now_list + 1] = { source = "system",
        key = (host .. "/" .. problem.key):sub(1, 64), level = problem.level or "warn",
        title = problem.text or problem.key, host = host }
    end
    before[problem.key] = nil
  end
  for key, problem in pairs(before) do
    now_list[#now_list + 1] = { source = "system", key = (host .. "/" .. key):sub(1, 64),
      level = "ok", title = "Fixed: " .. (problem.text or key), host = host }
  end
  return now_list
end

return alerts_hub

-- Alerts: raising them, the hub's rules, delivery and Discord.
return function(t)
  -- A hub with a recording channel kind and a clock the test moves.
  local function new_hub(import)
    local alerts_hub = import("alerts_hub")
    local now = 1000
    alerts_hub.env.now = function() return now end
    local delivered, failing = {}, false
    alerts_hub.kinds.record = function(channel, alert)
      if failing then
        return nil, "the webhook is down"
      end
      delivered[#delivered + 1] = channel.url .. " " .. alert.level .. " " .. alert.title
      return true
    end
    local hub = alerts_hub.new()
    assert(hub.channel_set("all", { kind = "record", url = "https://all", min_level = "info" }))
    assert(hub.channel_set("bad", { kind = "record", url = "https://bad", min_level = "error" }))
    return hub, delivered, {
      advance = function(seconds) now = now + seconds end,
      fail = function(value) failing = value end,
    }
  end

  local function alert(level, title, key)
    return { source = "reactor", key = key or "heat", level = level, title = title or level }
  end

  t.it("repeats wait, level changes go at once, ok ends a problem", function()
    local import = t.fresh_import()
    local hub, delivered, clock = new_hub(import)
    t.ok(hub.raise(alert("warn")))
    t.ok(not hub.raise(alert("warn")), "a repeat of an active alert is dropped")
    t.ok(hub.raise(alert("error")), "a new level goes out")
    clock.advance(import("alerts_hub").REPEAT_SECONDS + 1)
    t.ok(hub.raise(alert("error")), "a repeat goes out again after a while")
    t.ok(hub.raise(alert("ok", "cool")), "ok ends it")
    t.ok(not hub.raise(alert("ok", "cool")), "ok for nothing active is dropped")
    hub.deliver()
    t.eq(table.concat(delivered, "|"), table.concat({
      "https://all warn warn", "https://all error error", "https://bad error error",
      "https://all error error", "https://bad error error", "https://all ok cool",
      "https://bad ok cool" }, "|"), "channels in name order")
    t.eq(#hub.active_list(), 0)
  end)

  t.it("channels take their levels and sources", function()
    local hub, delivered = new_hub(t.fresh_import())
    assert(hub.channel_set("power", { kind = "record", url = "https://power",
      min_level = "warn", sources = { "power" } }))
    hub.raise(alert("info", "fyi", "a"))
    hub.raise({ source = "power", key = "low", level = "warn", title = "battery low" })
    hub.deliver()
    t.eq(table.concat(delivered, "|"), "https://all info fyi|https://all warn battery low"
      .. "|https://power warn battery low", "channels in name order")
    t.ok(not hub.channel_set("x", { kind = "record", url = "http://plain" }), "https only")
    t.ok(not hub.channel_set("x", { kind = "pager", url = "https://x" }), "known kinds only")
  end)

  t.it("a failed delivery is tried again, then given up", function()
    local import = t.fresh_import()
    local alerts_hub = import("alerts_hub")
    local hub, delivered, clock = new_hub(import)
    clock.fail(true)
    hub.raise(alert("error"))
    hub.deliver()
    t.eq(#hub.queue, 2, "kept for later")
    clock.advance(alerts_hub.RETRY_SECONDS + 1)
    clock.fail(false)
    hub.deliver()
    t.eq(#delivered, 2)
    t.eq(#hub.queue, 0)
    clock.fail(true)
    hub.raise(alert("warn", "x", "other"))
    for _ = 1, alerts_hub.MAX_TRIES do
      clock.advance(alerts_hub.RETRY_SECONDS + 1)
      hub.deliver()
    end
    t.eq(#hub.queue, 0, "given up after MAX_TRIES")
  end)

  t.it("the hub's state survives a restart", function()
    local import = t.fresh_import()
    local hub = new_hub(import)
    hub.raise(alert("warn"))
    local again = import("alerts_hub").new(textutils.unserialise(textutils.serialise(hub.state())))
    t.ok(not again.raise(alert("warn")), "still active after the restart")
    t.ok(again.raise(alert("ok")))
  end)

  t.it("a computer's problems raise alerts, and gone ones resolve", function()
    local alerts_hub = t.fresh_import()("alerts_hub")
    local first = alerts_hub.problem_alerts("room-1", nil,
      { { key = "service/storage", level = "error", text = "storage failed" } })
    t.eq(#first, 1)
    t.eq(first[1].key, "room-1/service/storage")
    t.eq(first[1].level, "error")
    local same = alerts_hub.problem_alerts("room-1",
      { { key = "service/storage", level = "error" } },
      { { key = "service/storage", level = "error" } })
    t.eq(#same, 0)
    local gone = alerts_hub.problem_alerts("room-1",
      { { key = "service/storage", level = "error", text = "storage failed" } }, {})
    t.eq(gone[1].level, "ok")
  end)

  t.it("Discord gets a short message with the level, title and where from", function()
    local import = t.fresh_import()
    local alerts_hub = import("alerts_hub")
    local posted
    local real_http = http
    _G.http = { post = function(url, body, headers)
      posted = { url = url, body = textutils.unserialiseJSON(body), headers = headers }
      return { close = function() end }
    end }
    local ok, err = pcall(alerts_hub.kinds.discord, { url = "https://discord/hook" },
      { source = "system", level = "error", title = "storage failed", host = "room-1" })
    _G.http = real_http
    assert(ok, err)
    t.eq(posted.url, "https://discord/hook")
    t.eq(posted.headers["Content-Type"], "application/json")
    t.ok(posted.body.content:find(":octagonal_sign: **storage failed**", 1, true),
      posted.body.content)
    t.ok(posted.body.content:find("system on room-1", 1, true))
  end)

  t.it("the alerts service delivers what a computer raises; channels need an admin", function()
    local import = t.fresh_import()
    import("fsx").write_table(import("paths").state("domain"), { domain = "home",
      server_id = os.getComputerID(), hostname = "server", computer_token = "x" })
    import("fsx").write_table(import("paths").state("alerts"), { channels = {
      ops = { kind = "record", url = "https://ops", min_level = "warn" } } })
    local delivered = {}
    import("alerts_hub").kinds.record = function(_, raised)
      delivered[#delivered + 1] = raised.title
      return true
    end
    import("domain").validate = function() return { name = "bob", is_admin = false } end
    local tasks = import("scheduler").new()
    _G.blockos = { spawn = tasks.spawn }
    local definition = import("services").load(
      fs.combine(t.repo, "packages/server/files/blockos/services/alerts.lua"))
    local service = tasks.spawn("alerts", function()
      definition.run({ name = "alerts", log = import("log").for_source("alerts") })
    end)
    local refused
    tasks.spawn("computer", function()
      sleep(0.1)
      assert(import("alerts").raise({ source = "storage", level = "warn", title = "chest full" }))
      local membership = import("domain").membership()
      refused = select(2, import("rpc").call(membership.server_id, "blockos.alerts",
        "channel_del", { name = "ops" }))
      sleep(0.3)
      tasks.stop(service)
      for _ = 1, tasks.count() do
        tasks.stop(tasks.tasks[1]) -- the service's own request and delivery tasks
      end
    end)
    tasks.run()
    t.eq(delivered[1], "chest full")
    t.eq(refused, "only admins may change the alert channels")
  end)

  t.it("raising checks the alert and sends it to the server", function()
    local import = t.fresh_import()
    import("fsx").write_table(import("paths").state("domain"),
      { domain = "home", server_id = 42, hostname = "pc", computer_token = "x" })
    local alerts = import("alerts")
    local sent
    alerts.env.send = function(id, message) sent = { id = id, message = message } end
    t.ok(not alerts.raise({ source = "x", level = "loud", title = "?" }), "unknown level")
    assert(alerts.raise({ source = "reactor", level = "warn", title = "hot" }))
    t.eq(sent.id, 42)
    local parsed = alerts.parse(sent.message)
    t.eq(parsed.title, "hot")
    t.eq(parsed.host, "pc", "the host is filled in")
  end)
end

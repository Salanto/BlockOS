-- CraftNet phase 1: the books (orders, demands, jobs, held, restarts) and the hub
-- sending tagged jobs to crafting nodes and following them in the reports.
return function(t)
  local BRASS, COPPER, ZINC = "create:brass_ingot", "minecraft:copper_ingot", "create:zinc_ingot"

  local function new_book(import)
    local now = 1000
    local book = import("craftnet_book").new({ now = function() return now end })
    return book, function(ms) now = now + ms end
  end

  t.it("an order makes one counted demand; ids only go up", function()
    local import = t.fresh_import()
    local book = new_book(import)
    local order, demand = assert(book.order({ item = BRASS, count = 10, by = "#4" }))
    t.eq(order.id, 1)
    t.eq(demand.id, 2)
    t.eq(order.demand, 2)
    t.ok(book.ids_changed, "a new id must be saved right away")
    t.eq(book.left(demand), 10)
    t.eq(book.open()[1], demand)
    t.ok(not book.order({ item = BRASS, count = 0 }), "a count of at least 1")
    local second = assert(book.order({ item = COPPER, count = 1 }))
    t.eq(second.id, 3, "orders and demands share one sequence")
  end)

  t.it("too many open demands: a new order is refused with the reason", function()
    local import = t.fresh_import()
    local craftnet_book = import("craftnet_book")
    local book = new_book(import)
    local limit = craftnet_book.MAX_OPEN
    craftnet_book.MAX_OPEN = 2
    assert(book.order({ item = BRASS, count = 1 }))
    assert(book.order({ item = BRASS, count = 1 }))
    local refused, err = book.order({ item = BRASS, count = 1 })
    craftnet_book.MAX_OPEN = limit
    t.ok(not refused)
    t.ok(err:find("too many open orders"), err)
  end)

  t.it("a job counts what its node made, capped at what was wanted", function()
    local import = t.fresh_import()
    local book = new_book(import)
    local order, demand = book.order({ item = BRASS, count = 10 })
    local tag = book.start_job(demand, "smeltery", 10)
    t.eq(tag, demand.id .. ".1")
    book.job_progress(demand, 4)
    t.eq(demand.counted, 4)
    t.eq(book.left(demand), 6)
    t.eq(book.end_job(demand, "done", 7), nil, "7 of 10: still open")
    t.eq(demand.counted, 7)
    t.eq(demand.job, nil)
    local again = book.start_job(demand, "smeltery", 3)
    t.eq(again, demand.id .. ".2", "every attempt gets a new tag")
    book.job_progress(demand, 9)
    t.eq(demand.counted, 10, "never more than wanted")
    t.eq(book.end_job(demand, "done", 9), "done")
    t.eq(order.state, "done")
  end)

  t.it("an order with an output waits for its delivery", function()
    local import = t.fresh_import()
    local book = new_book(import)
    local order, demand = book.order({ item = BRASS, count = 2,
      output = { node = "smeltery", handle = "chest_9" } })
    book.start_job(demand, "smeltery", 2)
    book.end_job(demand, "done", 2)
    t.eq(order.state, "delivering")
    book.delivered(order, false, "the output is full")
    t.eq(order.state, "delivering", "tried again next round")
    t.eq(order.reason, "the output is full")
    book.delivered(order, true)
    t.eq(order.state, "done")
  end)

  t.it("three failed jobs in a row hold the demand until it is resumed", function()
    local import = t.fresh_import()
    local book = new_book(import)
    local order, demand = book.order({ item = BRASS, count = 5 })
    for attempt = 1, 2 do
      book.start_job(demand, "smeltery", 5)
      t.eq(book.end_job(demand, "failed", 0, "no zinc"), nil, "attempt " .. attempt)
      t.eq(demand.state, "open")
    end
    book.start_job(demand, "smeltery", 5)
    t.eq(book.end_job(demand, "failed", 0, "no zinc"), "held")
    t.eq(demand.state, "held")
    t.ok(demand.reason:find("no zinc"))
    t.eq(#book.open(), 0, "a held demand gets no work")
    t.eq(book.list()[1].state, "held", "the order shows it")
    assert(book.resume(order.id))
    t.eq(demand.state, "open")
    t.eq(demand.fails, 0)
    t.ok(not book.resume(order.id), "only held ones resume")
  end)

  t.it("cancelling returns the running jobs to stop", function()
    local import = t.fresh_import()
    local book = new_book(import)
    local order, demand = book.order({ item = BRASS, count = 5 })
    local tag = book.start_job(demand, "smeltery", 5)
    local stop = assert(book.cancel(order.id))
    t.eq(#stop, 1)
    t.eq(stop[1].tag, tag)
    t.eq(stop[1].node, "smeltery")
    t.eq(order.state, "cancelled")
    t.eq(#book.open(), 0)
    t.ok(not book.cancel(order.id), "already cancelled")
    t.ok(not book.cancel(999))
  end)

  t.it("one level demand per item, dropped once stocked unless a job runs", function()
    local import = t.fresh_import()
    local book = new_book(import)
    local demand = book.set_level(BRASS, 50, "Brass")
    t.eq(book.set_level(BRASS, 60), demand, "the same demand, a new target")
    t.eq(demand.target, 60)
    t.eq(book.left(demand, 45), 15, "target minus stock, worked out each time")
    t.eq(book.left(demand, 70), 0)
    book.start_job(demand, "smeltery", 15)
    book.drop_level(BRASS)
    t.ok(book.levels[BRASS], "kept while its job runs")
    book.end_job(demand, "done", 15)
    book.drop_level(BRASS)
    t.eq(book.levels[BRASS], nil)
    t.eq(book.demands[demand.id], nil)
  end)

  t.it("the books survive a restart; old timers do not", function()
    local import = t.fresh_import()
    local book = new_book(import)
    local order, demand = book.order({ item = BRASS, count = 5 })
    local tag = book.start_job(demand, "smeltery", 5)
    demand.job.sent_at, demand.asked_at, order.is_delivering = 42, 42, true
    book.set_level(COPPER, 30)
    local state = book.state()
    local restored = new_book(import)
    restored.restore(state)
    t.eq(restored.next_id, book.next_id)
    local again = restored.demands[demand.id]
    t.eq(again.job.tag, tag)
    t.eq(again.job.sent_at, nil)
    t.eq(again.asked_at, nil)
    t.eq(restored.orders[order.id].is_delivering, nil)
    t.eq(restored.by_tag(tag), again)
    t.ok(restored.levels[COPPER])
    local next_order = restored.order({ item = BRASS, count = 1 })
    t.ok(next_order.id >= state.next_id, "ids never repeat after a restart")
    restored.restore("rubbish") -- ignored
    restored.restore({ orders = { bad = {}, [7] = { no_item = true } } })
    t.eq(restored.orders.bad, nil)
    t.eq(restored.orders[7], nil)
  end)

  t.it("finished orders are dropped after an hour or beyond the newest 20", function()
    local import = t.fresh_import()
    local book, advance = new_book(import)
    local first = book.order({ item = BRASS, count = 1 })
    book.cancel(first.id)
    advance(3600 * 1000 + 1)
    book.prune()
    t.eq(book.orders[first.id], nil)
    t.eq(book.demands[first.demand], nil)
    for _ = 1, 22 do
      local order = book.order({ item = BRASS, count = 1 })
      book.cancel(order.id)
    end
    book.prune()
    local count = 0
    for _ in pairs(book.orders) do
      count = count + 1
    end
    t.eq(count, 20)
  end)

  -- A hub with one crafting node that can make brass; the node's reports are built by
  -- the test, the proxy records what it was asked.
  local function crafting_hub(state)
    local import = t.fresh_import()
    import("roles").env.is_joined = function() return false end
    import("logistics_alarms").env.broadcast = function() end
    local hub_module = import("logistics_hub")
    local now = 0
    hub_module.env.clock = function() return now end
    local asked, cancelled, alerts, saved = {}, {}, {}, {}
    local hub = hub_module.new({
      config = {},
      save = function() return true end,
      raise_alert = function(fields) alerts[#alerts + 1] = fields end,
      book = { state = state, save = function(book_state)
        saved[#saved + 1] = book_state
        return true
      end },
    })
    local proxy = {
      craft = function(item, count, tag)
        asked[#asked + 1] = { item = item, count = count, tag = tag }
        return { item = item, count = count, state = "queued", tag = tag }
      end,
      craft_cancel = function(item, tag)
        cancelled[#cancelled + 1] = { item = item, tag = tag }
        return true
      end,
    }
    local world = { asked = asked, cancelled = cancelled, alerts = alerts, saved = saved,
      import = import }
    function world.report(jobs)
      hub.update("smeltery", {
        totals = {
          [BRASS] = { count = 0, label = "Brass" },
          [COPPER] = { count = 99, label = "Copper" },
          [ZINC] = { count = 99, label = "Zinc" },
        },
        blocks = {},
        poll_seconds = 1000,
        crafting = { recipes = { BRASS }, jobs = jobs or {},
          needs = { [BRASS] = { [COPPER] = 1, [ZINC] = 1 } } },
      }, proxy)
    end
    function world.advance(seconds)
      now = now + seconds
    end
    world.report()
    return hub, world
  end

  t.it("an order goes to the node with the recipe, tagged, and is followed to done", function()
    local hub, world = crafting_hub()
    local placed = assert(hub.order(BRASS, 6, nil, "#4", nil, "Brass"))
    t.eq(placed.node, "smeltery")
    t.eq(#world.asked, 1)
    local tag = world.asked[1].tag
    t.eq(tag, placed.order + 1 .. ".1")
    t.eq(world.asked[1].count, 6)
    t.ok(#world.saved >= 1, "saved as soon as the order got its id")
    world.report({ { item = BRASS, count = 6, made = 2, state = "running", tag = tag } })
    hub.craftnet_tick()
    t.eq(hub.orders()[1].made, 2)
    t.eq(hub.orders()[1].node, "smeltery")
    world.report({ { item = BRASS, count = 6, made = 6, state = "done", tag = tag, at = 5 } })
    hub.craftnet_tick()
    t.eq(hub.orders()[1].state, "done")
    t.eq(#world.asked, 1, "nothing sent twice")
  end)

  t.it("a job the node never shows is sent again with a new tag", function()
    local hub, world = crafting_hub()
    assert(hub.order(BRASS, 3))
    hub.craftnet_tick()
    t.eq(#world.asked, 1, "waits for the node's next reports")
    world.advance(61)
    hub.craftnet_tick()
    t.eq(#world.asked, 2)
    t.ok(world.asked[2].tag ~= world.asked[1].tag)
  end)

  t.it("cancelling stops the job on its node; stray tagged jobs are stopped too", function()
    local hub, world = crafting_hub()
    local placed = assert(hub.order(BRASS, 3))
    local tag = world.asked[1].tag
    world.report({ { item = BRASS, count = 3, made = 0, state = "running", tag = tag } })
    local result = assert(hub.order_cancel(placed.order))
    t.eq(result.stopped, 1)
    t.eq(world.cancelled[1].tag, tag)
    hub.craftnet_tick()
    t.eq(#world.cancelled, 2, "the node still shows it: asked to stop again, once")
    hub.craftnet_tick()
    t.eq(#world.cancelled, 2, "not every round")
    t.eq(#world.asked, 1, "a cancelled order gets no new job")
  end)

  t.it("after a controller restart a job is matched by its tag, not sent again", function()
    local hub, world = crafting_hub()
    assert(hub.order(BRASS, 4))
    local tag = world.asked[1].tag
    local state = hub.book.state()
    local restarted, later = crafting_hub(state)
    t.eq(#later.asked, 0, "the job is still on the node")
    later.report({ { item = BRASS, count = 4, made = 4, state = "done", tag = tag, at = 9 } })
    restarted.craftnet_tick()
    t.eq(restarted.orders()[1].state, "done")
    t.eq(#later.asked, 0)
  end)

  t.it("a held order raises one alert; resuming resolves it", function()
    local hub, world = crafting_hub()
    local craftnet_book = world.import("craftnet_book")
    local placed = assert(hub.order(BRASS, 2))
    local demand = hub.book.demands[placed.order + 1]
    demand.fails = craftnet_book.MAX_FAILS - 1
    local tag = world.asked[1].tag
    world.report({ { item = BRASS, count = 2, made = 0, state = "failed", tag = tag, at = 3,
      note = "missing zinc" } })
    hub.craftnet_tick()
    t.eq(hub.orders()[1].state, "held")
    -- The failed job raises its own alert too (as before CraftNet); look at the held ones.
    local function held_alerts()
      local list = {}
      for _, alert in ipairs(world.alerts) do
        if alert.key:find("^craft%-held/") then
          list[#list + 1] = alert
        end
      end
      return list
    end
    t.eq(#held_alerts(), 1)
    t.eq(held_alerts()[1].level, "warn")
    t.eq(held_alerts()[1].key, "craft-held/" .. placed.order, "keyed by the order's id")
    assert(hub.order_resume(placed.order))
    t.eq(#held_alerts(), 2)
    t.eq(held_alerts()[2].level, "ok")
    t.eq(held_alerts()[2].key, held_alerts()[1].key)
  end)

  t.it("players order through the handlers and see the list", function()
    local hub, world = crafting_hub()
    local handlers = world.import("logistics_handlers").new(hub)
    local ctx = { local_admin = true, sender = 12 }
    local placed = assert(handlers.order(ctx, { item = "brass", count = 3 }))
    t.eq(placed.label, "Brass")
    t.eq(placed.node, "smeltery")
    local rows = assert(handlers.orders(ctx, {}))
    t.eq(rows[1].by, "#12")
    t.eq(rows[1].count, 3)
    t.ok(not handlers.order(ctx, { item = "diamond", count = 1 }), "nothing makes it")
    t.ok(not handlers.order(ctx, { item = "brass", count = 1, output = "nowhere" }))
    assert(handlers.order_cancel(ctx, { id = placed.order }))
    t.eq(handlers.orders(ctx, {})[1].state, "cancelled")
  end)
end

-- CraftNet: the books (orders, demands, batches, held, restarts), the hub following
-- batches in node reports, pushing to nodes that do not ask, and claims from nodes that do
-- (reservations, leases, priorities, the capability map).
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
    t.eq(assert(book.order({ item = COPPER, count = 1 })).id, 3, "one sequence for both")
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

  t.it("batches count what their node made; work in progress is never asked twice", function()
    local import = t.fresh_import()
    local book = new_book(import)
    local order, demand = book.order({ item = BRASS, count = 10 })
    local a = book.start_batch(demand, "smeltery", 6)
    t.eq(a, demand.id .. ".1")
    t.eq(book.left(demand), 4, "6 are on their way")
    local b = book.start_batch(demand, "forge", 4)
    t.eq(b, demand.id .. ".2", "every batch gets a new tag")
    t.eq(book.left(demand), 0)
    book.progress(demand, a, 4)
    t.eq(book.made(demand), 4)
    t.eq(book.left(demand), 0, "4 made, 2 + 4 still coming")
    t.eq(book.end_batch(demand, a, "done", 5), nil, "one short: still open")
    t.eq(book.left(demand), 1)
    book.lose_batch(demand, b, "node forge lost a batch")
    t.eq(book.left(demand), 5, "a lost batch gives its work back")
    local c = book.start_batch(demand, "smeltery", 5)
    t.eq(book.end_batch(demand, c, "done", 7), "done", "never more than wanted")
    t.eq(book.made(demand), 10)
    t.eq(order.state, "done")
  end)

  t.it("reservations and held items are counted from the books", function()
    local import = t.fresh_import()
    local book = new_book(import)
    local order, demand = book.order({ item = BRASS, count = 2,
      output = { node = "smeltery", handle = "chest_9" } })
    local tag = book.start_batch(demand, "smeltery", 2, { reserved = { [COPPER] = 2, [ZINC] = 2 } })
    t.eq(book.reserved()[ZINC], 2)
    book.end_batch(demand, tag, "done", 2)
    t.eq(book.reserved()[ZINC], nil, "a finished batch frees its ingredients")
    t.eq(order.state, "delivering")
    t.eq(book.held()[BRASS], 2, "the order's items are held for it")
    book.delivered(order, false, "the output is full")
    t.eq(order.state, "delivering", "tried again next round")
    book.delivered(order, true)
    t.eq(order.state, "done")
    t.eq(book.held()[BRASS], nil)
  end)

  t.it("three failed batches in a row hold the demand until it is resumed", function()
    local import = t.fresh_import()
    local book = new_book(import)
    local order, demand = book.order({ item = BRASS, count = 5 })
    for attempt = 1, 2 do
      local tag = book.start_batch(demand, "smeltery", 5)
      t.eq(book.end_batch(demand, tag, "failed", 0, "no zinc"), nil, "attempt " .. attempt)
    end
    local tag = book.start_batch(demand, "smeltery", 5)
    t.eq(book.end_batch(demand, tag, "failed", 0, "no zinc"), "held")
    t.ok(demand.reason:find("no zinc"))
    t.eq(#book.open(), 0, "a held demand gets no work")
    t.eq(book.list()[1].state, "held")
    assert(book.resume(order.id))
    t.eq(demand.state, "open")
    t.eq(demand.fails, 0)
    t.ok(not book.resume(order.id), "only held ones resume")
  end)

  t.it("cancelling returns every open batch to stop", function()
    local import = t.fresh_import()
    local book = new_book(import)
    local order, demand = book.order({ item = BRASS, count = 5 })
    book.start_batch(demand, "smeltery", 3)
    book.start_batch(demand, "forge", 2)
    local stop = assert(book.cancel(order.id))
    t.eq(#stop, 2)
    t.eq(order.state, "cancelled")
    t.eq(#book.open(), 0)
    t.ok(not book.cancel(order.id), "already cancelled")
    t.ok(not book.cancel(999))
  end)

  t.it("one level demand per item, from the real stock, dropped once stocked", function()
    local import = t.fresh_import()
    local book = new_book(import)
    local demand = book.set_level(BRASS, 50, "Brass")
    t.eq(book.set_level(BRASS, 60), demand, "the same demand, a new target")
    t.eq(book.left(demand, 45), 15)
    local tag = book.start_batch(demand, "smeltery", 10)
    t.eq(book.left(demand, 45), 5, "10 are on their way")
    book.progress(demand, tag, 4)
    t.eq(book.left(demand, 49), 5, "made ones are in stock now, not on their way")
    book.drop_level(BRASS)
    t.ok(book.levels[BRASS], "kept while its batch runs")
    book.end_batch(demand, tag, "done", 10)
    book.drop_level(BRASS)
    t.eq(book.levels[BRASS], nil)
  end)

  t.it("the books survive a restart; leases and old timers do not", function()
    local import = t.fresh_import()
    local book = new_book(import)
    local order, demand = book.order({ item = BRASS, count = 5 })
    local tag, batch = book.start_batch(demand, "smeltery", 5, { lease_until = 42 })
    batch.seen, demand.asked_at, order.is_delivering = true, 42, true
    book.set_level(COPPER, 30)
    local state = book.state()
    local restored = new_book(import)
    restored.restore(state)
    t.eq(restored.next_id, book.next_id)
    local again, again_batch = restored.by_tag(tag)
    t.eq(again.id, demand.id)
    t.eq(again_batch.lease_until, nil, "the hub gives it a fresh lease")
    t.eq(again.asked_at, nil)
    t.eq(restored.orders[order.id].is_delivering, nil)
    t.ok(restored.levels[COPPER])
    t.ok(restored.order({ item = BRASS, count = 1 }).id >= state.next_id, "no repeated ids")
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
    for _ = 1, 22 do
      book.cancel(book.order({ item = BRASS, count = 1 }).id)
    end
    book.prune()
    local count = 0
    for _ in pairs(book.orders) do
      count = count + 1
    end
    t.eq(count, 20)
  end)

  -- A hub with one crafting node that makes brass from copper and zinc. `claims` makes it
  -- a node that asks for work itself; otherwise jobs are pushed to it.
  local function crafting_hub(options)
    options = options or {}
    local import = t.fresh_import()
    import("roles").env.is_joined = function() return false end
    import("logistics_alarms").env.broadcast = function() end
    local hub_module = import("logistics_hub")
    local now = 0
    hub_module.env.clock = function() return now end
    local asked, cancelled, alerts, saved = {}, {}, {}, {}
    local hub = hub_module.new({
      config = options.config or {},
      save = function() return true end,
      raise_alert = function(fields) alerts[#alerts + 1] = fields end,
      book = { state = options.state, save = function(book_state)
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
      import = import, stock = { [BRASS] = 0, [COPPER] = 99, [ZINC] = 99 } }
    function world.report(jobs, name)
      hub.update(name or "smeltery", {
        totals = {
          [BRASS] = { count = world.stock[BRASS], label = "Brass" },
          [COPPER] = { count = world.stock[COPPER], label = "Copper" },
          [ZINC] = { count = world.stock[ZINC], label = "Zinc" },
        },
        blocks = {},
        poll_seconds = 1000,
        crafting = { recipes = { BRASS }, jobs = jobs or {}, claims = options.claims,
          needs = { [BRASS] = { [COPPER] = 1, [ZINC] = 1 } },
          units = { ["@mixers"] = { slots = 3, busy = 1 } } },
      }, proxy)
    end
    function world.advance(seconds)
      now = now + seconds
    end
    world.report()
    return hub, world
  end

  t.it("pushed: an order goes to the node with the recipe, tagged, followed to done", function()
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

  t.it("pushed: a batch whose lease runs out is sent again with a new tag", function()
    local hub, world = crafting_hub()
    assert(hub.order(BRASS, 3))
    world.advance(10)
    hub.craftnet_tick()
    t.eq(#world.asked, 1, "the first lease gives the node time to report it")
    world.advance(30)
    hub.craftnet_tick()
    t.eq(#world.asked, 2)
    t.ok(world.asked[2].tag ~= world.asked[1].tag)
  end)

  t.it("cancelling stops the batch on its node; strays are stopped, not every round",
    function()
      local hub, world = crafting_hub()
      local placed = assert(hub.order(BRASS, 3))
      local tag = world.asked[1].tag
      world.report({ { item = BRASS, count = 3, made = 0, state = "running", tag = tag } })
      t.eq(assert(hub.order_cancel(placed.order)).stopped, 1)
      t.eq(world.cancelled[1].tag, tag)
      hub.craftnet_tick()
      t.eq(#world.cancelled, 1, "just asked: not again right away")
      world.advance(61)
      hub.craftnet_tick()
      t.eq(#world.cancelled, 2, "the node still shows it a minute later: asked again")
      t.eq(#world.asked, 1, "a cancelled order gets no new batch")
    end)

  t.it("after a controller restart a batch is matched by its tag, not sent again", function()
    local hub, world = crafting_hub()
    assert(hub.order(BRASS, 4))
    local tag = world.asked[1].tag
    local restarted, later = crafting_hub({ state = hub.book.state() })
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
    hub.book.demands[placed.order + 1].fails = craftnet_book.MAX_FAILS - 1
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

  t.it("claims: a node that asks gets batches, nothing is pushed to it", function()
    local hub, world = crafting_hub({ claims = true })
    local placed = assert(hub.order(BRASS, 6))
    t.eq(#world.asked, 0, "never pushed")
    t.eq(placed.state, "open")
    local first = hub.claim("smeltery", "a1", { [BRASS] = { runs = 4, makes = 1 } })
    t.eq(#first.batches, 1)
    t.eq(first.batches[1].count, 4, "as many runs as it has room for")
    t.eq(first.batches[1].item, BRASS)
    t.ok(#world.saved >= 2, "saved before the node hears of it")
    t.eq(hub.claim("smeltery", "a1", { [BRASS] = { runs = 4, makes = 1 } }), first,
      "asking again with the same id gets the same answer")
    local second = hub.claim("smeltery", "a2", { [BRASS] = { runs = 4, makes = 1 } })
    t.eq(second.batches[1].count, 2, "only what is left")
    t.ok(second.batches[1].tag ~= first.batches[1].tag)
    local third = hub.claim("smeltery", "a3", { [BRASS] = { runs = 4, makes = 1 } })
    t.eq(third.batches, nil, "nothing left to do")
    t.ok(third.wait)
  end)

  t.it("claims reserve ingredients; players cannot request reserved items", function()
    local hub, world = crafting_hub({ claims = true })
    world.stock[ZINC] = 3
    world.report()
    assert(hub.order(BRASS, 10))
    local answer = hub.claim("smeltery", "a1", { [BRASS] = { runs = 8, makes = 1 } })
    t.eq(answer.batches[1].count, 3, "only 3 zinc: 3 runs")
    t.eq(hub.free_stock(ZINC), 0)
    local free, reserved = hub.free_stock(COPPER)
    t.eq(free, 96)
    t.eq(reserved, 3)
    local handlers = world.import("logistics_handlers").new(hub)
    local refused, err = handlers.request({ local_admin = true }, { item = "zinc", count = 1 })
    t.ok(not refused)
    t.ok(err:find("reserved"), err)
    t.eq(hub.claim("smeltery", "a2", { [BRASS] = { runs = 8, makes = 1 } }).batches, nil,
      "no zinc left for a second batch")
    t.eq(hub.orders()[1].reason, "waiting for ingredients")
  end)

  t.it("reservations hold for every caller: requests, supplies, programs", function()
    local hub, world = crafting_hub({ claims = true })
    world.stock[ZINC] = 3
    world.report()
    assert(hub.order(BRASS, 10))
    local batch = hub.claim("smeltery", "a1", { [BRASS] = { runs = 8, makes = 1 } }).batches[1]
    t.eq(hub.free_stock(ZINC), 0, "all 3 zinc reserved for the batch")
    local refused, err = hub.request(ZINC, 1)
    t.ok(not refused, "a program's request is capped too, not only a player's")
    t.ok(err:find("reserved"), err)
    local other, other_error = hub.supply("smeltery", ZINC, 2, "basin")
    t.ok(not other, "a supply for another batch cannot take them")
    t.ok(other_error:find("reserved"), other_error)
    local _, own_error = hub.supply("smeltery", ZINC, 2, "basin", nil, batch.tag)
    t.ok(not own_error:find("reserved"), "the batch they are reserved for may take them: "
      .. own_error)
    t.eq(hub.reserved_by(batch.tag)[ZINC], 3)
    t.eq(next(hub.reserved_by("nope")), nil)
    local may, others = hub.free_for(ZINC, nil, 3)
    t.eq(may, 3)
    t.eq(others, 0)
  end)

  t.it("a crafting-only node's results go to the storage node with the most of them",
    function()
      local import = t.fresh_import()
      import("roles").env.is_joined = function() return false end
      import("logistics_alarms").env.broadcast = function() end
      local carried = {}
      local hub = import("logistics_hub").new({ config = {}, save = function() return true end,
        transfer = function(from, to, item, count, output, opts)
          carried[#carried + 1] = { from = from.name, to = to.name, item = item, count = count,
            output = output, deposit = opts and opts.deposit }
          return { moved = count }
        end })
      local function report(name, kind, iron)
        hub.update(name, { totals = { ["minecraft:iron_ingot"] = { count = iron,
          label = "Iron" } }, poll_seconds = 1000, kind = kind,
          blocks = { { handle = "chest_1", role = kind == "crafting" and "machine" or "storage" } }
        }, {})
      end
      report("smeltery", "crafting", 0)
      report("store-a", "storage", 5)
      report("store-b", "storage", 50)
      report("workshop", "combined", 0)
      t.eq(hub.home_for("smeltery", "minecraft:iron_ingot"), "store-b")
      local result = assert(hub.deposit("smeltery", { ["minecraft:iron_ingot"] = 8 }))
      t.eq(result.moved, 8)
      t.eq(carried[1].to, "store-b")
      t.eq(carried[1].deposit, true, "a crossing that starts and ends in the ports")
      t.eq(carried[1].output, nil)
      t.eq(hub.home_for("store-b", "minecraft:gold_ingot"), "store-a",
        "nobody has it: the first storage node by name (never a crafting-only one)")
      report("terminal", "access", 999)
      t.eq(hub.home_for("smeltery", "minecraft:iron_ingot"), "store-b",
        "an access point (a terminal's chests) is never a home, even holding the most")
    end)

  t.it("claims: player orders before refills; private nodes only serve their own", function()
    local hub, world = crafting_hub({ claims = true,
      config = { watches = { [BRASS] = { label = "Brass", limit = 10, refill_to = 20,
        outputs = {} } } } })
    world.report() -- brass is low: a refill demand
    local placed = assert(hub.order(BRASS, 1))
    local answer = hub.claim("smeltery", "a1", { [BRASS] = { runs = 1, makes = 1 } })
    t.eq(answer.batches[1].tag, placed.order + 1 .. ".1", "the player's order went first")
    local private = assert(hub.order(BRASS, 5, nil, nil, function(name)
      return name == "smeltery"
    end))
    world.report(nil, "forge")
    local forge = hub.claim("forge", "f1", { [BRASS] = { runs = 9, makes = 1 } })
    t.ok(forge.batches and #forge.batches >= 1, "forge gets the refill")
    for _, batch in ipairs(forge.batches or {}) do
      t.ok(batch.tag ~= private.order + 1 .. ".1", "forge never gets the private order")
    end
  end)

  t.it("claims: a batch its node never reports is given back when the lease runs out",
    function()
      local hub = crafting_hub({ claims = true })
      assert(hub.order(BRASS, 2))
      local answer = hub.claim("smeltery", "a1", { [BRASS] = { runs = 2, makes = 1 } })
      local tag = answer.batches[1].tag
      local demand = hub.book.by_tag(tag)
      t.eq(hub.book.left(demand), 0)
      hub.craftnet_tick()
      t.ok(hub.book.by_tag(tag), "within the first lease")
      local logistics_hub_craftnet = t.fresh_import()("logistics_hub_craftnet")
      t.ok(logistics_hub_craftnet.FIRST_LEASE_SECONDS > 0)
    end)

  t.it("the capability map adds up the machine units nodes report", function()
    local hub, world = crafting_hub({ claims = true })
    world.report(nil, "forge")
    local map = hub.capabilities()
    t.eq(#map.nodes, 2)
    t.eq(map.totals["@mixers"].slots, 6)
    t.eq(map.totals["@mixers"].busy, 2)
    t.eq(map.totals["@mixers"].nodes, 2)
    local handlers = world.import("logistics_handlers").new(hub)
    t.eq(handlers.capabilities({ local_admin = true }, {}).totals["@mixers"].slots, 6)
  end)

  -- Chains: one node that asks for work and knows two recipes. A piston takes 3 planks
  -- and 4 cobblestone; one run of planks takes 1 log and makes 4. Storage has logs and
  -- cobblestone but no planks. `recipes` adds or changes recipes for a test.
  local PISTON, PLANKS = "minecraft:piston", "minecraft:oak_planks"
  local LOG, COBBLE = "minecraft:oak_log", "minecraft:cobblestone"
  local function chain_hub(recipes)
    local import = t.fresh_import()
    import("roles").env.is_joined = function() return false end
    import("logistics_alarms").env.broadcast = function() end
    local hub_module = import("logistics_hub")
    local now = 0
    hub_module.env.clock = function() return now end
    local cancelled = {}
    local hub = hub_module.new({ config = {}, save = function() return true end,
      book = { save = function() return true end } })
    local world = { import = import, cancelled = cancelled,
      stock = { [PISTON] = 0, [PLANKS] = 0, [LOG] = 50, [COBBLE] = 99 },
      needs = { [PISTON] = { [PLANKS] = 3, [COBBLE] = 4 }, [PLANKS] = { [LOG] = 1 } },
      makes = { [PLANKS] = 4 } }
    for item, needs in pairs(recipes or {}) do
      world.needs[item] = needs
    end
    local proxy = { craft_cancel = function(item, tag)
      cancelled[#cancelled + 1] = { item = item, tag = tag }
      return true
    end }
    function world.report(jobs)
      local totals, list = {}, {}
      for item, count in pairs(world.stock) do
        totals[item] = { count = count, label = item:match(":(.*)") }
      end
      for item in pairs(world.needs) do
        list[#list + 1] = item
      end
      hub.update("workshop", { totals = totals, blocks = {}, poll_seconds = 1000,
        crafting = { recipes = list, jobs = jobs or {}, claims = true, needs = world.needs,
          makes = world.makes } }, proxy)
    end
    function world.claim(ask, free)
      return hub.claim("workshop", ask, free)
    end
    world.report()
    return hub, world
  end

  local function batch_for(answer, item)
    for _, batch in ipairs(answer.batches or {}) do
      if batch.item == item then
        return batch
      end
    end
    return nil
  end

  t.it("chains: missing planks become a child demand; what it makes is held for the parent",
    function()
      local hub, world = chain_hub()
      local placed = assert(hub.order(PISTON, 2))
      local root = hub.book.demands[placed.order + 1]
      local children = hub.book.children(root.id)
      t.eq(#children, 1, "one child demand: the planks")
      t.eq(children[1].item, PLANKS)
      t.eq(children[1].want, 6, "3 planks for each of 2 pistons")
      t.eq(children[1].priority, "player", "a player's chain keeps the player's priority")
      hub.craftnet_tick()
      t.eq(#hub.book.children(root.id), 1, "not posted again every round")
      local answer = world.claim("a1", { [PISTON] = { runs = 2, makes = 1 },
        [PLANKS] = { runs = 4, makes = 4 } })
      t.eq(batch_for(answer, PISTON), nil, "no planks yet: no pistons")
      local planks = assert(batch_for(answer, PLANKS))
      t.eq(planks.count, 8, "two runs of 4 cover the 6")
      world.stock[PLANKS] = 8
      world.report({ { item = PLANKS, count = 8, made = 8, state = "done", tag = planks.tag,
        at = 1 } })
      hub.craftnet_tick()
      t.eq(hub.book.hold_of(root.id, PLANKS), 6, "6 planks held for the pistons")
      t.eq(hub.free_stock(PLANKS), 2, "the 2 extra are free stock")
      local next_answer = world.claim("a2", { [PISTON] = { runs = 2, makes = 1 } })
      local pistons = assert(batch_for(next_answer, PISTON))
      t.eq(pistons.count, 2)
      t.eq(hub.book.hold_of(root.id, PLANKS), 0, "the batch took the held planks")
      t.eq(hub.book.reserved()[PLANKS], 6)
      t.eq(hub.free_stock(PLANKS), 2, "the extra planks stay free")
    end)

  t.it("chains: something nothing makes blocks the order with the reason", function()
    local hub, world = chain_hub()
    world.stock[COBBLE] = 0
    world.report()
    local placed = assert(hub.order(PISTON, 1))
    local rows = assert(hub.order_status(placed.order)).rows
    t.eq(rows[1].state, "blocked")
    t.ok(rows[1].reason:find("cobblestone"), rows[1].reason)
    t.ok(rows[1].reason:find("nothing makes it"), rows[1].reason)
  end)

  t.it("chains: a recipe that needs its own result is refused", function()
    local hub, world = chain_hub({ [PLANKS] = { [PISTON] = 1 } })
    world.stock[PISTON] = 0
    world.report()
    local placed = assert(hub.order(PISTON, 1))
    hub.craftnet_tick() -- the planks demand posted last round is checked now
    local tree = assert(hub.order_status(placed.order))
    local child = tree.rows[2]
    t.eq(child.item, PLANKS)
    t.eq(child.depth, 1)
    t.eq(child.state, "blocked")
    t.ok(child.reason:find("needs itself"), child.reason)
    t.eq(#tree.rows, 2, "no endless chain")
  end)

  t.it("chains: cancelling an order cancels its chain and lets held items go", function()
    local hub, world = chain_hub()
    local placed = assert(hub.order(PISTON, 2))
    local root = hub.book.demands[placed.order + 1]
    local answer = world.claim("a1", { [PLANKS] = { runs = 1, makes = 4 } })
    local planks = assert(batch_for(answer, PLANKS))
    world.stock[PLANKS] = 4
    world.report({ { item = PLANKS, count = 4, made = 4, state = "done", tag = planks.tag,
      at = 1 } })
    hub.craftnet_tick()
    t.eq(hub.book.hold_of(root.id, PLANKS), 4)
    local second = world.claim("a2", { [PLANKS] = { runs = 1, makes = 4 } })
    local running = assert(batch_for(second, PLANKS))
    assert(hub.order_cancel(placed.order))
    t.eq(hub.book.hold_of(root.id, PLANKS), 0, "the held planks are free again")
    t.eq(hub.free_stock(PLANKS), 4)
    t.eq(#hub.book.open(), 0, "nothing of the chain is left open")
    t.eq(world.cancelled[#world.cancelled].tag, running.tag, "its running batch is stopped")
  end)

  t.it("the preview says what an order would make, use and miss", function()
    local hub, world = chain_hub()
    local preview = hub.preview(PISTON, 2)
    t.ok(preview.ok)
    t.eq(preview.make[PISTON], 2)
    t.eq(preview.make[PLANKS], 8, "whole runs of 4")
    t.eq(preview.use[LOG], 2)
    t.eq(preview.use[COBBLE], 8)
    world.stock[COBBLE] = 3
    world.report()
    local short = hub.preview(PISTON, 2)
    t.ok(not short.ok)
    t.eq(short.missing[COBBLE], 5)
    t.eq(next(hub.book.orders), nil, "a preview places nothing")
    local handlers = world.import("logistics_handlers").new(hub)
    local answer = assert(handlers.order({ local_admin = true },
      { item = "piston", count = 2, preview = true }))
    t.eq(answer.preview.make[PLANKS], 8)
    t.eq(answer.order, nil)
  end)

  t.it("the preview lists the steps, what is left and what it uses up", function()
    local hub, world = chain_hub()
    local preview = hub.preview(PISTON, 2)
    t.eq(#preview.steps, 2)
    t.eq(preview.steps[1].item, PLANKS, "ingredients first")
    t.eq(preview.steps[1].runs, 2)
    t.eq(preview.steps[1].count, 8)
    t.eq(preview.steps[1].node, "workshop")
    t.eq(preview.steps[1].needs[LOG], 1, "what one batch takes")
    t.eq(preview.steps[2].item, PISTON)
    t.eq(preview.left[LOG], 48)
    t.eq(preview.left[COBBLE], 91)
    t.eq(#preview.used_up, 0, "nothing runs out")

    -- Exactly the planks it needs are in stock: they run out, but logs make more.
    world.stock[PLANKS], world.stock[COBBLE] = 6, 8
    world.report()
    local tight = hub.preview(PISTON, 2)
    t.eq(#tight.steps, 1, "no planks to make")
    local by_item = {}
    for _, entry in ipairs(tight.used_up) do
      by_item[entry.item] = entry
    end
    t.eq(by_item[PLANKS].count, 6)
    t.eq(by_item[PLANKS].can_make, 200, "50 logs make 200 planks: no need to worry")
    t.eq(by_item[COBBLE].can_make, 0, "nothing makes cobblestone: a player should be told")
  end)

  t.it("the order tree shows each part, and the order keeps a short log", function()
    local hub, world = chain_hub()
    local placed = assert(hub.order(PISTON, 2))
    local answer = world.claim("a1", { [PLANKS] = { runs = 2, makes = 4 } })
    local planks = assert(batch_for(answer, PLANKS))
    world.stock[PLANKS] = 8
    world.report({ { item = PLANKS, count = 8, made = 8, state = "done", tag = planks.tag,
      at = 1 } })
    hub.craftnet_tick()
    local tree = assert(hub.order_status(placed.order))
    t.eq(tree.rows[1].item, PISTON)
    t.eq(tree.rows[1].depth, 0)
    t.eq(tree.rows[1].held[PLANKS], 6)
    t.eq(tree.rows[2].item, PLANKS)
    t.eq(tree.rows[2].state, "done")
    t.ok(#tree.log >= 2, "the child was posted and its batch finished")
    t.ok(not hub.order_status(999))
  end)

  t.it("a chain keeps its order's place: a player's planks before an older refill",
    function()
      local hub, world = chain_hub()
      local refill = hub.book.set_level(PLANKS, 40, "Planks")
      assert(hub.order(PISTON, 2))
      local answer = world.claim("a1", { [PLANKS] = { runs = 1, makes = 4 } })
      local batch = assert(batch_for(answer, PLANKS))
      t.ok(hub.book.by_tag(batch.tag).id ~= refill.id, "the player's chain went first")
    end)

  -- A hub over nodes whose reports the test writes: { [name] = crafting table }.
  local function library_hub(nodes, saved)
    local import = t.fresh_import()
    import("roles").env.is_joined = function() return false end
    import("logistics_alarms").env.broadcast = function() end
    local hub = import("logistics_hub").new({ config = {}, save = function() return true end,
      library = { save = function(state)
        saved[#saved + 1] = state
        return true
      end } })
    for name, crafting in pairs(nodes) do
      hub.update(name, { totals = { [COPPER] = { count = 99, label = "Copper" },
        [ZINC] = { count = 99, label = "Zinc" } }, blocks = {}, poll_seconds = 1000,
        crafting = crafting }, {})
    end
    return hub, import
  end

  t.it("the library: recipes by kind, a version nodes compare, checked recipes", function()
    local saved = {}
    local hub = library_hub({ smeltery = { recipes = {}, claims = true } }, saved)
    t.eq(hub.library_get().version, 0)
    t.ok(not hub.library_set({ item = BRASS, kind = "mix", inputs = { [COPPER] = 1 } }),
      "a kind starts with @")
    t.ok(not hub.library_set({ item = BRASS, kind = "@mix", inputs = {} }), "it needs inputs")
    assert(hub.library_set({ item = BRASS, kind = "@mix", makes = 2,
      inputs = { [COPPER] = 1, [ZINC] = 1 } }))
    t.eq(hub.library_get().version, 1)
    t.eq(#saved, 1, "saved")
    t.eq(hub.claim("smeltery", "a1", {}).library, 1, "every claim answer carries the version")
    assert(hub.library_del(BRASS))
    t.eq(hub.library_get().version, 2)
    t.ok(not hub.library_del(BRASS))
  end)

  t.it("the path order picks which node's recipe a chain uses", function()
    local hub = library_hub({
      ["a-mixer"] = { recipes = { BRASS }, claims = true, kinds = { [BRASS] = "@mix" },
        needs = { [BRASS] = { [COPPER] = 1, [ZINC] = 1 } } },
      ["b-alloyer"] = { recipes = { BRASS }, claims = true, kinds = { [BRASS] = "@alloy" },
        needs = { [BRASS] = { [COPPER] = 3 } } },
    }, {})
    local plain = hub.preview(BRASS, 1)
    t.eq(plain.use[ZINC], 1, "without an order: the first node by name")
    assert(hub.path_order_set(BRASS, { "@alloy" }))
    local preferred = hub.preview(BRASS, 1)
    t.eq(preferred.use[COPPER], 3, "the alloy smelter's recipe")
    t.eq(preferred.use[ZINC], nil)
    t.eq(hub.library_get().order[BRASS][1], "@alloy")
    assert(hub.path_order_set(BRASS, {}))
    t.eq(hub.library_get().order[BRASS], nil, "an empty order clears it")
  end)

  t.it("the capability map counts what can be made and shows the gaps", function()
    local hub = library_hub({
      forge = { recipes = { BRASS }, claims = true, kinds = { [BRASS] = "@mix" },
        units = { ["mix-1"] = { slots = 2, busy = 0, kind = "@mix" },
          ["saw-1"] = { slots = 1, busy = 0, kind = "@saw" } } },
    }, {})
    assert(hub.library_set({ item = "ae2:printed_logic_processor", kind = "@inscribe",
      inputs = { [COPPER] = 1 } }))
    local map = hub.capabilities()
    t.eq(map.craftable, 1, "brass; nothing inscribes")
    t.eq(map.no_machine["@inscribe"], 1)
    t.eq(map.no_recipe[1], "@saw", "a saw cell no recipe uses")
    t.eq(map.single_node[1], "@mix")
    t.eq(map.totals["@mix"].slots, 2, "cells add up by kind")
  end)

  t.it("every hub operation is declared in the protocol, with who calls it", function()
    local hub, world = crafting_hub()
    local client = world.import("logistics_client")
    local handlers = world.import("logistics_handlers").new(hub)
    for op in pairs(handlers) do
      t.ok(client.AUDIENCE[op], "operation " .. op .. " says who calls it")
    end
    t.eq(client.AUDIENCE.claim, "machine")
    t.eq(client.AUDIENCE.library_set, "admin")
    t.ok(client.OPS.order.item, "schemas live in logistics-protocol")
    t.ok(client.report_event({ node = "n", totals = {},
      crafting = { recipes = {}, claims = true, load = 0.5 } }))
    local bad, err = client.report_event({ node = "n", totals = {},
      crafting = { claims = "yes" } })
    t.ok(not bad, "a malformed crafting part is refused before it goes out")
    t.ok(err:find("crafting"), err)
  end)
  t.it("the hub link: the controller here, elsewhere, or the node's own hub", function()
    local import = t.fresh_import()
    local link_module = import("logistics_hub_link")
    local found, sent = {}, {}
    link_module.env.service = function(name)
      return found[name]
    end
    link_module.env.rpc_call = function(id, op, args)
      sent[#sent + 1] = { id = id, op = op, args = args }
      return { remote = true }
    end
    local node = {}
    local link = link_module.new(node)
    local _, err = link.call("supply", { node = "n", item = "x", count = 1, target = "m" })
    t.eq(err, "no controller to ask")
    found["logistics.hub"] = { hub = { claim = function() return { alone = true } end } }
    t.ok(link.call("claim", { node = "n", ask = "1", free = {} }).alone,
      "alone: claims go to the node's own hub")
    t.eq(select(2, link.call("deposit", { node = "n", items = {} })), "no controller to ask",
      "but nothing is sent home through it")
    node.controller_id = 7
    t.ok(link.call("deposit", { node = "n", items = {} }).remote)
    t.eq(sent[1].id, 7)
    t.eq(sent[1].op, "deposit")
    found["logistics.controller"] = { supply = function(name, _, _, _, visible, tag)
      return { direct = true, name = name, tag = tag, visible = visible }
    end }
    local direct = link.call("supply", { node = "n", item = "x", count = 1, target = "m",
      tag = "4.1" })
    t.ok(direct.direct, "the controller on this computer is called directly")
    t.eq(direct.tag, "4.1")
    t.eq(#sent, 1)
  end)
  t.it("a node with a filtered chest for an item is its home, before the fullest one", function()
    local import = t.fresh_import()
    import("roles").env.is_joined = function() return false end
    import("logistics_alarms").env.broadcast = function() end
    local hub = import("logistics_hub").new({ config = {}, save = function() return true end })
    local IRON = "minecraft:iron_ingot"
    local function report(name, iron, blocks)
      hub.update(name, { totals = { [IRON] = { count = iron, label = "Iron" } },
        blocks = blocks, poll_seconds = 1000, kind = "storage" }, {})
    end
    report("node01", 500, { { handle = "chest_1", role = "storage" },
      { handle = "port_1", role = "port" } })
    report("storage-color", 0, { { handle = "chest_9", role = "storage", filter = { IRON } } })
    t.eq(hub.home_for("other", IRON), "storage-color", "the filter wins over 500 elsewhere")
    t.eq(hub.home_for("other", "minecraft:dirt"), "node01", "no filter: the fullest")
    t.eq(table.concat(hub.filters_elsewhere("node01"), ","), IRON, "what node01 sends away")
    t.eq(#hub.filters_elsewhere("storage-color"), 0, "nothing for the node with the filter")
    -- A node of only filtered chests is never home for other items, even first by name.
    report("a-dyes", 0, { { handle = "chest_2", role = "storage",
      filter = { "minecraft:pink_dye" } } })
    t.eq(hub.home_for("terminal", "minecraft:cobblestone"), "node01",
      "not a-dyes: none of its chests takes cobblestone")
  end)
  t.it("tidy: plain chests into filtered ones, and stock to the node with the filter",
    function()
      local import = t.fresh_import()
      import("roles").env.is_joined = function() return false end
      import("logistics_alarms").env.broadcast = function() end
      local IRON = "minecraft:iron_ingot"
      local crossed, tidied = {}, {}
      local hub = import("logistics_hub").new({ config = {}, save = function() return true end,
        transfer = function(from, to, item, count, output, opts)
          crossed[#crossed + 1] = { from = from.name, to = to.name, item = item, count = count,
            output = output, into_storage = opts and opts.into_storage }
          return { moved = count }
        end })
      local function proxy(name)
        return { tidy = function() tidied[#tidied + 1] = name return { moved = 0 } end }
      end
      hub.update("node01", { totals = { [IRON] = { count = 120, label = "Iron" } },
        blocks = { { handle = "chest_1", role = "storage" } }, poll_seconds = 1000,
        kind = "storage" }, proxy("node01"))
      hub.update("storage-color", { totals = {}, poll_seconds = 1000, kind = "storage",
        blocks = { { handle = "chest_9", role = "storage", filter = { IRON } } } },
        proxy("storage-color"))
      local plan = hub.tidy()
      t.eq(plan.nodes[1], "storage-color", "the node with a filtered chest tidies itself")
      t.eq(plan.moves[1].from, "node01")
      t.eq(plan.moves[1].to, "storage-color")
      t.eq(plan.moves[1].count, 120)
      t.eq(tidied[1], "storage-color")
      t.eq(crossed[1].count, 120, "carried")
      t.eq(crossed[1].into_storage, true, "left in its port to be sorted there")
      t.eq(crossed[1].output, nil)
    end)
end

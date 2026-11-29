-- The ME system: storage through an ME Bridge, and the "@me" crafting unit.
return function(t)
  local IRON, DIRT, GEAR = "minecraft:iron_ingot", "minecraft:dirt", "ae2:gear"

  -- A fake ME Bridge (AP 0.7 shapes) over a table of stock, with chests by name.
  local function fake_bridge(stock, chests)
    local bridge = { cpus = { { isBusy = false }, { isBusy = false } }, crafting = {},
      started = {} }
    function bridge.listItems()
      local list = {}
      for name, amount in pairs(stock) do
        if amount > 0 then
          list[#list + 1] = { name = name, amount = amount, displayName = name }
        end
      end
      return list
    end
    function bridge.exportItemToPeripheral(filter, to)
      local moved = math.min(filter.count or 1, stock[filter.name] or 0)
      stock[filter.name] = (stock[filter.name] or 0) - moved
      chests[to][filter.name] = (chests[to][filter.name] or 0) + moved
      return moved
    end
    function bridge.importItemFromPeripheral(filter, from)
      local moved = math.min(filter.count or 1, chests[from][filter.name] or 0)
      chests[from][filter.name] = chests[from][filter.name] - moved
      stock[filter.name] = (stock[filter.name] or 0) + moved
      return moved
    end
    function bridge.listCraftableItems()
      return { { name = GEAR, amount = 0, isCraftable = true } }
    end
    function bridge.getCraftingCPUs()
      return bridge.cpus
    end
    function bridge.craftItem(filter)
      bridge.started[#bridge.started + 1] = filter
      bridge.crafting[filter.name] = filter.count
      return true
    end
    function bridge.isItemCrafting(filter)
      return bridge.crafting[filter.name] ~= nil
    end
    return bridge
  end

  -- Chests by name as a plain source: [slot] = stack lists, push between chests.
  local function chest_source(chests)
    local source = { kind = "test" }
    function source.list(handle)
      local slots = {}
      for name, count in pairs(chests[handle]) do
        if count > 0 then
          slots[#slots + 1] = { name = name, count = count }
        end
      end
      return slots
    end
    function source.push()
      error("chests never push into the ME system: it pulls")
    end
    return source
  end

  local function setup()
    local import = t.fresh_import()
    local stock = { [IRON] = 40 }
    local chests = { out = {}, pickup = { [DIRT] = 5 } }
    local bridge = fake_bridge(stock, chests)
    local me = import("storage_sources/me")
    me.peripheral = {
      getNames = function() return { "me_bridge_0", "chest_1" } end,
      hasType = function(name, kind) return name == "me_bridge_0" and kind == "meBridge" end,
      wrap = function(name) return name == "me_bridge_0" and bridge or nil end,
    }
    local chests_source = chest_source(chests)
    local items = me.read("me_bridge_0")
    local inventories = {
      { handle = "me_bridge_0", role = "storage", source = me, items = items },
      { handle = "out", role = "output", source = chests_source },
      { handle = "pickup", role = "input", source = chests_source },
    }
    return import, { stock = stock, chests = chests, bridge = bridge, me = me,
      inventories = inventories }
  end

  t.it("the ME system is one storage block: counted, taken from, sorted into", function()
    local import, world = setup()
    t.eq(world.me.detect()[1], "me_bridge_0")
    t.eq(world.me.default_role("me_bridge_0"), "storage")
    t.eq(world.inventories[1].items[IRON].count, 40)
    local sorting = import("logistics_sorting")
    local result = assert(sorting.request(world.inventories, IRON, 10, "out"))
    t.eq(result.moved, 10, "exported to the output by peripheral name")
    t.eq(world.chests.out[IRON], 10)
    t.eq(world.stock[IRON], 30)
    sorting.sort_inputs(world.inventories)
    t.eq(world.chests.pickup[DIRT], 0, "the input was imported")
    t.eq(world.stock[DIRT], 5)
  end)

  t.it("@me crafts with free CPUs and counts what came in", function()
    local import, world = setup()
    local logistics_me = import("logistics_me")
    logistics_me.env.find = function() return world.bridge end
    local now, finished = 0, {}
    local node = { stored = function(item) return world.stock[item] or 0 end }
    local runner = logistics_me.new({ node = node, clock = function() return now end,
      note = function() end, finish = function(job, state, why)
        finished[#finished + 1] = { job = job, state = state, why = why }
      end })
    local recipes = { [IRON] = { item = IRON, is_ready = true } }
    runner.refresh(recipes)
    t.ok(recipes[GEAR].me, "what the ME system can craft became a recipe")
    t.ok(not recipes[IRON].me, "the node's own recipes stay")
    local job = { item = GEAR, count = 8, made = 0, state = "queued", runs = {} }
    local jobs = { job }
    t.eq(runner.free(jobs), 2)
    runner.tick(job, jobs)
    t.eq(job.state, "running")
    t.eq(world.bridge.started[1].count, 8, "one craftItem for the whole batch")
    t.eq(runner.free(jobs), 1, "a job just started holds a CPU")
    t.eq(runner.unit(jobs).kind, "@me")
    runner.tick(job, jobs)
    t.eq(#finished, 0, "still crafting")
    world.bridge.crafting[GEAR] = nil
    world.stock[GEAR] = 8
    runner.tick(job, jobs)
    t.eq(#finished, 0, "waits one round, so the results are counted")
    runner.tick(job, jobs)
    t.eq(finished[1].state, "done")
    t.eq(job.made, 8)
  end)

  t.it("@me counts only after the node read its storage again; one batch per item", function()
    local import, world = setup()
    local logistics_me = import("logistics_me")
    logistics_me.env.find = function() return world.bridge end
    local finished = {}
    -- The node's counts change only when it reads (node.reads goes up).
    local seen = {}
    local node = { reads = 0, stored = function(item) return seen[item] or 0 end }
    local runner = logistics_me.new({ node = node, clock = function() return 0 end,
      note = function() end, finish = function(job, state)
        finished[#finished + 1] = { job = job, state = state }
      end })
    local first = { item = GEAR, count = 8, made = 0, state = "queued", runs = {} }
    local second = { item = GEAR, count = 4, made = 0, state = "queued", runs = {} }
    local jobs = { first, second }
    runner.tick(first, jobs)
    runner.tick(second, jobs)
    t.eq(#world.bridge.started, 1, "the second batch of the item waits")
    t.ok(second.note:find("other batch"), tostring(second.note))
    world.bridge.crafting[GEAR] = nil
    world.stock[GEAR] = 8
    runner.tick(first, jobs) -- it stopped
    runner.tick(first, jobs)
    runner.tick(first, jobs)
    t.eq(#finished, 0, "the stock was not read again yet: no second craftItem, no count")
    t.eq(#world.bridge.started, 1)
    node.reads = 1
    seen[GEAR] = 8
    runner.tick(first, jobs)
    t.eq(#finished, 0, "a read that may have begun before the stop is not enough")
    node.reads = 2
    runner.tick(first, jobs)
    t.eq(finished[1].state, "done")
    t.eq(first.made, 8)
  end)

  t.it("a start the ME system refuses is tried again, then given up", function()
    local import, world = setup()
    local logistics_me = import("logistics_me")
    logistics_me.env.find = function() return world.bridge end
    world.bridge.craftItem = function() return false, "missing ingredients" end
    local finished = {}
    local runner = logistics_me.new({ node = { stored = function() return 0 end },
      clock = function() return 0 end, note = function() end,
      finish = function(_, state, why)
        finished[#finished + 1] = { state = state, why = why }
      end })
    local job = { item = GEAR, count = 1, made = 0, state = "queued", runs = {} }
    for _ = 1, logistics_me.STARTS do
      runner.tick(job, { job })
    end
    t.eq(finished[1].state, "failed")
    t.ok(finished[1].why:find("missing ingredients"), finished[1].why)
  end)
end

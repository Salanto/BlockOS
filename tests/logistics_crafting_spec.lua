-- Crafting on a node: recipes, teaching, the job runner with retries on scrap and
-- timeouts, ingredients from other nodes, and keep-stocked from the hub.
return function(t)
  local COPPER, ZINC, BRASS = "minecraft:copper_ingot", "create:zinc_ingot", "create:brass_ingot"
  local SCRAP = "create:scrap"
  local ANDESITE, NUGGET = "minecraft:andesite", "minecraft:iron_nugget"
  local ALLOY = "create:andesite_alloy"
  local ALLOY_RECIPE = {
    item = ALLOY,
    steps = {
      { kind = "supply", item = ANDESITE, count = 1, to = "depot" },
      { kind = "supply", item = NUGGET, count = 1, to = "depot" },
      { kind = "wait", item = ALLOY, count = 1, at = "depot", timeout = 10 },
      { kind = "retrieve", from = "depot" },
    },
  }

  local BRASS_RECIPE = {
    item = BRASS,
    makes = 1,
    retries = 2,
    scrap = { SCRAP },
    steps = {
      { kind = "supply", item = COPPER, count = 1, to = "basin" },
      { kind = "supply", item = ZINC, count = 1, to = "basin" },
      { kind = "wait", item = BRASS, count = 1, at = "basin", timeout = 10 },
      { kind = "retrieve", from = "basin" },
    },
  }

  t.it("recipes are checked; only listed scrap fails an attempt", function()
    local recipes = t.fresh_import()("logistics_recipes")
    local recipe = assert(recipes.clean(BRASS_RECIPE))
    t.ok(recipe.is_ready)
    t.eq(recipes.ingredients(recipe)[COPPER], 1)
    t.eq(table.concat(recipes.blocks(recipe), ","), "basin")
    t.eq(recipes.failed_item(recipe, { [SCRAP] = 1 }), SCRAP)
    t.eq(recipes.failed_item(recipe, { ["create:incomplete_thing"] = 1 }), nil,
      "machines hold in-between items while they work")
    t.eq(recipes.runs_for({ makes = 4 }, 10), 3)
    t.ok(not recipes.clean({ item = "not an id" }))
    t.ok(not recipes.clean({ item = BRASS, steps = { { kind = "melt" } } }))
    t.ok(not recipes.clean(recipes.new(BRASS)).is_ready, "no wait step yet")
    -- Without a retrieve after the last wait nothing would ever be counted.
    local no_retrieve = { item = BRASS, steps = { BRASS_RECIPE.steps[1], BRASS_RECIPE.steps[3] } }
    local half = assert(recipes.clean(no_retrieve))
    t.ok(not half.is_ready, "a wait without a retrieve after it is not ready")
    t.ok(recipes.not_ready_reason(half):find("retrieve"), recipes.not_ready_reason(half))
    local retrieve_first = { item = BRASS, steps = { BRASS_RECIPE.steps[4], BRASS_RECIPE.steps[1],
      BRASS_RECIPE.steps[3] } }
    t.ok(not assert(recipes.clean(retrieve_first)).is_ready, "the retrieve must follow the wait")
    t.eq(recipes.not_ready_reason(recipe), nil)
    local timeout = recipes.clean_step({ kind = "wait", item = BRASS, count = 1, at = "b",
      timeout = 1 }).timeout
    t.eq(timeout, recipes.MIN_TIMEOUT)
  end)

  t.it("a draft recipe comes from what the player did", function()
    local recipes = t.fresh_import()("logistics_recipes")
    local draft = assert(recipes.draft(BRASS, {
      supplies = { basin = { [COPPER] = 2, [ZINC] = 2 } },
      result = { block = "basin", count = 2, seconds = 4 },
    }))
    t.eq(draft.makes, 2)
    t.eq(#draft.steps, 4)
    t.eq(draft.steps[1].item, ZINC, "ingredients in id order")
    t.eq(draft.steps[3].kind, "wait")
    t.eq(draft.steps[3].timeout, 12, "three times as long as it took")
    t.eq(draft.steps[4].from, "basin")
    t.ok(not recipes.draft(BRASS, { supplies = {} }), "no result, nothing learned")
  end)

  -- A node with a basin that mixes copper and zinc into brass (or scrap) when ticked.
  local function new_world(store)
    local machines = { basin = {}, basin2 = {}, depot = {} }
    local node = {}
    function node.stored(item)
      return store[item] or 0
    end
    function node.supply(item, count, to)
      local moved = math.min(count, store[item] or 0)
      store[item] = (store[item] or 0) - moved
      machines[to][item] = (machines[to][item] or 0) + moved
      return { moved = moved }
    end
    function node.contents(handle)
      local items = {}
      for item, count in pairs(machines[handle]) do
        if count > 0 then
          items[item] = count
        end
      end
      return items
    end
    function node.retrieve(handle, _, keep)
      local left = {}
      for item, count in pairs(machines[handle]) do
        if keep and keep(item) then
          left[item] = count -- stays in the machine (a press)
        else
          store[item] = (store[item] or 0) + count
        end
      end
      machines[handle] = left
      return 0
    end
    function node.machines()
      return { "basin", "basin2", "depot" }
    end
    machines.recycler = {}
    function node.has_recycler()
      return node.recycler_on == true
    end
    function node.recycle(item, count, from)
      local source = from and machines[from] or store
      local moved = math.min(count, source[item] or 0)
      source[item] = (source[item] or 0) - moved
      machines.recycler[item] = (machines.recycler[item] or 0) + moved
      return moved
    end
    local world = { node = node, machines = machines, store = store, now = 0, result = BRASS }
    -- Both basins mix copper and zinc; the depot presses andesite and a nugget.
    function world.mix()
      for _, name in ipairs({ "basin", "basin2" }) do
        local basin = machines[name]
        if (basin[COPPER] or 0) >= 1 and (basin[ZINC] or 0) >= 1 then
          basin[COPPER], basin[ZINC] = basin[COPPER] - 1, basin[ZINC] - 1
          basin[world.result] = (basin[world.result] or 0) + 1
        end
      end
      local depot = machines.depot
      if (depot[ANDESITE] or 0) >= 1 and (depot[NUGGET] or 0) >= 1 then
        depot[ANDESITE], depot[NUGGET] = depot[ANDESITE] - 1, depot[NUGGET] - 1
        depot[ALLOY] = (depot[ALLOY] or 0) + 1
      end
    end
    return world
  end

  local function new_crafter(world, fetch, groups)
    local import = t.fresh_import()
    local crafter_module = import("logistics_crafter")
    local recipes = {}
    local crafter = crafter_module.new({
      node = world.node,
      recipes = recipes,
      groups = groups,
      save = function() return true end,
      fetch = fetch,
      clock = function() return world.now end,
    })
    assert(crafter.set_recipe(BRASS_RECIPE))
    return crafter, crafter_module
  end

  local function run(world, crafter, ticks)
    for _ = 1, ticks do
      crafter.tick()
      world.mix()
      world.now = world.now + 1
    end
  end

  t.it("a job supplies the machine, waits for the result and stores it", function()
    local world = new_world({ [COPPER] = 5, [ZINC] = 5 })
    local crafter = new_crafter(world)
    t.ok(crafter.start(BRASS, 3))
    t.eq(crafter.summary().jobs[1].state, "queued")
    run(world, crafter, 20)
    t.eq(world.store[BRASS], 3)
    t.eq(world.store[COPPER], 2)
    t.eq(#crafter.jobs, 0)
    t.eq(crafter.summary().jobs[1].state, "done", "listed among the finished jobs")
    t.eq(crafter.summary().recipes[1], BRASS)
  end)

  t.it("scrap empties the machine and the run starts again, up to the retries", function()
    local world = new_world({ [COPPER] = 9, [ZINC] = 9 })
    world.result = SCRAP
    local crafter = new_crafter(world)
    crafter.start(BRASS, 1)
    run(world, crafter, 30)
    local job = crafter.summary().jobs[1]
    t.eq(job.state, "failed")
    t.ok(job.note:find("scrap"), job.note)
    t.eq(world.store[SCRAP], 3, "three attempts (two retries), the scrap went to storage")
    t.eq(next(world.machines.basin), nil, "the basin was emptied")
  end)

  t.it("a machine that never finishes times out and is retried", function()
    local world = new_world({ [COPPER] = 9, [ZINC] = 9 })
    world.mix = function() end -- the mixer has no power
    local crafter = new_crafter(world)
    crafter.start(BRASS, 1)
    run(world, crafter, 13) -- two supplies, then 10 s without brass
    t.eq(crafter.jobs[1].runs[1].attempt, 1)
    t.ok(crafter.jobs[1].note:find("timed out"))
    t.eq(world.store[COPPER], 9, "the ingredients came back from the basin")
  end)

  t.it("a missing ingredient is fetched from other nodes once, straight into the machine",
    function()
      local world = new_world({ [COPPER] = 1 })
      local asked = {}
      local crafter = new_crafter(world, function(item, count, machine)
        asked[#asked + 1] = { item = item, count = count, machine = machine }
        world.machines[machine][item] = (world.machines[machine][item] or 0) + count
        return { moved = count }
      end)
      crafter.start(BRASS, 1)
      run(world, crafter, 10)
      t.eq(#asked, 1)
      t.eq(asked[1].item, ZINC)
      t.eq(asked[1].machine, "basin")
      t.eq(world.store[BRASS], 1)
    end)

  t.it("without the ingredient anywhere the job waits, then gives up", function()
    local world = new_world({ [COPPER] = 1 })
    local crafter, crafter_module = new_crafter(world)
    crafter.start(BRASS, 1)
    run(world, crafter, 5)
    t.eq(crafter.jobs[1].state, "waiting")
    t.ok(crafter.jobs[1].note:find(ZINC))
    run(world, crafter, crafter_module.INGREDIENT_WAIT + 2)
    t.eq(crafter.summary().jobs[1].state, "failed")
    t.eq(world.store[COPPER], 1, "the copper came back")
  end)

  t.it("teaching watches the machines while the player crafts once", function()
    local world = new_world({})
    local crafter = new_crafter(world)
    t.ok(crafter.teach_start("create:andesite_alloy"))
    world.machines.depot["minecraft:andesite"] = 1
    world.now = 1
    crafter.teach_poll()
    world.machines.depot["minecraft:andesite"] = 0
    world.machines.depot["minecraft:iron_nugget"] = 1
    crafter.teach_poll()
    world.now = 3
    world.machines.depot = { ["create:andesite_alloy"] = 1 }
    local recipe = assert(crafter.teach_finish())
    t.eq(recipe.item, "create:andesite_alloy")
    t.eq(#recipe.steps, 4, "two supplies, a wait and a retrieve")
    t.eq(recipe.steps[3].at, "depot")
    t.ok(crafter.recipe("create:andesite_alloy"), "saved")
  end)

  t.it("teaching a machine that finishes one item at a time learns the whole batch", function()
    local world = new_world({})
    local crafter = new_crafter(world)
    t.ok(crafter.teach_start(BRASS))
    world.machines.basin = { [COPPER] = 4, [ZINC] = 4 }
    crafter.teach_poll()
    for made = 1, 4 do
      world.now = made * 10
      world.machines.basin = { [COPPER] = 4 - made, [ZINC] = 4 - made, [BRASS] = made }
      crafter.teach_poll()
    end
    world.now = 60
    local seen = crafter.teach_poll()
    t.eq(seen.changed_at, 40, "quiet since the last brass")
    local recipe = assert(crafter.teach_finish())
    t.eq(recipe.makes, 4, "all four, not the first one")
    t.eq(recipe.steps[3].count, 4)
    t.eq(recipe.steps[3].timeout, 120, "three times until the last one")
  end)

  local GOLD, PRESS = "minecraft:gold_ingot", "ae2:logic_processor_press"
  local PRINTED = "ae2:printed_logic_processor"
  -- Two inscribers; only the first holds the logic press. A press and gold make a circuit.
  local function inscribers(world)
    world.machines.inscriber_1 = { [PRESS] = 1 }
    world.machines.inscriber_2 = {}
    return function()
      for _, name in ipairs({ "inscriber_1", "inscriber_2" }) do
        local box = world.machines[name]
        if (box[PRESS] or 0) > 0 and (box[GOLD] or 0) > 0 then
          box[GOLD], box[PRINTED] = box[GOLD] - 1, (box[PRINTED] or 0) + 1
        end
      end
    end
  end

  t.it("an item that stays in the machine picks the machine and is never taken out", function()
    local world = new_world({ [GOLD] = 10 })
    local press = inscribers(world)
    local crafter = new_crafter(world, nil,
      { inscribers = { { "inscriber_1" }, { "inscriber_2" } } })
    assert(crafter.set_recipe({ item = PRINTED, keeps = { PRESS }, steps = {
      { kind = "supply", item = GOLD, count = 1, to = "@inscribers" },
      { kind = "wait", item = PRINTED, count = 1, at = "@inscribers", timeout = 10 },
      { kind = "retrieve", from = "@inscribers" },
    } }))
    local needs = crafter.summary().needs[PRINTED]
    t.eq(needs[GOLD], 1)
    t.eq(needs[PRESS], nil, "the press is no ingredient: nothing reserves or brings it")
    t.eq(crafter.free()[PRINTED].runs, 1, "only the inscriber with the press")
    assert(crafter.start(PRINTED, 2))
    for _ = 1, 20 do
      crafter.tick()
      press()
      world.now = world.now + 1
    end
    t.eq(world.store[PRINTED], 2)
    t.eq(world.store[GOLD], 8)
    t.eq(world.machines.inscriber_1[PRESS], 1, "the press stayed in, also when emptied")
    t.eq(world.store[PRESS], nil)
    t.eq(next(world.machines.inscriber_2), nil, "the inscriber without a press got nothing")
  end)

  t.it("teaching notices an item that stays in the machine", function()
    local world = new_world({})
    local press = inscribers(world)
    world.node.machines = function() return { "inscriber_1" } end
    local crafter = new_crafter(world)
    assert(crafter.teach_start(PRINTED))
    world.machines.inscriber_1[GOLD] = 1 -- the player puts gold in; the press was there
    world.now = 1
    crafter.teach_poll()
    press()
    world.now = 5
    local recipe = assert(crafter.teach_finish())
    t.eq(recipe.keeps and recipe.keeps[1], PRESS, "the press never went down: it stays")
    t.eq(#recipe.steps, 3, "supply gold, wait, retrieve: no step brings the press")
    t.eq(recipe.steps[1].item, GOLD)
  end)

  local function logistics_ingredients(recipe)
    return t.fresh_import()("logistics_recipes").ingredients(recipe)
  end

  t.it("teaching a chain gives two recipes: the in-between item is made first", function()
    local SHEET = "create:brass_sheet"
    local world = new_world({})
    local crafter = new_crafter(world)
    assert(crafter.teach_start(SHEET))
    world.now = 1
    world.machines.basin = { [COPPER] = 1, [ZINC] = 1 }
    crafter.teach_poll()
    world.now = 3
    world.machines.basin = { [BRASS] = 1 } -- the mixer made brass
    crafter.teach_poll()
    world.now = 4
    world.machines.basin, world.machines.depot = {}, { [BRASS] = 1 } -- carried to the press
    crafter.teach_poll()
    world.now = 6
    world.machines.depot = { [SHEET] = 1 }
    local recipe, first_step = crafter.teach_finish()
    assert(recipe, first_step)
    t.ok(first_step, "a chain: two recipes")
    t.eq(first_step.item, BRASS, "the in-between item")
    t.eq(first_step.steps[1].to, "basin")
    t.eq(first_step.steps[#first_step.steps].from, "basin")
    t.eq(logistics_ingredients(first_step)[BRASS], nil, "brass is no ingredient of itself")
    t.eq(recipe.item, SHEET)
    t.eq(#recipe.steps, 3, "supply brass, wait for the sheet, retrieve")
    t.eq(recipe.steps[1].item, BRASS)
    t.eq(recipe.steps[1].to, "depot")
  end)

  -- Furnaces with real slots (1 input, 2 fuel, 3 output) that smelt one item per tick while
  -- they have fuel (one coal: 8 items).
  local function furnace_world(store)
    local furnaces = {}
    local node, retrieved = {}, {}
    local function furnace(handle)
      furnaces[handle] = furnaces[handle] or { {}, {}, {}, burn = 0 }
      return furnaces[handle]
    end
    function node.stored(item)
      return store[item] or 0
    end
    function node.supply(item, count, to, slot)
      local moved = math.min(count, store[item] or 0)
      store[item] = (store[item] or 0) - moved
      local box = furnace(to)[slot or 1]
      box[item] = (box[item] or 0) + moved
      return { moved = moved }
    end
    function node.contents(handle)
      local items = {}
      for slot = 1, 3 do
        for item, count in pairs(furnace(handle)[slot]) do
          if count > 0 then
            items[item] = (items[item] or 0) + count
          end
        end
      end
      return items
    end
    function node.retrieve(handle, slot)
      retrieved[#retrieved + 1] = { handle = handle, slot = slot }
      local moved = 0
      for each = 1, 3 do
        if not slot or slot == each then
          for item, count in pairs(furnace(handle)[each]) do
            store[item] = (store[item] or 0) + count
            moved = moved + count
          end
          furnace(handle)[each] = {}
        end
      end
      return moved
    end
    function node.machines()
      local list = {}
      for handle in pairs(furnaces) do
        list[#list + 1] = handle
      end
      return list
    end
    local world = { node = node, store = store, now = 0, retrieved = retrieved,
      furnaces = furnaces }
    function world.smelt(results)
      for _, f in pairs(furnaces) do
        for input, count in pairs(f[1]) do
          if count > 0 and results[input] then
            if f.burn == 0 and (f[2]["minecraft:coal"] or 0) > 0 then
              f[2]["minecraft:coal"] = f[2]["minecraft:coal"] - 1
              f.burn = 8
            end
            if f.burn > 0 then
              f[1][input], f.burn = count - 1, f.burn - 1
              f[3][results[input]] = (f[3][results[input]] or 0) + 1
            end
          end
        end
      end
    end
    return world
  end

  t.it("a group of furnaces makes the built-in recipes with no setup, output slot only", function()
    local RAW, INGOT, COAL = "minecraft:raw_iron", "minecraft:iron_ingot", "minecraft:coal"
    local world = furnace_world({ [RAW] = 20, [COAL] = 5 })
    local crafter = t.fresh_import()("logistics_crafter").new({
      node = world.node,
      recipes = {},
      groups = { furnaces = { { "minecraft:furnace_1" }, { "minecraft:furnace_2" },
        block = "minecraft:furnace" } },
      save = function() return true end,
      clock = function() return world.now end,
    })
    local recipe = crafter.recipe(INGOT)
    t.ok(recipe and recipe.from_known and recipe.is_ready, "furnaces smelt iron without a recipe")
    t.eq(crafter.summary().kinds[INGOT], "@smelt")
    t.eq(recipe.makes, 8, "a batch of 8: one coal smelts 8")
    t.eq(recipe.steps[#recipe.steps].slot, 3, "only the output slot is taken back")
    t.ok(crafter.recipe("minecraft:glass"), "a furnace smelts sand too")
    t.eq(crafter.free()[INGOT].runs, 2, "one run per free furnace")
    assert(crafter.start(INGOT, 16))
    for _ = 1, 40 do
      crafter.tick()
      world.smelt({ [RAW] = INGOT })
      world.now = world.now + 1
    end
    t.eq(world.store[INGOT], 16)
    t.eq(world.store[RAW], 4)
    t.eq(world.store[COAL], 3)
    t.eq(crafter.history[1].state, "done")
    local suggested = crafter.suggest(INGOT)
    t.eq(suggested[1].kind, "@smelt", "show me once suggests the furnaces for iron")
    t.eq(suggested[1].machines[1], "@furnaces")
    t.eq(#crafter.suggest("minecraft:diamond"), 0, "nothing here makes diamonds")
    local output_only = 0
    for _, call in ipairs(world.retrieved) do
      if call.slot == 3 then
        output_only = output_only + 1
      end
    end
    t.eq(output_only, 2, "each run took back only its output slot")
  end)

  t.it("blast furnaces and smokers know their own; the library and taught ones win", function()
    local import = t.fresh_import()
    local crafter = import("logistics_crafter").new({
      node = furnace_world({}).node,
      recipes = {},
      groups = {
        blasts = { { "minecraft:blast_furnace_1" }, block = "minecraft:blast_furnace" },
        smokers = { { "minecraft:smoker_1" } }, -- made by hand: the kind comes from the name
      },
      save = function() return true end,
      clock = function() return 0 end,
    })
    t.ok(crafter.recipe("minecraft:iron_ingot"), "a blast furnace smelts ores")
    t.eq(crafter.recipe("minecraft:glass"), nil, "but not sand")
    t.ok(crafter.recipe("minecraft:cooked_beef"), "a smoker cooks food")
    t.eq(crafter.summary().kinds["minecraft:cooked_beef"], "@smoke")
    crafter.set_library({ version = 2, recipes = {
      ["minecraft:iron_ingot"] = { item = "minecraft:iron_ingot", makes = 4, kind = "@blast",
        inputs = { ["minecraft:raw_iron"] = 4, ["minecraft:charcoal"] = 1 } },
    } })
    t.eq(crafter.recipe("minecraft:iron_ingot").makes, 4, "the library replaces a built-in one")
    assert(crafter.set_recipe({ item = "minecraft:iron_ingot", makes = 1, steps = {
      { kind = "supply", item = "minecraft:raw_iron", count = 1, to = "minecraft:blast_furnace_1" },
      { kind = "wait", item = "minecraft:iron_ingot", count = 1, at = "minecraft:blast_furnace_1" },
      { kind = "retrieve", from = "minecraft:blast_furnace_1" },
    } }))
    crafter.refresh_known()
    t.eq(crafter.recipe("minecraft:iron_ingot").makes, 1, "a taught recipe wins")
    assert(crafter.forget("minecraft:iron_ingot"))
    t.eq(crafter.recipe("minecraft:iron_ingot").makes, 4, "forgetting it brings the known one back")
  end)

  -- A hub with one crafting node whose report lists a brass recipe.
  local function crafting_hub(jobs)
    local import = t.fresh_import()
    import("roles").env.is_joined = function() return false end
    import("logistics_alarms").env.broadcast = function() end
    local hub_module = import("logistics_hub")
    local now = 0
    hub_module.env.clock = function() return now end
    local asked = {}
    local hub = hub_module.new({
      config = { watches = { [BRASS] = { label = "Brass", limit = 10, refill_to = 50,
        outputs = {} } } },
      save = function() return true end,
    })
    local proxy = {
      craft = function(item, count)
        asked[#asked + 1] = { item = item, count = count }
        return { item = item, count = count, state = "queued" }
      end,
    }
    hub.update("smeltery", {
      totals = {
        [BRASS] = { count = 4, label = "Brass" },
        [COPPER] = { count = 99, label = "Copper" },
        [ZINC] = { count = 99, label = "Zinc" },
      },
      blocks = {},
      poll_seconds = 1000, -- never stale while the test clock moves on
      crafting = { recipes = { BRASS }, jobs = jobs or {},
        needs = { [BRASS] = { [COPPER] = 1, [ZINC] = 1 } } },
    }, proxy)
    return hub, asked, function(seconds) now = now + seconds end, import
  end

  t.it("keep stocked: a low item with a recipe is crafted up to its refill target", function()
    local hub, asked, advance = crafting_hub()
    t.eq(#asked, 1)
    t.eq(asked[1].count, 46, "50 - 4")
    hub.check_levels()
    t.eq(#asked, 1, "not asked again right away")
    advance(61)
    hub.check_levels()
    t.eq(#asked, 2, "asked again when no job showed up")
  end)

  t.it("no second craft while the node reports an open job", function()
    local _, asked = crafting_hub({ { item = BRASS, count = 46, made = 3, state = "running" } })
    t.eq(#asked, 0)
  end)

  t.it("players start crafts and see jobs through the hub", function()
    local hub, asked, _, import = crafting_hub({ { item = BRASS, count = 46, made = 3,
      state = "running" } })
    local handlers = import("logistics_handlers").new(hub)
    local ctx = { local_admin = true }
    local result = assert(handlers.craft(ctx, { item = "brass", count = 5 }))
    t.eq(result.node, "smeltery")
    t.eq(asked[#asked].count, 5)
    t.eq(handlers.recipes(ctx, {})[1].node, "smeltery")
    t.eq(handlers.jobs(ctx, {})[1].made, 3)
    t.eq(handlers.catalog(ctx, {})[1].can_craft, true)
    t.ok(not handlers.craft(ctx, { item = "diamond", count = 1 }))
  end)

  t.it("keep stocked waits for ingredients and backs off after a failed job", function()
    local hub, asked, advance = crafting_hub({ { item = BRASS, count = 46, made = 0,
      state = "failed", note = "missing zinc" } })
    t.eq(#asked, 1, "a failed job does not stop the first ask")
    advance(61)
    hub.check_levels()
    t.eq(#asked, 1, "after a failure it waits longer than a minute")
    advance(300)
    hub.check_levels()
    t.eq(#asked, 2)
    -- The node's next report has no zinc left.
    local report = hub.nodes.smeltery.report
    report.totals[ZINC] = { count = 0, label = "Zinc" }
    advance(301)
    hub.update("smeltery", report, hub.nodes.smeltery.proxy)
    hub.check_levels()
    t.eq(#asked, 2, "no zinc anywhere: not asked")
  end)

  t.it("a node's crafting never takes ingredients from a private node", function()
    local import = t.fresh_import()
    local roles = import("roles")
    roles.env.is_joined = function() return true end
    roles.env.group_get = function(name)
      if name == "logistics-node-vault" then
        return { name = name }
      end
      return nil, "no such group"
    end
    import("logistics_alarms").env.broadcast = function() end
    local carried = {}
    local hub = import("logistics_hub").new({
      config = {},
      save = function() return true end,
      transfer = function(from, _, _, count)
        carried[#carried + 1] = from.name
        return { moved = count }
      end,
    })
    local function node(name, zinc)
      hub.update(name, { totals = { [ZINC] = { count = zinc, label = "Zinc" } }, blocks = {} },
        {})
    end
    node("vault", 50)
    node("shared", 5)
    node("smeltery", 0)
    local handlers = import("logistics_handlers").new(hub)
    t.ok(handlers.supply({ sender = 4, local_admin = true },
      { node = "smeltery", item = ZINC, count = 1, target = "basin" }))
    t.eq(carried[1], "shared", "the vault has more, but it is private")
  end)

  t.it("jobs on different machines run side by side", function()
    local world = new_world({ [COPPER] = 5, [ZINC] = 5, [ANDESITE] = 5, [NUGGET] = 5 })
    local crafter = new_crafter(world)
    assert(crafter.set_recipe(ALLOY_RECIPE))
    crafter.start(BRASS, 1)
    crafter.start(ALLOY, 1)
    run(world, crafter, 5)
    t.eq(world.store[BRASS], 1)
    t.eq(world.store[ALLOY], 1, "the depot did not wait for the basin")
  end)

  t.it("two recipes for the same machine take turns", function()
    local world = new_world({ [COPPER] = 5, [ZINC] = 5 })
    local crafter = new_crafter(world)
    local other = {}
    for key, value in pairs(BRASS_RECIPE) do
      other[key] = value
    end
    other.item = "create:other_ingot"
    assert(crafter.set_recipe(other))
    crafter.start(BRASS, 1)
    crafter.start("create:other_ingot", 1)
    crafter.tick()
    t.eq(crafter.jobs[2].state, "queued", "the basin is busy")
    t.eq(#crafter.jobs[2].runs, 0)
  end)

  t.it("a machine group runs several batches at once", function()
    local world = new_world({ [COPPER] = 5, [ZINC] = 5 })
    local crafter = new_crafter(world, nil, { mixers = { { "basin" }, { "basin2" } } })
    local grouped = { item = BRASS, retries = 2, steps = {
      { kind = "supply", item = COPPER, count = 1, to = "@mixers" },
      { kind = "supply", item = ZINC, count = 1, to = "@mixers" },
      { kind = "wait", item = BRASS, count = 1, at = "@mixers", timeout = 10 },
      { kind = "retrieve", from = "@mixers" },
    } }
    assert(crafter.set_recipe(grouped))
    crafter.start(BRASS, 2)
    crafter.tick()
    t.eq(#crafter.jobs[1].runs, 2, "one run per free station")
    run(world, crafter, 5)
    t.eq(world.store[BRASS], 2, "both batches done in the time of one")
  end)

  t.it("CraftNet: free runs are free stations; units show how busy they are", function()
    local world = new_world({ [COPPER] = 5, [ZINC] = 5 })
    local crafter = new_crafter(world, nil, { mixers = { { "basin" }, { "basin2" } } })
    assert(crafter.set_recipe({ item = BRASS, retries = 2, steps = {
      { kind = "supply", item = COPPER, count = 1, to = "@mixers" },
      { kind = "wait", item = BRASS, count = 1, at = "@mixers", timeout = 10 },
      { kind = "retrieve", from = "@mixers" },
    } }))
    t.eq(crafter.free()[BRASS].runs, 2, "two free stations")
    t.eq(crafter.free()[BRASS].makes, 1)
    t.eq(crafter.units()["@mixers"].slots, 2)
    crafter.start(BRASS, 1, "7.1")
    crafter.tick()
    t.eq(crafter.units()["@mixers"].busy, 1)
    t.eq(crafter.free()[BRASS].runs, 1, "one station is taken")
    crafter.start(BRASS, 1, "8.1")
    t.eq(#crafter.jobs, 2, "two tags, two jobs")
    local summary = crafter.summary()
    t.eq(summary.claims, true, "this crafter asks for work itself")
    t.eq(summary.jobs[1].tag, "7.1")
    assert(crafter.cancel(BRASS, "8.1"))
    t.eq(#crafter.jobs, 1)
    t.eq(crafter.jobs[1].tag, "7.1", "cancelling one tag leaves the other")
  end)

  t.it("leftovers are cleared before a run, and a run counts what came out", function()
    local world = new_world({ [COPPER] = 5, [ZINC] = 5 })
    world.machines.basin[BRASS] = 7 -- left behind by a restart
    local crafter = new_crafter(world)
    crafter.start(BRASS, 1)
    run(world, crafter, 6)
    t.eq(world.store[BRASS], 8, "the leftovers went to storage first")
    t.eq(crafter.summary().jobs[1].made, 1, "only the new ingot counts")
  end)

  t.it("forgotten teaching ends by itself, so jobs go on", function()
    local world = new_world({ [COPPER] = 5, [ZINC] = 5 })
    local crafter, crafter_module = new_crafter(world)
    crafter.teach_start(BRASS)
    crafter.start(BRASS, 1)
    world.now = crafter_module.TEACH_SECONDS + 1
    crafter.tick()
    t.eq(crafter.teaching, nil)
    run(world, crafter, 6)
    t.eq(world.store[BRASS], 1)
  end)

  t.it("taught recipes keep the order the player supplied things in", function()
    local recipes = t.fresh_import()("logistics_recipes")
    local draft = assert(recipes.draft("minecraft:iron_ingot", {
      supplies = { furnace = { ["minecraft:raw_iron"] = 1, ["minecraft:coal"] = 1 } },
      order = { { block = "furnace", item = "minecraft:raw_iron" },
        { block = "furnace", item = "minecraft:coal" } },
      result = { block = "furnace", count = 1, seconds = 10 },
    }))
    t.eq(draft.steps[1].item, "minecraft:raw_iron", "input before fuel")
    local step = recipes.clean_step({ kind = "supply", item = "minecraft:coal", count = 1,
      to = "furnace", slot = 2 })
    t.eq(step.slot, 2, "a step can name the slot")
  end)

  t.it("scrap goes to the recycler instead of storage, also old scrap", function()
    local world = new_world({ [COPPER] = 9, [ZINC] = 9, [SCRAP] = 4 })
    world.node.recycler_on = true
    world.result = SCRAP
    local crafter = new_crafter(world)
    crafter.start(BRASS, 1)
    run(world, crafter, 30)
    t.eq(world.machines.recycler[SCRAP], 7, "3 failed attempts plus the 4 from before")
    t.eq(world.store[SCRAP], 0, "nothing left in storage")
  end)

  t.it("group references may name their node: @craft-a/mixers:2", function()
    local crafter_module = t.fresh_import()("logistics_crafter")
    local group, position, node = crafter_module.group_ref("@craft-a/mixers:2")
    t.eq(group, "mixers")
    t.eq(position, 2)
    t.eq(node, "craft-a")
    group, position, node = crafter_module.group_ref("@mixers")
    t.eq(group, "mixers")
    t.eq(position, 1)
    t.eq(node, nil)
    t.eq(crafter_module.group_ref("chest_3"), nil, "a plain block")
    t.eq(crafter_module.group_ref("craft-a/mixers"), nil, "needs the @")
  end)

  t.it("persisted tables load a default and save atomically", function()
    local import = t.fresh_import()
    local logistics = import("logistics")
    local path = "/sandbox/persisted-test"
    if fs.exists(path) then
      fs.delete(path)
    end
    local store = logistics.persisted(path, { fresh = true })
    t.eq(store.state.fresh, true, "missing file: the default")
    assert(store.save({ count = 3 }))
    t.eq(store.state.count, 3)
    t.eq(logistics.persisted(path, {}).state.count, 3, "read back")
    t.eq(logistics.persisted("/sandbox/none-here").state, nil, "no default: nil")
  end)
  t.it("the machine scan groups the same machines and keeps what was set by hand", function()
    local scan = t.fresh_import()("logistics_scan")
    t.eq(scan.group_name("minecraft:furnace"), "furnaces")
    t.eq(scan.group_name("thermal:machine_pulverizer"), "pulverizers")
    t.eq(scan.group_name("create:basin"), "basins")
    t.eq(scan.group_name("mod:press"), "presses")
    t.eq(scan.block_id("minecraft:furnace_12"), "minecraft:furnace", "from the name")
    local rows = {
      { handle = "minecraft:furnace_0", role = "ignore", block = "minecraft:furnace" },
      { handle = "minecraft:furnace_1", role = "ignore", block = "minecraft:furnace" },
      { handle = "minecraft:furnace_2", role = "ignore", block = "minecraft:furnace",
        is_configured = true },
      { handle = "create:basin_0", role = "machine", block = "create:basin" },
      { handle = "minecraft:chest_0", role = "storage", block = "minecraft:chest" },
      { handle = "computercraft:turtle_0", role = "ignore", block = "computercraft:turtle" },
    }
    local groups = { basins = { { "mod:other_0" } } }
    local proposals = scan.propose(rows, groups)
    t.eq(#proposals, 2)
    t.eq(proposals[1].group, "basins-2", "a group name in use gets a number")
    t.eq(proposals[2].group, "furnaces")
    t.eq(#proposals[2].handles, 2, "a block someone set to ignore stays ignored")
    t.eq(proposals[2].layout.fuel, 2, "furnace slots are known")

    local set, saved = {}, {}
    local node = { set_storage = function(change)
      set[change.storage] = change.role
      return { storage = change.storage }
    end }
    local crafter = { groups = {}, set_group = function(name, stations)
      saved[name] = stations
      return true
    end }
    t.eq(assert(scan.apply(proposals[2], crafter, node)), 2)
    t.eq(set["minecraft:furnace_0"], "machine")
    t.eq(saved.furnaces[2][1], "minecraft:furnace_1", "one station per furnace")
    t.eq(saved.furnaces.block, "minecraft:furnace")

    -- Run again after placing another furnace: it joins the group.
    crafter.groups = saved
    rows[#rows + 1] = { handle = "minecraft:furnace_3", role = "ignore",
      block = "minecraft:furnace" }
    rows[1].role, rows[2].role = "machine", "machine"
    local again = scan.propose(rows, crafter.groups)
    local furnaces = again[#again]
    t.eq(furnaces.group, "furnaces")
    t.eq(furnaces.is_new, false)
    t.eq(#furnaces.handles, 1, "only the new furnace")
  end)

  t.it("taught furnace recipes put fuel in the fuel slot", function()
    local scan = t.fresh_import()("logistics_scan")
    local recipe = { steps = {
      { kind = "supply", item = "minecraft:raw_iron", count = 8, to = "minecraft:furnace_0" },
      { kind = "supply", item = "minecraft:coal", count = 1, to = "minecraft:furnace_0" },
      { kind = "supply", item = "minecraft:sand", count = 1, to = "create:basin_0" },
      { kind = "supply", item = "minecraft:coal", count = 1, to = "minecraft:furnace_0",
        slot = 1 },
    } }
    scan.fill_slots(recipe, {})
    t.eq(recipe.steps[1].slot, 1, "ingredients into the input slot")
    t.eq(recipe.steps[2].slot, 2, "coal into the fuel slot")
    t.eq(recipe.steps[3].slot, nil, "an unknown machine keeps no slot")
    t.eq(recipe.steps[4].slot, 1, "a slot set by hand stays")
  end)
end

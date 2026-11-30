-- Cells (logistics_cells): machines behind an inbox and an outbox, learned size, oldest
-- first credit, kit cells, stalls, producers, recipe families; and the crafter running them.
return function(t)
  local RAW, INGOT = "minecraft:raw_iron", "minecraft:iron_ingot"
  local SAND, DYE = "minecraft:sand", "minecraft:red_dye"
  local CONCRETE = "minecraft:red_concrete_powder"

  -- A node with storage, an inbox and an outbox. `machines` turn one input set per tick
  -- into output (each machine one run per tick); `recipe_of` says what a set makes.
  local function new_node(store, machines)
    local world = { store = store, inbox = {}, outbox = {}, now = 0, machines = machines or 1,
      fetched = {}, broken = false }
    local node = {}
    function node.stored(item)
      return world.store[item] or 0
    end
    function node.supply(item, count, block)
      local moved = math.min(count, world.store[item] or 0)
      world.store[item] = (world.store[item] or 0) - moved
      local box = block == "out" and world.outbox or world.inbox
      box[item] = (box[item] or 0) + moved
      return { moved = moved }
    end
    function node.contents(block)
      local box = block == "out" and world.outbox or world.inbox
      local copy = {}
      for item, count in pairs(box) do
        if count > 0 then
          copy[item] = count
        end
      end
      return copy
    end
    function node.retrieve(block)
      local box = block == "out" and world.outbox or world.inbox
      local moved = 0
      for item, count in pairs(box) do
        world.store[item] = (world.store[item] or 0) + count
        moved = moved + count
      end
      if block == "out" then
        world.outbox = {}
      else
        world.inbox = {}
      end
      return moved
    end
    world.node = node
    -- The machines: raw iron -> ingot; 4 sand + 1 red dye -> 8 red concrete powder.
    function world.work()
      if world.broken then
        return
      end
      for _ = 1, world.machines do
        if (world.inbox[RAW] or 0) >= 1 then
          world.inbox[RAW] = world.inbox[RAW] - 1
          world.outbox[INGOT] = (world.outbox[INGOT] or 0) + 1
        elseif (world.inbox[SAND] or 0) >= 4 and (world.inbox[DYE] or 0) >= 1 then
          world.inbox[SAND], world.inbox[DYE] = world.inbox[SAND] - 4, world.inbox[DYE] - 1
          world.outbox[CONCRETE] = (world.outbox[CONCRETE] or 0) + 8
        end
      end
    end
    return world
  end

  local function new_cells(world, fetch)
    local cells_module = t.fresh_import()("logistics_cells")
    local finished = {}
    local cells = cells_module.new({
      node = world.node,
      fetch = fetch,
      clock = function() return world.now end,
      finish = function(job, state, why)
        job.state, job.why = state, why
        finished[#finished + 1] = job
      end,
    })
    return cells, cells_module, finished
  end

  local SMELT = { inbox = "in", outbox = "out", mode = "bulk" }
  local RECIPES = {
    [INGOT] = { item = INGOT, makes = 1, cell = "smelt", inputs = { [RAW] = 1 } },
    [CONCRETE] = { item = CONCRETE, makes = 8, cell = "mix", inputs = { [SAND] = 4, [DYE] = 1 } },
  }

  local function job(item, count)
    return { item = item, count = count, made = 0, state = "queued" }
  end

  t.it("cell definitions are checked", function()
    local cells_module = t.fresh_import()("logistics_cells")
    t.ok(cells_module.clean("smelt-1", { inbox = "chest_1", outbox = "chest_2" }))
    t.eq(cells_module.clean("smelt-1", { inbox = "a", outbox = "b" }).mode, "bulk")
    t.ok(not cells_module.clean("bad name", { inbox = "a", outbox = "b" }))
    t.ok(not cells_module.clean("x", { outbox = "b" }), "a cell needs an inbox")
    t.ok(cells_module.clean("gen", { producer = true, outbox = "b" }), "a producer does not")
    t.ok(not cells_module.clean("x", { inbox = "a", outbox = "a" }))
    t.ok(not cells_module.clean("x", { inbox = "a", outbox = "b", mode = "fast" }))
    t.ok(not cells_module.clean("gen", { producer = true, outbox = "b",
      switch = { side = "up" } }))
    t.eq(cells_module.clean("gen", { producer = true, outbox = "b",
      switch = { relay = "redstone_relay_0", side = "top" } }).switch.relay, "redstone_relay_0")
    local line = assert(cells_module.clean("line", { feeds = { [RAW] = "c1", [SAND] = "c2" },
      outbox = "c3" }), "feed chests instead of an inbox")
    t.eq(table.concat(cells_module.feed_chests(line), ","), "c1,c2")
    t.ok(not cells_module.clean("x", { feeds = { [RAW] = "c3" }, outbox = "c3" }),
      "a feed chest is not the outbox")
  end)

  -- A chest per name, items by count; nothing moves on by itself.
  local function chest_node(store, chests)
    local node = {}
    function node.stored(item)
      return store[item] or 0
    end
    function node.supply(item, count, chest)
      local moved = math.min(count, store[item] or 0)
      store[item] = (store[item] or 0) - moved
      chests[chest] = chests[chest] or {}
      chests[chest][item] = (chests[chest][item] or 0) + moved
      return { moved = moved }
    end
    function node.contents(chest)
      local copy = {}
      for item, count in pairs(chests[chest] or {}) do
        if count > 0 then
          copy[item] = count
        end
      end
      return copy
    end
    function node.retrieve(chest)
      for item, count in pairs(chests[chest] or {}) do
        store[item] = (store[item] or 0) + count
      end
      chests[chest] = {}
      return 0
    end
    return node
  end

  t.it("a cell with feed chests puts each part into its own chest", function()
    local store, chests = { [SAND] = 8, [DYE] = 2 }, {}
    local crafter = t.fresh_import()("logistics_crafter").new({
      node = chest_node(store, chests), recipes = {}, cells = {},
      save = function() return true end, clock = function() return 0 end,
    })
    assert(crafter.set_cell("line", { feeds = { [SAND] = "belt", [DYE] = "deployer" },
      outbox = "end", mode = "kit" }))
    assert(crafter.set_recipe({ item = CONCRETE, makes = 8, cell = "line",
      inputs = { [SAND] = 4, [DYE] = 1 } }))
    assert(crafter.start(CONCRETE, 8))
    crafter.tick()
    t.eq(chests.belt[SAND], 4, "the sand onto the belt")
    t.eq(chests.deployer[DYE], 1, "the dye to its deployer")
  end)

  t.it("setting up a place finds its chests: no names typed, nothing sorted into them", function()
    local store, chests = { [RAW] = 10 }, { chest_1 = {} }
    local node = chest_node(store, chests)
    local blocks = { "chest_1" }
    local roles, new_role, now = {}, nil, 0
    function node.list_storages()
      local rows = {}
      for _, handle in ipairs(blocks) do
        rows[#rows + 1] = { handle = handle }
      end
      return rows
    end
    function node.set_storage(change)
      roles[change.storage] = change.role
      return { storage = change.storage }
    end
    function node.set_new_role(role)
      new_role = role
    end
    local crafter = t.fresh_import()("logistics_crafter").new({
      node = node, recipes = {}, cells = {},
      save = function() return true end, clock = function() return now end,
    })
    assert(crafter.place_start("water", "@water"))
    t.eq(new_role, "ignore", "new chests are held back while it is set up")
    t.ok(not crafter.place_next(), "no new chests yet")
    blocks[#blocks + 1], blocks[#blocks + 2] = "chest_21", "chest_22"
    t.eq(crafter.place_next().phase, "feed")
    chests.chest_21 = { ["minecraft:cobblestone"] = 4 } -- the player's marker
    now = 1
    crafter.place_poll()
    chests.chest_21, chests.chest_22 = {}, { ["minecraft:cobblestone"] = 4 } -- through the water
    now = 5
    local seen = crafter.place_poll()
    t.eq(seen.feeds.chest_21, "minecraft:cobblestone")
    t.eq(seen.returns, "chest_22", "the marker turned up there")
    t.eq(seen.travel, 4)
    t.eq(crafter.place_next().phase, "ready")
    local def = assert(crafter.place_finish())
    t.eq(def.inbox, "chest_21")
    t.eq(def.outbox, "chest_22")
    t.eq(def.kind, "@water")
    t.eq(roles.chest_21, "machine")
    t.eq(roles.chest_22, "machine")
    t.eq(new_role, nil, "new chests get their usual role again")
    t.ok(crafter.cells.water)

    -- A belt line: one part into each feed chest; the one new chest left gets the results.
    assert(crafter.place_start("line"))
    for _, handle in ipairs({ "c31", "c32", "c33" }) do
      blocks[#blocks + 1] = handle -- built after the start: new
    end
    crafter.place_next()
    chests.c31 = { [SAND] = 2 }
    chests.c32 = { [DYE] = 2 }
    crafter.place_poll()
    t.eq(crafter.place_next().returns, "c33", "the only new chest left")
    local line = assert(crafter.place_finish())
    t.eq(line.feeds[SAND], "c31")
    t.eq(line.feeds[DYE], "c32")
    t.eq(line.mode, "kit", "one set at a time")
    t.eq(store[SAND], 2, "the markers went back to storage")
  end)

  t.it("recipe families: one colour taught, the others made by swapping the colour", function()
    local cells_module = t.fresh_import()("logistics_cells")
    local recipe = RECIPES[CONCRETE]
    t.eq(cells_module.colour_of(recipe), "red")
    local blue = cells_module.recolour(recipe, "red", "light_blue")
    t.eq(blue.item, "minecraft:light_blue_concrete_powder")
    t.eq(blue.inputs["minecraft:light_blue_dye"], 1)
    t.eq(blue.inputs[SAND], 4, "items without the colour stay")
    t.eq(cells_module.colour_of({ item = "minecraft:light_blue_wool",
      inputs = { ["minecraft:light_blue_dye"] = 1 } }), "light_blue", "not just blue")
    t.eq(cells_module.colour_of(RECIPES[INGOT]), nil)
  end)

  t.it("a bulk cell grows while it keeps up and credits output oldest first", function()
    local world = new_node({ [RAW] = 20 }, 3)
    local cells, _, finished = new_cells(world)
    local first, second = job(INGOT, 4), job(INGOT, 2)
    local jobs = { first, second }
    t.eq(cells.free("smelt", SMELT, INGOT, jobs, RECIPES), 0, "its jobs fill the one slot")
    for _ = 1, 12 do
      -- Like the crafter: a finished job leaves the list.
      local open = {}
      for _, each in ipairs(jobs) do
        if each.state ~= "done" and each.state ~= "failed" then
          open[#open + 1] = each
        end
      end
      cells.tick("smelt", SMELT, open, RECIPES)
      world.work()
      world.now = world.now + 1
    end
    t.eq(first.made, 4)
    t.eq(second.made, 2)
    t.eq(#finished, 2)
    t.eq(finished[1], first, "the older job finished first")
    t.ok(cells.unit("smelt", SMELT).slots >= 2, "learned that more than one run fits")
    t.eq(world.store[INGOT], 6, "the output went into storage")
  end)

  t.it("output is counted only once it really left the outbox", function()
    local world = new_node({ [RAW] = 5 })
    local cells = new_cells(world)
    local retrieve = world.node.retrieve
    local stuck = true
    world.node.retrieve = function(block)
      if stuck and block == "out" then
        return nil, "no controller to send results home to"
      end
      return retrieve(block)
    end
    local smelting = job(INGOT, 1)
    cells.tick("smelt", SMELT, { smelting }, RECIPES)
    world.work()
    cells.tick("smelt", SMELT, { smelting }, RECIPES)
    t.eq(smelting.made, 0, "still in the outbox: not counted")
    stuck = false
    cells.tick("smelt", SMELT, { smelting }, RECIPES)
    t.eq(smelting.made, 1, "counted once, when it left")
  end)

  t.it("a kit cell takes one recipe at a time, each run as a whole set", function()
    local world = new_node({ [RAW] = 5, [SAND] = 8, [DYE] = 2 })
    local cells = new_cells(world)
    local kit = { inbox = "in", outbox = "out", mode = "kit" }
    local powder, ingots = job(CONCRETE, 8), job(INGOT, 1)
    cells.tick("mix", kit, { powder, ingots }, RECIPES)
    t.eq(world.inbox[SAND], 4, "one whole set")
    t.eq(world.inbox[DYE], 1)
    t.eq(world.inbox[RAW], nil, "the other recipe waits")
    t.eq(cells.free("mix", kit, INGOT, { powder, ingots }, RECIPES), 0)
  end)

  t.it("a cell that gives nothing stalls; after three stalls its runs fail", function()
    local world = new_node({ [RAW] = 5 })
    world.broken = true
    local cells, cells_module, finished = new_cells(world)
    local stuck = job(INGOT, 2)
    local recipes = { [INGOT] = { item = INGOT, makes = 1, cell = "smelt",
      inputs = { [RAW] = 1 }, timeout = 5 } }
    for _ = 1, 40 do
      cells.tick("smelt", SMELT, #finished == 0 and { stuck } or {}, recipes)
      world.now = world.now + 1
    end
    t.eq(#finished, 1)
    t.eq(stuck.state, "failed")
    t.ok(stuck.why:find("nothing came out"), stuck.why)
    t.eq(next(world.inbox), nil, "the inbox was emptied into storage")
    t.eq(cells.unit("smelt", SMELT).slots, 1)
    t.ok(cells_module.STALLS == 3)
  end)

  t.it("a set the node lacks is fetched from other nodes and topped up over rounds",
    function()
      local world = new_node({ [SAND] = 4 })
      local asked = {}
      local cells = new_cells(world, function(item, count, block)
        asked[#asked + 1] = { item = item, count = count, block = block }
        if #asked == 1 then
          return { moved = 0 } -- not yet
        end
        world.inbox[item] = (world.inbox[item] or 0) + count
        return { moved = count }
      end)
      local kit = { inbox = "in", outbox = "out", mode = "kit" }
      local powder = job(CONCRETE, 8)
      cells.tick("mix", kit, { powder }, RECIPES)
      t.eq(powder.state, "waiting")
      t.ok(powder.note:find("red_dye"), powder.note)
      t.eq(world.inbox[SAND], 4, "the sand already went in")
      cells.tick("mix", kit, { powder }, RECIPES)
      t.eq(#asked, 1, "not asked again at once")
      world.now = world.now + 10
      cells.tick("mix", kit, { powder }, RECIPES)
      t.eq(asked[2].item, DYE)
      t.eq(asked[2].block, "in", "straight into the inbox")
      t.eq(world.inbox[SAND], 4, "not fed twice")
      t.eq(powder.state, "running")
    end)

  t.it("a producer is switched on while something is wanted, off once it is made", function()
    local world = new_node({})
    local cells, cells_module = new_cells(world)
    local switched = {}
    cells_module.env.set_output = function(switch, on)
      switched[#switched + 1] = { side = switch.side, on = on }
    end
    local gen = { producer = true, outbox = "out", switch = { side = "back" } }
    local cobble = job("minecraft:cobblestone", 10)
    local recipes = { ["minecraft:cobblestone"] = { item = "minecraft:cobblestone", makes = 64,
      cell = "gen", inputs = {} } }
    cells.tick("gen", gen, { cobble }, recipes)
    t.eq(switched[1].on, true)
    t.eq(switched[1].side, "back")
    world.outbox["minecraft:cobblestone"] = 12
    cells.tick("gen", gen, { cobble }, recipes)
    t.eq(cobble.made, 10)
    cells.tick("gen", gen, {}, recipes)
    t.eq(switched[#switched].on, false, "off once nothing is wanted")
    t.eq(cells.free("gen", gen, "minecraft:cobblestone", {}, recipes), 1)
  end)

  t.it("the crafter runs cell recipes, offers their free runs and reports the cell", function()
    local world = new_node({ [RAW] = 10 }, 2)
    local import = t.fresh_import()
    local crafter = import("logistics_crafter").new({
      node = world.node,
      recipes = {},
      cells = {},
      save = function() return true end,
      clock = function() return world.now end,
    })
    assert(crafter.set_cell("smelt", { kind = "@smelt", inbox = "in", outbox = "out" }))
    assert(crafter.set_recipe({ item = INGOT, cell = "smelt", inputs = { [RAW] = 1 } }))
    t.eq(crafter.free()[INGOT].runs, 1, "one slot until it learns more")
    t.eq(crafter.units().smelt.slots, 1)
    t.eq(crafter.summary().needs[INGOT][RAW], 1)
    assert(crafter.start(INGOT, 3, "5.1"))
    for _ = 1, 10 do
      crafter.tick()
      world.work()
      world.now = world.now + 1
    end
    t.eq(#crafter.jobs, 0)
    t.eq(crafter.history[1].state, "done")
    t.eq(crafter.history[1].made, 3)
    t.eq(crafter.history[1].tag, "5.1")
    t.ok(crafter.summary().load > 0, "how much of its rounds crafting used")
    t.ok(not crafter.set_cell("bad name", { inbox = "a", outbox = "b" }))
    assert(crafter.set_cell("smelt", nil))
    t.eq(crafter.cells.smelt, nil)
  end)

  t.it("teaching a cell pauses it and waits until a slow cell is done", function()
    local world = new_node({ [RAW] = 10 })
    local crafter = t.fresh_import()("logistics_crafter").new({
      node = world.node,
      recipes = {},
      cells = {},
      save = function() return true end,
      clock = function() return world.now end,
    })
    assert(crafter.set_cell("smelt", { kind = "@smelt", inbox = "in", outbox = "out" }))
    assert(crafter.set_recipe({ item = INGOT, cell = "smelt", inputs = { [RAW] = 1 } }))
    t.ok(crafter.cell_teach_start("smelt"))
    t.eq(crafter.free()[INGOT], nil, "nothing offered while it is taught")
    world.inbox[RAW] = 4 -- the player's set
    crafter.cell_teach_poll()
    -- One ingot every 10 s; the crafter's rounds go on meanwhile.
    for _ = 1, 4 do
      for _ = 1, 10 do
        world.now = world.now + 1
        crafter.tick()
      end
      world.work()
      t.ok(not crafter.cell_teach_poll().is_done, "not done while ingots keep coming")
    end
    t.eq(world.outbox[INGOT], 4, "the runner left the outbox alone")
    world.now = world.now + 19
    t.ok(not crafter.cell_teach_poll().is_done, "twice the gap between ingots is not over")
    world.now = world.now + 2
    t.ok(crafter.cell_teach_poll().is_done)
    local recipe = assert(crafter.cell_teach_finish())
    t.eq(recipe.item, INGOT)
    t.eq(recipe.makes, 4, "the whole set, not the first ingot")
    t.eq(recipe.inputs[RAW], 4)
    t.eq(recipe.cell, "smelt")
    t.eq(world.outbox[INGOT], nil, "the outbox went into storage")
    t.ok(crafter.free()[INGOT], "offered again afterwards")
    t.ok(not crafter.cell_teach_start("nope"))
  end)

  t.it("library recipes become recipes of a cell of their kind; taught ones win", function()
    local world = new_node({ [RAW] = 10 })
    local crafter = t.fresh_import()("logistics_crafter").new({
      node = world.node,
      recipes = {},
      cells = {},
      save = function() return true end,
      clock = function() return world.now end,
    })
    assert(crafter.set_cell("smelt-b", { kind = "@smelt", inbox = "in", outbox = "out" }))
    assert(crafter.set_cell("smelt-a", { kind = "@smelt", inbox = "in2", outbox = "out2" }))
    crafter.set_library({ version = 4, recipes = {
      [INGOT] = { item = INGOT, makes = 1, kind = "@smelt", inputs = { [RAW] = 1 } },
      [CONCRETE] = { item = CONCRETE, makes = 8, kind = "@mix", inputs = { [SAND] = 4 } },
    } })
    t.eq(crafter.library_version, 4)
    local recipe = crafter.recipe(INGOT)
    t.ok(recipe and recipe.from_library, "derived from the library")
    t.eq(recipe.cell, "smelt-a", "the first cell of that kind by name")
    t.eq(crafter.recipe(CONCRETE), nil, "no @mix cell here")
    t.eq(crafter.summary().kinds[INGOT], "@smelt")
    assert(crafter.set_recipe({ item = INGOT, cell = "smelt-b", inputs = { [RAW] = 2 } }))
    crafter.set_library({ version = 5, recipes = {
      [INGOT] = { item = INGOT, makes = 1, kind = "@smelt", inputs = { [RAW] = 1 } } } })
    t.eq(crafter.recipe(INGOT).cell, "smelt-b", "the recipe taught here wins")
    t.eq(crafter.recipe(INGOT).inputs[RAW], 2)
  end)
end

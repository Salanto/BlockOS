-- A storage room: counting, storing inputs, fetching, sorting.
return function(t)
  local IRON, COAL = "minecraft:iron_ingot", "minecraft:coal"

  local function new_room(import, chests, roles)
    local api, world = t.inventory_world(chests)
    local the_room = import("room").new({ api = api, roles = roles })
    the_room.read_all()
    return the_room, world, api
  end

  local function count_in(chest, name)
    local total = 0
    for _, stack in pairs(chest.slots) do
      if stack.name == name then
        total = total + stack.count
      end
    end
    return total
  end

  t.it("a room counts its storage, not its inputs and outputs, with labels", function()
    local the_room = new_room(t.fresh_import(), {
      a = { slots = { [1] = { name = IRON, count = 64, label = "Iron Ingot" },
        [5] = { name = IRON, count = 10 } } },
      b = { slots = { [1] = { name = COAL, count = 3, label = "Coal" } } },
      input = { slots = { [1] = { name = COAL, count = 50 } } },
      out = { slots = {} },
    }, { input = "input", out = "output" })
    t.eq(the_room.counts[IRON], 74)
    t.eq(the_room.counts[COAL], 3, "the input chest is not stock")
    t.eq(the_room.catalogue()[IRON].label, "Iron Ingot")
  end)

  t.it("variants are counted apart by their NBT", function()
    local the_room = new_room(t.fresh_import(), {
      a = { slots = { [1] = { name = "minecraft:enchanted_book", nbt = "abc", count = 1 },
        [2] = { name = "minecraft:enchanted_book", nbt = "def", count = 1 } } },
    })
    t.eq(the_room.counts["minecraft:enchanted_book#abc"], 1)
    t.eq(the_room.counts["minecraft:enchanted_book#def"], 1)
  end)

  t.it("an input is emptied into storage, next to the same item first", function()
    local the_room, world = new_room(t.fresh_import(), {
      a = { size = 2, slots = { [1] = { name = COAL, count = 60 } } },
      b = { slots = {} },
      input = { slots = { [3] = { name = COAL, count = 10 }, [4] = { name = IRON, count = 5 } } },
    }, { input = "input" })
    the_room.take_changes()
    t.eq(the_room.store("input"), 15)
    t.eq(next(world.input.slots), nil, "the input is empty")
    t.eq(world.a.slots[1].count, 64, "coal topped up its stack")
    t.eq(count_in(world.a, COAL) + count_in(world.b, COAL), 70)
    t.eq(the_room.counts[COAL], 70)
    t.eq(the_room.counts[IRON], 5)
    local changes = the_room.take_changes()
    t.eq(changes[COAL], 70, "the change is ready to be pushed")
  end)

  t.it("a fetch moves items to an output and lowers the count at once", function()
    local the_room, world, api = new_room(t.fresh_import(), {
      a = { slots = { [1] = { name = IRON, count = 64 }, [2] = { name = IRON, count = 6 } } },
      out = { slots = {} },
    }, { out = "output" })
    local reads = api.reads()
    t.eq(the_room.fetch(IRON, 70, "out"), 70)
    t.eq(count_in(world.out, IRON), 70)
    t.eq(the_room.counts[IRON], nil, "all gone")
    t.eq(api.reads(), reads, "no chest was read again: the counts come from the moves")
    t.eq(the_room.fetch(IRON, 5, "out"), 0, "nothing left to move")
    local _, err = the_room.fetch(IRON, 1, "nowhere")
    t.ok(err:find("no inventory"), err)
  end)

  t.it("sort packs partial stacks into as few slots as possible", function()
    local the_room, world = new_room(t.fresh_import(), {
      a = { slots = { [1] = { name = IRON, count = 30 }, [7] = { name = COAL, count = 5 } } },
      b = { slots = { [2] = { name = IRON, count = 30 }, [3] = { name = IRON, count = 30 },
        [4] = { name = COAL, count = 5 } } },
    })
    t.eq(the_room.sort(), 39, "34 iron into the first stack, 5 coal")
    local iron_slots, coal_slots = 0, 0
    for _, chest in pairs({ world.a, world.b }) do
      for _, stack in pairs(chest.slots) do
        if stack.name == IRON then
          iron_slots = iron_slots + 1
        else
          coal_slots = coal_slots + 1
        end
      end
    end
    t.eq(iron_slots, 2, "90 iron in two slots")
    t.eq(coal_slots, 1)
    t.eq(the_room.counts[IRON], 90, "sorting moves, it does not change the count")
  end)

  t.it("a room of 60 chests is read in a few batches", function()
    local chests = {}
    for index = 1, 60 do
      chests["chest_" .. index] = { slots = { [1] = { name = IRON, count = 1 } } }
    end
    local started = os.epoch("utc")
    local the_room = new_room(t.fresh_import(), chests)
    t.eq(the_room.counts[IRON], 60)
    t.ok(os.epoch("utc") - started < 2000, "read in under 2 s")
  end)

  t.it("the room service stores an input within a second and pushes the change", function()
    local import = t.fresh_import()
    local api, world = t.inventory_world({
      a = { slots = { [1] = { name = IRON, count = 10, label = "Iron Ingot" } } },
      input = { slots = {} },
      out = { slots = {} },
    })
    import("room").env.api = api
    import("fsx").write_table(import("paths").state("room"),
      { terminals = { ["terminal-1"] = { input = "input", output = "out" } } })
    import("fsx").write_table(import("paths").state("domain"), { domain = "home",
      server_id = os.getComputerID(), hostname = "room-1", computer_token = "x" })
    local domain = import("domain")
    domain.register_service = function() return true end
    domain.validate = function(token)
      if token == "ann" then
        return { name = "ann" }
      end
      return nil, "login required"
    end
    local storage = import("storage")
    local tasks = import("scheduler").new()
    _G.blockos = { spawn = tasks.spawn }
    local definition = import("services").load(
      fs.combine(t.repo, "packages/storage-server/files/blockos/services/room.lua"))
    tasks.spawn("room", function()
      definition.run({ name = "room", log = import("log").for_source("room") })
    end)
    local function fetch_as_ann(id)
      return import("rpc").call(id, storage.PROTOCOL, "fetch",
        { item = IRON, count = 3, to = "out" }, { token = "ann" })
    end
    local result = {}
    tasks.spawn("player", function()
      sleep(0.2)
      local id = os.getComputerID()
      result.catalogue = storage.call(id, "catalogue")
      assert(storage.call(id, "subscribe"))
      world.input.slots[1] = { name = IRON, count = 5 }
      local dropped = os.epoch("utc")
      repeat
        local _, _, message = os.pullEvent("rednet_message")
        local event = import("wire").parse(message, "event", storage.CHANGED_SCHEMA)
        if event then
          result.changed = event.data.items[IRON]
        end
      until result.changed
      result.store_ms = os.epoch("utc") - dropped
      result.refused = select(2, storage.call(id, "fetch", { item = IRON, count = 3, to = "out" }))
      local started = os.epoch("utc")
      result.fetch = fetch_as_ann(id)
      result.fetch_ms = os.epoch("utc") - started
      for _ = 1, tasks.count() do
        tasks.stop(tasks.tasks[1])
      end
    end)
    tasks.run()
    t.eq(result.catalogue.items[IRON].count, 10)
    t.eq(result.catalogue.items[IRON].label, "Iron Ingot")
    t.eq(result.changed, 15, "the watcher heard the new count")
    t.ok(result.store_ms < 1000, "stored and pushed in " .. result.store_ms .. " ms")
    t.eq(result.refused, "login required", "fetching needs a logged-in user")
    t.eq(result.fetch.moved, 3)
    t.ok(result.fetch_ms < 1000, "fetched in " .. result.fetch_ms .. " ms")
    t.eq(world.out.slots[1].count, 3)
  end)
end

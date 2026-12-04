-- Terminals and the storage app.
return function(t)
  local IRON, GOLD = "minecraft:iron_ingot", "minecraft:gold_ingot"

  local function hidden(fn, width, height)
    local screen = window.create(term.current(), 1, 1, width or 51, height or 19, false)
    local previous = term.redirect(screen)
    local results = table.pack(pcall(fn))
    term.redirect(previous)
    assert(results[1], results[2])
    return screen, table.unpack(results, 2, results.n)
  end

  -- A room over fake chests, called the way a terminal calls it over the network.
  local function room_client(import, chests)
    local api, world = t.inventory_world(chests)
    local the_room = import("room").new({ api = api })
    the_room.read_all()
    local terminals = {}
    local client = {}
    function client.rooms()
      return { { hostname = "room-1", id = 7 } }
    end
    function client.call(_, op, args)
      args = args or {}
      if op == "find_start" then
        return { id = the_room.find_start() }
      elseif op == "find_finish" then
        return { changed = the_room.find_finish(args.id) }
      elseif op == "terminal_set" then
        terminals[args.name] = { input = args.input, output = args.output }
        the_room.set_roles({ [args.input] = "input", [args.output] = "output" })
        return { room = "room-1" }
      elseif op == "terminals" then
        return terminals
      elseif op == "catalogue" then
        return { room = "room-1", items = the_room.catalogue() }
      elseif op == "subscribe" then
        return { lease = 60 }
      elseif op == "fetch" then
        local moved, err = the_room.fetch(args.item, args.count, args.to)
        return moved and { moved = moved } or nil, err
      end
      return nil, "unknown " .. op
    end
    return client, world, the_room
  end

  t.it("terminal setup finds the chests the player drops an item into", function()
    local import = t.fresh_import()
    local client, world, the_room = room_client(import, {
      store = { slots = { [1] = { name = IRON, count = 10 } } },
      chest_a = { slots = {} },
      chest_b = { slots = {} },
    })
    local storage_terminal = import("storage_terminal")
    storage_terminal.env.rooms = client.rooms
    storage_terminal.env.call = client.call
    storage_terminal.env.hostname = function() return "term-1" end
    local drops = { "chest_a", "chest_b" }
    local config = assert(storage_terminal.setup({
      say = function() end,
      ask = function()
        local chest = table.remove(drops, 1)
        world[chest].slots[1] = { name = GOLD, count = 1 }
        return ""
      end,
    }))
    t.eq(config.input, "chest_a")
    t.eq(config.output, "chest_b")
    t.eq(storage_terminal.config().room, "room-1", "remembered on the terminal")
    t.eq(the_room.roles.chest_a, "input")
    t.eq(the_room.counts[GOLD], nil, "the input's gold is not stock until it is stored")
  end)

  t.it("terminal setup says when no chest changed", function()
    local import = t.fresh_import()
    local client = room_client(import, { store = { slots = {} } })
    local storage_terminal = import("storage_terminal")
    storage_terminal.env.rooms = client.rooms
    storage_terminal.env.call = client.call
    local _, err = storage_terminal.setup({ say = function() end, ask = function() return "" end })
    t.ok(err:find("no chest on the room's cable changed"), err)
  end)

  -- The app over two fake rooms.
  local function two_rooms()
    local fetched = {}
    local client = {
      rooms = function()
        return { { hostname = "room-1", id = 1 }, { hostname = "room-2", id = 2 } }
      end,
      call = function(id, op, args)
        if op == "catalogue" and id == 1 then
          return { items = { [IRON] = { count = 100, label = "Iron Ingot" } } }
        elseif op == "catalogue" then
          return { items = { [IRON] = { count = 20, label = "Iron Ingot" },
            [GOLD] = { count = 5, label = "Gold Ingot" } } }
        elseif op == "terminals" and id == 1 then
          return { ["term-1"] = { input = "in", output = "out" } }
        elseif op == "terminals" then
          return {}
        elseif op == "fetch" then
          fetched[#fetched + 1] = { id = id, args = args }
          return { moved = args.count }
        end
        return {}
      end,
    }
    return client, fetched
  end

  t.it("the app adds rooms up, searches, and follows pushed changes", function()
    local import = t.fresh_import()
    local client = two_rooms()
    local app = import("storage_app").new({ client = client })
    app.load()
    local rows = app.rows()
    t.eq(#rows, 2)
    t.eq(rows[1].label, "Gold Ingot", "by name")
    t.eq(rows[2].count, 120, "iron from both rooms")
    app.query = "iron"
    t.eq(#app.rows(), 1)
    app.query = "minecraft gold"
    t.eq(app.rows()[1].key, GOLD, "every word must match, ids too")
    app.query = ""
    app.changed("room-2", { [GOLD] = 0, [IRON] = 25 })
    rows = app.rows()
    t.eq(#rows, 1, "gold is gone")
    t.eq(rows[1].count, 125)
  end)

  t.it("the app fetches to a terminal in the room that has the item", function()
    local import = t.fresh_import()
    local client, fetched = two_rooms()
    local app = import("storage_app").new({ client = client })
    app.load()
    t.eq(app.targets[1].name, "term-1")
    local gold
    for _, row in ipairs(app.rows()) do
      if row.key == GOLD then
        gold = row
      end
    end
    t.ok(not app.fetch(gold, 5), "gold is only in room-2")
    t.ok(app.message:find("only in room%-2"), app.message)
    t.ok(app.fetch(app.rows()[2], 10))
    t.eq(fetched[1].id, 1)
    t.eq(fetched[1].args.to, "out")
    t.eq(fetched[1].args.count, 10)
  end)

  t.it("the app works by keyboard: search, Enter, an amount", function()
    local import = t.fresh_import()
    local client, fetched = two_rooms()
    local storage_app = import("storage_app")
    local screen = hidden(function()
      t.with_input(function() storage_app.run({ client = client }) end, {
        { "char", "i" }, { "char", "r" }, { "char", "o" }, { "char", "n" },
        { "key", keys.enter }, { "wait", 0.1 }, { "paste", "7" }, { "key", keys.enter },
        { "wait", 0.1 }, { "terminate" },
      })
    end)
    t.eq(#fetched, 1)
    t.eq(fetched[1].args.item, IRON)
    t.eq(fetched[1].args.count, 7)
    t.ok(screen, "drawn")
  end)

  t.it("the app fits a pocket computer's screen", function()
    local import = t.fresh_import()
    local client = two_rooms()
    local storage_app = import("storage_app")
    local app = storage_app.new({ client = client })
    app.load()
    local screen = hidden(function() storage_app.draw(app) end, 26, 20)
    local first = screen.getLine(1)
    t.eq(#first, 26)
    t.ok(screen.getLine(3):find("Gold Ingot"), screen.getLine(3))
  end)
end

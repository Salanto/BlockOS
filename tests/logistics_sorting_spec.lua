-- Item logistics: roles, sorting inputs into storage, requests to outputs.
return function(t)
  local STACK = 64

  -- A wired network of fake chests whose pushItems really moves items.
  local function fake_network(chests)
    local devices = {}
    local function push(from, to_name, slot, limit, to_slot)
      local source, target = chests[from], chests[to_name]
      local stack = source.slots[slot]
      if not (stack and target) then
        return 0
      end
      local wanted = math.min(stack.count, limit or stack.count)
      local moved = 0
      -- Top up matching stacks first, then use empty slots (like a real chest).
      -- A given slot only (to_slot); never the slot it comes from (two names, one chest).
      local function allowed(target_slot)
        return (not to_slot or target_slot == to_slot)
          and not (target == source and target_slot == slot)
      end
      for target_slot = 1, target.size do
        local here = target.slots[target_slot]
        if moved >= wanted then
          break
        end
        if allowed(target_slot) and here and here.name == stack.name and here.nbt == stack.nbt
          and here.count < STACK then
          local amount = math.min(STACK - here.count, wanted - moved)
          here.count = here.count + amount
          moved = moved + amount
        end
      end
      for target_slot = 1, target.size do
        if moved >= wanted then
          break
        end
        if allowed(target_slot) and not target.slots[target_slot] then
          local amount = math.min(STACK, wanted - moved)
          target.slots[target_slot] = { name = stack.name, nbt = stack.nbt, count = amount,
            enchantments = stack.enchantments }
          moved = moved + amount
        end
      end
      stack.count = stack.count - moved
      if stack.count == 0 then
        source.slots[slot] = nil
      end
      return moved
    end
    for name, chest in pairs(chests) do
      devices[name] = {
        types = { "inventory" },
        methods = {
          size = function() return chest.size end,
          list = function()
            local listed = {}
            for slot, stack in pairs(chest.slots) do
              listed[slot] = { name = stack.name, count = stack.count, nbt = stack.nbt }
            end
            return listed
          end,
          getItemDetail = function(slot)
            local stack = chest.slots[slot]
            return stack and { name = stack.name, count = stack.count, nbt = stack.nbt,
              displayName = stack.name, enchantments = stack.enchantments }
          end,
          pushItems = function(to_name, slot, limit, to_slot)
            return push(name, to_name, slot, limit, to_slot)
          end,
        },
      }
    end
    return t.fake_peripherals(devices)
  end

  local function count_in(chest, item)
    local total = 0
    for _, stack in pairs(chest.slots) do
      if stack.name == item then
        total = total + stack.count
      end
    end
    return total
  end

  -- storage_a holds iron, storage_b is empty, pickup is an input, out an output.
  local function setup()
    local import = t.fresh_import()
    local chests = {
      storage_a = { size = 4, slots = { [1] = { name = "iron", count = 10 } } },
      storage_b = { size = 4, slots = {} },
      pickup = { size = 4, slots = {
        [1] = { name = "iron", count = 20 },
        [2] = { name = "dirt", count = 5 },
      } },
      out = { size = 2, slots = {} },
      furnace = { size = 3, slots = { [1] = { name = "coal", count = 8 } } },
    }
    local inventory = import("storage_sources/inventory")
    inventory.peripheral = fake_network(chests)
    local logistics = import("logistics")
    local config = logistics.normalise_node({})
    logistics.set_storage(config, "pickup", "input")
    logistics.set_storage(config, "out", "output")
    logistics.set_storage(config, "furnace", "ignore")
    local function read()
      return import("logistics_sources").read_all({ inventory }, function(handle)
        return logistics.role_of(config, handle)
      end)
    end
    return chests, read, import("logistics_sorting"), logistics, config
  end

  t.it("only storage is counted; ignored blocks are left alone", function()
    local _, read = setup()
    local totals, blocks, _, inventories = read()
    t.eq(blocks, 2, "storage_a and storage_b")
    t.eq(totals.iron.count, 10, "items in the input chest are not counted yet")
    t.eq(totals.coal, nil, "the ignored furnace is not counted")
    t.eq(#inventories, 5, "every block is listed")
  end)

  t.it("inputs are emptied into storage, next to the same item first", function()
    local chests, read, sorting = setup()
    local _, _, _, inventories = read()
    local moves, failures = sorting.sort_inputs(inventories)
    t.ok(moves > 0)
    t.eq(#failures, 0)
    t.eq(next(chests.pickup.slots), nil, "the input chest is empty")
    t.eq(count_in(chests.storage_a, "iron"), 30, "iron joined the chest that had iron")
    t.eq(count_in(chests.storage_b, "iron"), 0)
    t.eq(count_in(chests.storage_a, "dirt") + count_in(chests.storage_b, "dirt"), 5)
    t.eq(count_in(chests.furnace, "coal"), 8, "ignored blocks are never touched")
  end)

  t.it("requests deliver to the output chest, as far as it has room", function()
    local chests, read, sorting = setup()
    local _, _, _, inventories = read()
    local result = assert(sorting.request(inventories, "iron", 6))
    t.eq(result.moved, 6)
    t.eq(result.output, "out")
    t.eq(count_in(chests.out, "iron"), 6)
    t.eq(count_in(chests.storage_a, "iron"), 4)

    chests.storage_a.slots[2] = { name = "dirt", count = 64 }
    chests.storage_a.slots[3] = { name = "dirt", count = 64 }
    chests.storage_a.slots[4] = { name = "dirt", count = 64 }
    _, _, _, inventories = read()
    local partial = assert(sorting.request(inventories, "dirt", 192))
    t.eq(partial.moved, 64, "the 2-slot output had room for one more stack")
  end)

  t.it("item keys tell variants apart; a plain id means any of them", function()
    local logistics = t.fresh_import()("logistics")
    t.eq(logistics.item_key({ name = "minecraft:iron_ingot" }), "minecraft:iron_ingot")
    local mending = logistics.item_key({ name = "minecraft:enchanted_book", nbt = "a1b2" })
    t.eq(mending, "minecraft:enchanted_book#a1b2")
    t.ok(logistics.is_variant(mending))
    t.eq(logistics.base_item(mending), "minecraft:enchanted_book")
    t.ok(logistics.item_matches(mending, "minecraft:enchanted_book"), "plain id: any variant")
    t.ok(logistics.item_matches(mending, mending), "its own key")
    t.ok(not logistics.item_matches("minecraft:enchanted_book#ffff", mending), "not another")
    t.ok(not logistics.item_matches("minecraft:enchanted_book", mending),
      "a plain stack is not that variant")
    local counts = { ["minecraft:enchanted_book"] = 1, [mending] = { count = 2 },
      ["minecraft:enchanted_book#ffff"] = 4 }
    t.eq(logistics.count_of(counts, "minecraft:enchanted_book"), 7)
    t.eq(logistics.count_of(counts, mending), 2)
  end)

  t.it("variants are counted, labelled and delivered apart", function()
    local chests, read, sorting = setup()
    chests.storage_b.slots[1] = { name = "book", nbt = "a1b2", count = 2,
      enchantments = { { name = "minecraft:mending", displayName = "Mending" } } }
    chests.storage_b.slots[2] = { name = "book", nbt = "c3d4", count = 3,
      enchantments = { { displayName = "Unbreaking III" }, { displayName = "Efficiency V" } } }
    chests.storage_b.slots[3] = { name = "book", count = 1 }
    local totals, _, _, inventories = read()
    t.eq(totals["book#a1b2"].count, 2)
    t.eq(totals["book#a1b2"].label, "book (Mending)")
    t.eq(totals["book#c3d4"].label, "book (Unbreaking III +1)")
    t.eq(totals.book.count, 1, "plain stacks keep the plain id")

    local exact = assert(sorting.request(inventories, "book#c3d4", 5))
    t.eq(exact.moved, 3, "only that variant")
    t.eq(chests.out.slots[1].nbt, "c3d4")
    _, _, _, inventories = read()
    local any = assert(sorting.request(inventories, "book", 2))
    t.eq(any.moved, 2, "a plain id takes any variant")
  end)

  t.it("a request without an output chest says how to set one up", function()
    local _, read, sorting, logistics, config = setup()
    logistics.set_storage(config, "out", "storage")
    local _, _, _, inventories = read()
    local result, err = sorting.request(inventories, "iron", 1)
    t.ok(not result)
    t.ok(err:find("output"), err)
  end)

  t.it("roles and labels are stored sparingly and validated", function()
    local _, _, _, logistics, config = setup()
    t.ok(not logistics.set_storage(config, "storage_a", "bin"), "unknown roles are refused")
    t.ok(logistics.set_storage(config, "storage_a", nil, "Ores"))
    t.eq(logistics.storage_name(config, "storage_a"), "Ores")
    t.eq(logistics.role_of(config, "storage_a"), "storage")
    t.ok(logistics.set_storage(config, "storage_a", nil, ""))
    t.eq(config.storages.storage_a, nil, "nothing left to store")
    t.eq(logistics.role_of(config, "new_chest"), "storage", "new chests count as storage")
  end)

  t.it("containers default to storage, machines to ignore", function()
    local import = t.fresh_import()
    local inventory = import("storage_sources/inventory")
    inventory.peripheral = t.fake_peripherals({
      ["minecraft:chest_0"] = { types = { "minecraft:chest", "inventory" }, methods = {} },
      ["minecraft:furnace_0"] = { types = { "minecraft:furnace", "inventory" }, methods = {} },
      ["sophisticatedstorage:barrel_2"] = { types = { "inventory" }, methods = {} },
      ["create:item_vault_0"] = { types = { "create:item_vault", "inventory" }, methods = {} },
    })
    t.eq(inventory.default_role("minecraft:chest_0"), "storage")
    t.eq(inventory.default_role("sophisticatedstorage:barrel_2"), "storage", "by name too")
    t.eq(inventory.default_role("create:item_vault_0"), "storage")
    t.eq(inventory.default_role("minecraft:furnace_0"), "ignore", "never sort into machines")
    local logistics = import("logistics")
    local config = logistics.normalise_node({})
    t.eq(logistics.role_of(config, "minecraft:furnace_0", "ignore"), "ignore")
    logistics.set_storage(config, "minecraft:furnace_0", "storage")
    t.eq(logistics.role_of(config, "minecraft:furnace_0", "ignore"), "storage", "a set role wins")
  end)

  t.it("reads report how full each block is", function()
    local _, read = setup()
    local _, _, _, inventories = read()
    local by_handle = {}
    for _, inventory in ipairs(inventories) do
      by_handle[inventory.handle] = inventory
    end
    t.eq(by_handle.storage_a.fill.used, 1)
    t.eq(by_handle.storage_a.fill.size, 4)
    t.eq(by_handle.pickup.fill.used, 2, "inputs report their fill too")
    t.eq(by_handle.furnace.fill, nil, "ignored blocks are not read at all")
  end)

  t.it("a missing chest's entry can be forgotten", function()
    local import = t.fresh_import()
    local logistics = import("logistics")
    local config = logistics.normalise_node({})
    logistics.set_storage(config, "minecraft:chest_9", "input", "Old pickup")
    local node = import("logistics_node").new({
      config = config,
      save = function() return true end,
      sources = {},
    })
    t.ok(node.set_storage({ storage = "old pickup", forget = true }))
    t.eq(config.storages["minecraft:chest_9"], nil)
  end)

  t.it("items and chests are found by id, label or part of it", function()
    local _, _, _, logistics, config = setup()
    local totals = {
      ["minecraft:iron_ingot"] = { label = "Iron Ingot" },
      ["minecraft:iron_ore"] = { label = "Iron Ore" },
      ["mod:iron"] = { label = "Iron" },
    }
    t.eq(logistics.find_item(totals, "iron"), "mod:iron", "an exact label wins")
    t.eq(logistics.find_item(totals, "ingot"), "minecraft:iron_ingot")
    local found, err = logistics.find_item(totals, "iron o")
    t.eq(found, "minecraft:iron_ore")
    t.eq(err, nil)
    local none, ambiguous = logistics.find_item(totals, "minecraft:iron")
    t.ok(not none)
    t.ok(ambiguous:find("ambiguous"), ambiguous)
    logistics.set_storage(config, "storage_b", nil, "Ores")
    t.eq(logistics.find_storage(config, { "storage_a", "storage_b" }, "ores"), "storage_b")
  end)
  -- The chest rules a node puts on its inventories after each read.
  local function with_rules(inventories, rules)
    for _, inventory in ipairs(inventories) do
      local rule = rules[inventory.handle] or {}
      inventory.filter, inventory.hold = rule.filter, rule.hold
    end
    return inventories
  end

  t.it("a filtered chest takes only its items, and gets them first", function()
    local chests, read, sorting, logistics = setup()
    local _, _, _, inventories = read()
    with_rules(inventories, { storage_b = { filter = { "dirt" } } })
    sorting.sort_inputs(inventories)
    t.eq(count_in(chests.storage_b, "dirt"), 5, "dirt went to its own chest")
    t.eq(count_in(chests.storage_b, "iron"), 0, "nothing else goes in there")
    t.eq(count_in(chests.storage_a, "iron"), 30)
    t.ok(logistics.filter_accepts({ "create:*" }, "create:zinc_ingot"), "mod:* takes a mod")
    t.ok(not logistics.filter_accepts({ "create:*" }, "minecraft:dirt"))
    t.ok(logistics.filter_accepts(nil, "minecraft:dirt"), "no filter takes everything")
  end)

  t.it("hold chests get nothing by sorting, give last, and keep what is held", function()
    local chests, read, sorting = setup()
    local _, _, _, inventories = read()
    with_rules(inventories, { storage_b = { hold = true } })
    sorting.sort_inputs(inventories)
    t.eq(next(chests.storage_b.slots), nil, "sorting never fills a hold chest")
    _, _, _, inventories = read()
    with_rules(inventories, { storage_b = { hold = true } })
    sorting.keep_holds(inventories, { iron = 12 })
    t.eq(count_in(chests.storage_b, "iron"), 12, "the held iron moved into the hold chest")
    t.eq(count_in(chests.storage_a, "iron"), 18)
    _, _, _, inventories = read()
    with_rules(inventories, { storage_b = { hold = true } })
    local result = sorting.request(inventories, "iron", 20, "out")
    t.eq(result.moved, 20, "the hub allowed it: the rest came from the hold chest")
    t.eq(count_in(chests.storage_a, "iron"), 0, "free stock was taken first")
    t.eq(count_in(chests.storage_b, "iron"), 10)
    chests.out.slots = {}
    _, _, _, inventories = read()
    with_rules(inventories, { storage_b = { hold = true } })
    sorting.keep_holds(inventories, {})
    t.eq(count_in(chests.storage_b, "iron"), 0, "no longer held: moved back out")
    t.eq(count_in(chests.storage_a, "iron"), 10)
  end)

  t.it("chest rules are checked and kept in the node config", function()
    local _, _, _, logistics, config = setup()
    assert(logistics.set_storage_rules(config, "storage_b", { "minecraft:iron_ingot" }, true))
    t.eq(config.storages.storage_b.filter[1], "minecraft:iron_ingot")
    t.eq(config.storages.storage_b.hold, true)
    t.ok(not logistics.set_storage_rules(config, "storage_b", { "iron" }), "needs mod:name")
    assert(logistics.set_storage_rules(config, "storage_b", false, false))
    t.eq(config.storages.storage_b, nil, "nothing left: the entry goes")
  end)
  t.it("a double chest seen through two modems is counted once", function()
    local import = t.fresh_import()
    local double = { size = 54, slots = { [1] = { name = "iron", count = 20 } } }
    local chests = {
      left = double, right = double, -- one double chest, a modem on each half
      other = { size = 54, slots = { [1] = { name = "iron", count = 20 } } }, -- looks the same
      single = { size = 27, slots = { [1] = { name = "iron", count = 20 } } },
      out = { size = 2, slots = {} },
    }
    local inventory = import("storage_sources/inventory")
    inventory.peripheral = fake_network(chests)
    local sources = import("logistics_sources")
    local twins = {}
    local totals, blocks, _, inventories = sources.read_all({ inventory }, nil, { twins = twins })
    t.eq(totals.iron.count, 60, "the double chest once, the look-alike and the single too")
    t.eq(blocks, 4, "left, other, single and the empty out (no roles yet); not right")
    t.eq(twins.right, "left", "the probe found the second half")
    t.eq(twins.other, false, "a chest that only looks the same is its own")
    t.eq(double.slots[1].count, 20, "the probe put its item back")
    t.eq(chests.other.slots[1].count, 20)
    t.eq(chests.other.slots[2], nil)
    local right = nil
    for _, entry in ipairs(inventories) do
      if entry.handle == "right" then
        right = entry
      end
    end
    t.eq(right.twin_of, "left")
    -- Sorting and requests use one half only.
    local sorting = import("logistics_sorting")
    local logistics = import("logistics")
    local config = logistics.normalise_node({})
    logistics.set_storage(config, "out", "output")
    totals, _, _, inventories = sources.read_all({ inventory }, function(handle)
      return logistics.role_of(config, handle)
    end, { twins = twins })
    t.eq(totals.iron.count, 60, "still counted once with an output around")
    local result = sorting.request(inventories, "iron", 50, "out")
    t.eq(result.moved, 50)
    local left_over = (double.slots[1] and double.slots[1].count or 0)
      + (chests.other.slots[1] and chests.other.slots[1].count or 0)
      + (chests.single.slots[1] and chests.single.slots[1].count or 0)
    t.eq(left_over, 10, "60 real items, 50 taken")
  end)
  t.it("an item a filtered chest elsewhere takes leaves through the port", function()
    local import = t.fresh_import()
    local chests = {
      storage_plain = { size = 4, slots = {} },
      storage_dirt = { size = 4, slots = {} },
      pickup = { size = 4, slots = { [1] = { name = "iron", count = 10 },
        [2] = { name = "dirt", count = 3 } } },
      port = { size = 4, slots = {} },
    }
    local inventory = import("storage_sources/inventory")
    inventory.peripheral = fake_network(chests)
    local logistics = import("logistics")
    local config = logistics.normalise_node({})
    logistics.set_storage(config, "pickup", "input")
    logistics.set_storage(config, "port", "port")
    local _, _, _, inventories = import("logistics_sources").read_all({ inventory },
      function(handle) return logistics.role_of(config, handle) end)
    with_rules(inventories, { storage_dirt = { filter = { "dirt" } } })
    -- Another node has filtered chests for iron and for dirt.
    local away = function(key) return key == "iron" or key == "dirt" end
    local _, failures, sent = import("logistics_sorting").sort_inputs(inventories, nil, false,
      away)
    t.eq(#failures, 0)
    t.eq(sent.iron, 10, "iron goes to the other node's filtered chest")
    t.eq(count_in(chests.port, "iron"), 10, "through this node's port")
    t.eq(count_in(chests.storage_plain, "iron"), 0, "not into local plain storage")
    t.eq(sent.dirt, nil, "a filtered chest here wins for dirt")
    t.eq(count_in(chests.storage_dirt, "dirt"), 3)
  end)
  t.it("tidy moves what plain chests hold into the filtered chests that take it", function()
    local chests, read, sorting = setup()
    local _, _, _, inventories = read()
    -- storage_a holds 10 iron; storage_b filters for iron.
    with_rules(inventories, { storage_b = { filter = { "iron" } } })
    local moved = sorting.tidy(inventories)
    t.eq(moved, 10)
    t.eq(count_in(chests.storage_b, "iron"), 10, "now in the filtered chest")
    t.eq(count_in(chests.storage_a, "iron"), 0)
    _, _, _, inventories = read()
    with_rules(inventories, { storage_b = { filter = { "iron" }, hold = true } })
    t.eq(sorting.tidy(inventories), 0, "a hold chest is never filled by tidy")
  end)
  t.it("a node with empty storage marks its port with an item from its input", function()
    local import = t.fresh_import()
    local chests = {
      storage_empty = { size = 4, slots = {} },
      pickup = { size = 4, slots = { [1] = { name = "dirt", count = 5 } } },
      port = { size = 4, slots = {} },
    }
    local inventory = import("storage_sources/inventory")
    inventory.peripheral = fake_network(chests)
    local logistics = import("logistics")
    local config = logistics.normalise_node({})
    logistics.set_storage(config, "pickup", "input")
    logistics.set_storage(config, "port", "port")
    local _, _, _, inventories = import("logistics_sources").read_all({ inventory },
      function(handle) return logistics.role_of(config, handle) end)
    local marked = assert(import("logistics_sorting").push_marker(inventories, "port"))
    t.eq(marked.item, "dirt", "taken from the input: storage is empty")
    t.eq(count_in(chests.port, "dirt"), 1)
    chests.pickup.slots = {}
    _, _, _, inventories = import("logistics_sources").read_all({ inventory },
      function(handle) return logistics.role_of(config, handle) end)
    chests.port.slots = {}
    local none, err = import("logistics_sorting").push_marker(inventories, "port")
    t.eq(none, nil)
    t.ok(err:find("nothing in its chests", 1, true), err)
    -- An access point whose input already went into the port: one comes out instead.
    chests.port.slots = { [1] = { name = "cobblestone", count = 3 } }
    _, _, _, inventories = import("logistics_sources").read_all({ inventory },
      function(handle) return logistics.role_of(config, handle) end)
    local out = assert(import("logistics_sorting").push_marker(inventories, "port"))
    t.eq(out.item, "cobblestone")
    t.eq(out.out, true, "the controller looks for one fewer")
    t.eq(count_in(chests.port, "cobblestone"), 2)
    t.eq(count_in(chests.pickup, "cobblestone"), 1)
  end)
  t.it("items in the port that no chest here takes go on to another node", function()
    local import = t.fresh_import()
    local chests = {
      storage_dye = { size = 4, slots = {} },
      port = { size = 4, slots = { [1] = { name = "cobblestone", count = 7 } } },
    }
    local inventory = import("storage_sources/inventory")
    inventory.peripheral = fake_network(chests)
    local logistics = import("logistics")
    local config = logistics.normalise_node({})
    logistics.set_storage(config, "port", "port")
    local _, _, _, inventories = import("logistics_sources").read_all({ inventory },
      function(handle) return logistics.role_of(config, handle) end)
    with_rules(inventories, { storage_dye = { filter = { "pink_dye" } } })
    local _, _, sent = import("logistics_sorting").sort_inputs(inventories, nil, false,
      function() return false end)
    t.eq(sent.cobblestone, 7, "sent on: only a pink dye chest here")
    t.eq(count_in(chests.port, "cobblestone"), 7, "it waits in the port for the crossing")
  end)
end

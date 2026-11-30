-- Ports: automatic pairing by a marker item, the three-step crossing between nodes,
-- and leftovers sorted back into storage.
return function(t)
  -- Physical chests, seen under different names on different wired networks.
  local function new_world()
    local chests = {
      a_store = { { name = "iron", count = 50 } },
      a_port = {},
      b_store = { { name = "dirt", count = 8 } },
      b_port = {},
      b_out = {},
      farm = {}, -- a farm's chest on the main cable, nobody's port
    }
    -- name -> chest, per network
    local networks = {
      a = { chest_1 = "a_store", chest_2 = "a_port" },
      b = { chest_1 = "b_store", chest_2 = "b_port", chest_3 = "b_out" },
      main = { chest_10 = "a_port", chest_11 = "b_port", chest_12 = "farm" },
    }
    local function api_for(network)
      local names = networks[network]
      local devices = {}
      local remote = {}
      for name, chest_name in pairs(names) do
        remote[#remote + 1] = name
        local chest = chests[chest_name]
        devices[name] = {
          types = { "minecraft:chest", "inventory" },
          methods = {
            size = function() return 27 end,
            list = function()
              local listed = {}
              for slot, stack in pairs(chest) do
                listed[slot] = { name = stack.name, count = stack.count }
              end
              return listed
            end,
            getItemDetail = function(slot)
              return chest[slot] and { displayName = chest[slot].name }
            end,
            pushItems = function(to, slot, limit)
              local stack = chest[slot]
              local target = chests[names[to]]
              if not (stack and target) then
                return 0
              end
              local amount = math.min(stack.count, limit or stack.count)
              local free = 1
              while target[free] do
                free = free + 1
              end
              target[free] = { name = stack.name, count = amount }
              stack.count = stack.count - amount
              if stack.count == 0 then
                chest[slot] = nil
              end
              return amount
            end,
          },
        }
      end
      table.sort(remote)
      devices.left = {
        types = { "modem" },
        methods = {
          isWireless = function() return false end,
          getNamesRemote = function() return remote end,
          hasTypeRemote = function() return true end,
        },
      }
      return t.fake_peripherals(devices)
    end
    return chests, api_for
  end

  local function count(chest, item)
    local total = 0
    for _, stack in pairs(chest) do
      if stack.name == item then
        total = total + stack.count
      end
    end
    return total
  end

  -- One node per fresh import (each has its own inventory source), roles set.
  local function new_node(api, roles, clock)
    local import = t.fresh_import()
    local inventory = import("storage_sources/inventory")
    inventory.peripheral = import("logistics_scope").new("left", api)
    local node_module = import("logistics_node")
    node_module.env.clock = clock
    local config = import("logistics").normalise_node({})
    for handle, role in pairs(roles) do
      config.storages[handle] = { role = role }
    end
    return node_module.new({ config = config, save = function() return true end,
      sources = { inventory } })
  end

  local function setup()
    local chests, api_for = new_world()
    local now = 0
    local function clock() return now end
    local node_a = new_node(api_for("a"), { chest_2 = "port" }, clock)
    local node_b = new_node(api_for("b"), { chest_2 = "port", chest_3 = "output" }, clock)
    local import = t.fresh_import()
    import("logistics_alarms").env.broadcast = function() end
    local ports_module = import("logistics_ports")
    ports_module.env.peripheral = api_for("main")
    ports_module.env.clock = clock
    local config = {}
    local ports = ports_module.new(config, function() return true end)
    local hub = import("logistics_hub").new({
      config = {},
      save = function() return true end,
      transfer = ports.transfer,
      port_status = ports.status,
    })
    local function report()
      node_a.round()
      node_b.round()
      hub.update("a", node_a.report(), node_a.proxy())
      hub.update("b", node_b.report(), node_b.proxy())
    end
    report()
    return {
      chests = chests, hub = hub, ports = ports, config = config, report = report,
      node_a = node_a, node_b = node_b, advance = function(seconds) now = now + seconds end,
    }
  end

  t.it("a port pairs itself by a marker item on the main cable", function()
    local w = setup()
    t.eq(w.hub.list_storages()[1].port, nil, "a's storage chest is no port")
    local wanted = w.ports.check("a", w.hub.nodes.a.report.blocks)
    t.eq(wanted[1], "chest_2")
    t.eq(w.ports.pair("a", "chest_2", w.node_a.proxy()), "chest_10")
    t.eq(w.config.ports["a/chest_2"], "chest_10")
    t.eq(count(w.chests.a_port, "iron"), 1, "the marker waits in the port")
    t.eq(#w.ports.check("a", w.hub.nodes.a.report.blocks), 0, "paired: nothing to do")
    t.eq(w.ports.pair("b", "chest_2", w.node_b.proxy()), "chest_11")
    local statuses = {}
    for _, row in ipairs(w.hub.list_storages()) do
      if row.role == "port" then
        statuses[#statuses + 1] = row.port
      end
    end
    t.eq(table.concat(statuses, ","), "paired,paired")
  end)

  t.it("items cross from one node to another's output through the ports", function()
    local w = setup()
    w.ports.pair("a", "chest_2", w.node_a.proxy())
    w.ports.pair("b", "chest_2", w.node_b.proxy())
    w.report()
    local result = assert(w.hub.request("iron", 10))
    t.eq(result.moved, 10)
    t.eq(result.node, "b", "b has the only output")
    t.eq(result.from, "a")
    t.eq(result.output, "chest_3")
    t.eq(count(w.chests.b_out, "iron"), 10)
    t.eq(count(w.chests.a_store, "iron"), 39, "50 - 1 marker - 10")
    t.eq(w.hub.totals().iron.count, 39, "counts drop at once")
    local crossing = w.hub.moves[#w.hub.moves]
    t.ok(crossing.crossing, "the crossing is in the move log (for the wall)")
    t.eq(crossing.from_node, "a")
    t.eq(crossing.node, "b")
    t.eq(crossing.count, 10)
  end)

  t.it("leftovers in a port are sorted back once the hold is over", function()
    local w = setup()
    w.ports.pair("a", "chest_2", w.node_a.proxy())
    t.eq(count(w.chests.a_port, "iron"), 1)
    w.node_a.round()
    t.eq(count(w.chests.a_port, "iron"), 1, "held while a crossing may be under way")
    w.advance(20)
    w.node_a.round()
    t.eq(count(w.chests.a_port, "iron"), 0)
    t.eq(count(w.chests.a_store, "iron"), 50, "back in storage")
  end)

  t.it("without a paired port the request says what to build", function()
    local w = setup()
    local _, err = w.hub.request("iron", 5)
    t.ok(err and err:find("port"), tostring(err))
  end)

  t.it("a block that stops being a port loses its pairing", function()
    local w = setup()
    w.ports.pair("a", "chest_2", w.node_a.proxy())
    w.node_a.set_storage({ storage = "chest_2", role = "storage" })
    w.report()
    w.ports.check("a", w.hub.nodes.a.report.blocks)
    t.eq(w.config.ports["a/chest_2"], nil)
  end)

  t.it("each crossing holds the ports until its own last step", function()
    local w = setup()
    w.node_b.port_hold(nil, "first")
    w.node_b.port_hold(nil, "second")
    w.node_b.from_port("chest_2", "iron", 1, nil, "first")
    t.ok(w.node_b.ports_held(), "the second crossing still holds them")
    w.node_b.from_port("chest_2", "iron", 1, nil, "second")
    t.ok(not w.node_b.ports_held())
    w.node_b.port_hold(nil, "stuck")
    w.advance(20)
    t.ok(not w.node_b.ports_held(), "a hold that never finished runs out")
  end)

  t.it("a node with several ports spreads crossings over the least busy one", function()
    local w = setup()
    w.config.ports = { ["a/chest_2"] = "chest_10", ["a/chest_5"] = "chest_13" }
    t.eq(w.ports.port_of("a"), "chest_2", "idle: the first by name")
    w.ports.in_use["a/chest_2"] = 1
    t.eq(w.ports.port_of("a"), "chest_5", "the other one while a crossing uses it")
    w.ports.in_use["a/chest_5"] = 2
    t.eq(w.ports.port_of("a"), "chest_2", "the one with fewer crossings")
  end)

  t.it("a crossing marks its ports busy only while it runs", function()
    local w = setup()
    w.report()
    for _ = 1, 3 do
      w.report() -- pairing happens over a few rounds
    end
    local before = next(w.ports.in_use)
    t.eq(before, nil, "nothing crossing yet")
    w.hub.request("iron", 5, nil)
    t.eq(next(w.ports.in_use), nil, "released after the crossing, however it went")
  end)

  t.it("a node is storage, combined or crafting by its chests and crafter", function()
    local w = setup()
    t.eq(w.node_a.kind(), "storage")
    w.node_a.crafter = { summary = function() return {} end }
    t.eq(w.node_a.kind(), "combined")
    local _, api_for = new_world()
    local machines_only = new_node(api_for("a"), { chest_1 = "machine", chest_2 = "port" },
      function() return 0 end)
    machines_only.round()
    machines_only.crafter = { summary = function() return { claims = true } end }
    t.eq(machines_only.kind(), "crafting")
    t.eq(machines_only.report().kind, "crafting", "nodes say what they are")
  end)

  t.it("a node shows what one inventory holds, most first, for identifying it", function()
    local _, api_for = new_world()
    local node = new_node(api_for("a"), { chest_1 = "storage", chest_2 = "port" },
      function() return 0 end)
    node.round()
    local info = assert(node.inspect("chest_1"))
    t.eq(info.kinds, 1)
    t.eq(info.total, 50)
    t.eq(info.items[1].item, "iron")
    t.eq(info.items[1].count, 50)
    t.ok(info.items[1].label, "with a label")
    t.ok(not node.inspect("chest_9"), "an unknown block is an error")
  end)

  t.it("an access point (a terminal's chests) sends its input into the network", function()
    local chests, api_for = new_world()
    local node = new_node(api_for("a"), { chest_1 = "input", chest_2 = "port" },
      function() return 0 end)
    local sent = {}
    node.deposit = function(items)
      sent[#sent + 1] = items
      return { moved = 0 }
    end
    node.round()
    t.eq(node.kind(), "access", "no storage chests, no crafter")
    t.eq(count(chests.a_port, "iron"), 50, "the input went into the port")
    t.eq(sent[1] and sent[1].iron, 50, "and the controller was asked to carry it home")
    t.eq(node.report().kind, "access")
  end)

  t.it("a crafting-only node sends results home through its port", function()
    local chests, api_for = new_world()
    local now = 0
    local node = new_node(api_for("a"), { chest_1 = "machine", chest_2 = "port" },
      function() return now end)
    node.round()
    local sent = {}
    node.deposit = function(items)
      sent[#sent + 1] = items
      return { moved = 0 }
    end
    local moved = assert(node.retrieve("chest_1"))
    t.eq(moved, 50, "the machine block emptied into the port")
    t.eq(count(chests.a_port, "iron"), 50)
    t.eq(sent[1].iron, 50, "and the controller was asked to carry them home")
    node.flush_port()
    t.eq(#sent, 2, "what still waits in the port is sent again")
    node.flush_port()
    t.eq(#sent, 2, "but not every round")
  end)

  t.it("a node with storage empties a machine block into its storage", function()
    local chests, api_for = new_world()
    -- chest_1 is a machine holding 8 dirt (a result), chest_3 the storage it goes to.
    local roles = { chest_1 = "machine", chest_2 = "port", chest_3 = "storage" }
    local node = new_node(api_for("b"), roles, function() return 0 end)
    node.round()
    t.eq(node.retrieve("chest_1", 2), 0, "only slot 2 (empty): the dirt in slot 1 stays")
    t.eq(count(chests.b_store, "dirt"), 8)
    local moved = assert(node.retrieve("chest_1"))
    t.eq(moved, 8, "the machine block emptied")
    t.eq(count(chests.b_out, "dirt"), 8, "into the storage chest")
    t.eq(count(chests.b_store, "dirt"), 0)
  end)

  t.it("a deposit crossing starts in one port and ends in the other", function()
    local w = setup()
    w.ports.pair("a", "chest_2", w.node_a.proxy())
    w.ports.pair("b", "chest_2", w.node_b.proxy())
    w.report()
    -- The pairing markers may still be in the ports.
    local before, before_b = count(w.chests.a_port, "iron"), count(w.chests.b_port, "iron")
    w.chests.a_port[9] = { name = "iron", count = 5 }
    local result = assert(w.ports.transfer(w.hub.nodes.a, w.hub.nodes.b, "iron", 5, nil,
      { deposit = true }))
    t.eq(result.moved, 5)
    t.eq(count(w.chests.a_port, "iron"), before)
    t.eq(count(w.chests.b_port, "iron") - before_b, 5,
      "left in b's port for its next round to sort")
    t.eq(count(w.chests.b_out, "iron"), 0)
  end)

  t.it("pairing looks for the marker item itself, not any chest that filled", function()
    local w = setup()
    local proxy = w.node_a.proxy()
    local marker = proxy.push_marker
    proxy.push_marker = function(port)
      w.chests.farm[1] = { name = "wheat", count = 9 } -- the farm fills meanwhile
      return marker(port)
    end
    t.eq(w.ports.pair("a", "chest_2", proxy), "chest_10")
    proxy.push_marker = function(port)
      w.chests.farm[2] = { name = "iron", count = 1 } -- the same item: can't tell
      return marker(port)
    end
    w.ports.unpair("a", "chest_2")
    local found, err = w.ports.pair("a", "chest_2", proxy)
    t.eq(found, nil)
    t.ok(err:find("candidates"), err)
  end)

  t.it("a chest already paired to one port is never paired to another", function()
    local w = setup()
    t.eq(w.ports.pair("a", "chest_2", w.node_a.proxy()), "chest_10")
    t.eq(w.ports.pair("b", "chest_2", w.node_b.proxy()), "chest_11")
    local taken = {}
    for _, main in pairs(w.config.ports) do
      t.ok(not taken[main], "each chest pairs once")
      taken[main] = true
    end
  end)

  t.it("a crossing that never reaches the node's side drops the wrong pairing", function()
    local w = setup()
    w.ports.pair("a", "chest_2", w.node_a.proxy())
    w.config.ports["b/chest_2"] = "chest_12" -- wrongly paired to the farm chest
    w.report()
    local _, err = w.hub.request("iron", 5)
    t.ok(err and err:find("wrong chest"), tostring(err))
    t.eq(w.config.ports["b/chest_2"], nil, "paired again on the next report")
    t.eq(count(w.chests.farm, "iron"), 5, "the log says where the items went")
  end)
end

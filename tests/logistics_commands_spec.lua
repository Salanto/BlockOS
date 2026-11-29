-- The short logistics commands: get (from stock, the rest made), recipe and machines.
return function(t)
  local IRON = "minecraft:iron_ingot"

  -- A connection that answers request and order like a hub, and records the calls.
  local function fake_hub(stock, can_make)
    local calls = {}
    local connection = { describe = "test" }
    function connection.call(op, args)
      calls[#calls + 1] = { op = op, args = args }
      if op == "request" then
        if stock == 0 then
          return nil, "none in storage"
        end
        local moved = math.min(stock, args.count)
        stock = stock - moved
        return { moved = moved, output = "chest_out", node = "store-a" }
      elseif op == "order" and args.preview then
        return { preview = { count = args.count, label = "Iron Ingot",
          make = { [IRON] = args.count }, use = {},
          missing = can_make and {} or { ["minecraft:raw_iron"] = 1 }, ok = can_make } }
      elseif op == "order" then
        return { order = 7, count = args.count, label = "Iron Ingot", node = "smeltery" }
      end
      return nil, "unknown op " .. op
    end
    return connection, calls
  end

  local function ops(calls)
    local list = {}
    for _, call in ipairs(calls) do
      list[#list + 1] = call.op .. (call.args and call.args.preview and "?" or "")
    end
    return table.concat(list, " ")
  end

  t.it("get: all in stock comes now, nothing is made", function()
    local cli = t.fresh_import()("logistics_craft_cli")
    local connection, calls = fake_hub(50, true)
    cli.get({ "get", IRON, "10" }, function() return connection end)
    t.eq(ops(calls), "request")
    t.eq(calls[1].args.count, 10)
  end)

  t.it("get: the rest is made after a yes, delivered where the stock went", function()
    local cli = t.fresh_import()("logistics_craft_cli")
    local connection, calls = fake_hub(4, true)
    t.with_input(function()
      cli.get({ "get", IRON, "10" }, function() return connection end)
    end, { { "wait", 0.2 }, { "paste", "y" }, { "key", keys.enter } })
    t.eq(ops(calls), "request order? order")
    t.eq(calls[2].args.count, 6, "only what was missing")
    t.eq(calls[3].args.output, "chest_out", "made items go to the same output")
  end)

  t.it("get: --yes and -y skip the question; nothing in stock is fine", function()
    for _, flag in ipairs({ "--yes", "-y" }) do
      local cli = t.fresh_import()("logistics_craft_cli")
      local connection, calls = fake_hub(0, true)
      cli.get({ "get", IRON, "3", flag }, function() return connection end)
      t.eq(ops(calls), "request order? order")
      t.eq(calls[3].args.count, 3)
    end
  end)

  t.it("get: what cannot be made is not ordered", function()
    local cli = t.fresh_import()("logistics_craft_cli")
    local connection, calls = fake_hub(2, false)
    cli.get({ "get", IRON, "5", "--yes" }, function() return connection end)
    t.eq(ops(calls), "request order?", "previewed, never placed")
  end)

  t.it("get: a no places nothing", function()
    local cli = t.fresh_import()("logistics_craft_cli")
    local connection, calls = fake_hub(0, true)
    t.with_input(function()
      cli.get({ "get", IRON, "2" }, function() return connection end)
    end, { { "wait", 0.2 }, { "paste", "n" }, { "key", keys.enter } })
    t.eq(ops(calls), "request order?")
  end)

  t.it("recipe and machines need a crafting node and say so", function()
    local cli = t.fresh_import()("logistics_craft_cli")
    -- Neither raises without logistics-crafter running here; both print a hint.
    t.ok(pcall(cli.recipe, { "recipe", IRON }))
    t.ok(pcall(cli.machines, { "machines", "scan" }, function() return nil end))
  end)
  t.it("an inventory card suggests a label and builds a filter from the contents", function()
    local tool = t.fresh_import()("logistics_tool")
    local mostly_iron = { total = 100, kinds = 2, items = {
      { item = IRON, label = "Iron Ingot", count = 90 },
      { item = "minecraft:gold_ingot", label = "Gold Ingot", count = 10 } } }
    t.eq(tool.suggest_label(mostly_iron), "Iron Ingot", "the main item")
    local create = { total = 30, kinds = 3, items = {
      { item = "create:zinc_ingot", label = "Zinc Ingot", count = 10 },
      { item = "create:brass_ingot", label = "Brass Ingot", count = 10 },
      { item = "create:andesite_alloy", label = "Andesite Alloy", count = 10 } } }
    t.eq(tool.suggest_label(create), "create items", "one mod")
    t.eq(tool.suggest_label({ total = 0, items = {} }), nil)
    t.ok(tool.describe_contents(mostly_iron):find("90 Iron Ingot, 10 Gold Ingot", 1, true))
    t.eq(tool.describe_contents({ items = {} }), "Empty.")
    t.ok(tool.describe_contents(create, 1):find("+2 more", 1, true))
    local filter = tool.filter_from({ { item = IRON }, { item = "minecraft:gold_ingot" },
      { mod = "create" } }, { [1] = true, [3] = true })
    t.eq(table.concat(filter, " "), IRON .. " create:*")
  end)
  t.it("the move log says when, where and why", function()
    local import = t.fresh_import()
    import("roles").env.is_joined = function() return false end
    import("logistics_alarms").env.broadcast = function() end
    local hub = import("logistics_hub").new({ config = {}, save = function() return true end })
    local PINK = "minecraft:pink_dye"
    hub.update("storage-color", { totals = { [PINK] = { count = 5, label = "Pink Dye" } },
      poll_seconds = 1000, blocks = {
        { handle = "chest_1", label = "Pink Dye", role = "storage", hold = true },
        { handle = "chest_2", label = "spare", role = "storage" },
        { handle = "chest_3", label = "input", role = "input" } },
      moves = {
        { from = "chest_1", to = "chest_2", item = PINK, count = 5 },
        { from = "chest_3", to = "chest_2", item = PINK, count = 2 } } }, {})
    t.eq(hub.moves[1].why, "out of a hold chest")
    t.eq(hub.moves[2].why, "sorted from an input")
    t.ok(hub.moves[1].at, "with the time")
    local line = import("logistics_tool").describe_move(hub.moves[1])
    t.ok(line:find("5 Pink Dye  storage-color: Pink Dye -> spare (out of a hold chest)", 1,
      true), line)
  end)
  t.it("the Storage list says what a chest is in 8 characters, pairing included", function()
    local tool = t.fresh_import()("logistics_tool")
    t.eq(tool.role_text({ role = "port", port = "paired" }), "port ok")
    t.eq(tool.role_text({ role = "port", port = "pairing" }), "pairing")
    t.eq(tool.role_text({ role = "output", pos = { x = 1, y = 2, z = 3 } }), "depot")
    t.eq(tool.role_text({ role = "storage", hold = true }), "hold")
    t.eq(tool.role_text({ role = "storage" }), "storage")
    for _, text in ipairs({ "port ok", "pairing", "depot", "storage", "machine", "recycle" }) do
      t.ok(#text <= 8, text)
    end
  end)
end

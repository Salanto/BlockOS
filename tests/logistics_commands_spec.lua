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
end

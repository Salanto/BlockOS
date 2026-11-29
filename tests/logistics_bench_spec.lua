-- The workbench (logistics-agent): patterns from the grid, and crafting a full set from the
-- inbox into the outbox, against a stub crafty turtle (CraftOS-PC has no turtles).
return function(t)
  local PLANKS, COBBLE = "minecraft:oak_planks", "minecraft:cobblestone"
  local IRON, REDSTONE = "minecraft:iron_ingot", "minecraft:redstone"
  local PISTON = "minecraft:piston"
  -- A piston, row by row: planks x3 / cobble, iron, cobble / cobble, redstone, cobble.
  local PISTON_GRID = { PLANKS, PLANKS, PLANKS, COBBLE, IRON, COBBLE, COBBLE, REDSTONE, COBBLE }
  local GRID = { 1, 2, 3, 5, 6, 7, 9, 10, 11 }

  -- A crafty turtle with 16 slots, a chest above (inbox) and below (outbox). craft() makes a
  -- piston when the grid holds exactly the piston pattern and nothing is outside it.
  local function stub_world()
    local world = { slots = {}, selected = 1, inbox = {}, outbox = {} }
    local api = {}
    local function stack(slot)
      return world.slots[slot]
    end
    function api.select(slot)
      world.selected = slot
      return true
    end
    function api.getItemCount(slot)
      return stack(slot) and stack(slot).count or 0
    end
    function api.getItemDetail(slot)
      local found = stack(slot or world.selected)
      return found and { name = found.name, count = found.count, displayName = found.name }
    end
    local function first_free(from)
      for offset = 0, 15 do
        local slot = (from - 1 + offset) % 16 + 1
        if not stack(slot) then
          return slot
        end
      end
      return nil
    end
    function api.suckUp()
      local taken = table.remove(world.inbox, 1)
      if not taken then
        return false
      end
      local slot = first_free(world.selected)
      if not slot then
        table.insert(world.inbox, 1, taken)
        return false
      end
      world.slots[slot] = taken
      return true
    end
    local function drop(into)
      local found = stack(world.selected)
      if not found then
        return false
      end
      into[#into + 1] = found
      world.slots[world.selected] = nil
      return true
    end
    function api.dropUp()
      return drop(world.inbox)
    end
    function api.dropDown()
      return drop(world.outbox)
    end
    function api.transferTo(slot, count)
      local from = stack(world.selected)
      local to = stack(slot)
      if not from or (to and to.name ~= from.name) then
        return false
      end
      count = math.min(count or from.count, from.count)
      world.slots[slot] = { name = from.name, count = (to and to.count or 0) + count }
      from.count = from.count - count
      if from.count == 0 then
        world.slots[world.selected] = nil
      end
      return true
    end
    function api.craft()
      for slot = 1, 16 do
        local is_grid = false
        for _, grid_slot in ipairs(GRID) do
          is_grid = is_grid or grid_slot == slot
        end
        if not is_grid and stack(slot) then
          return false, "slots outside the grid must be empty"
        end
      end
      for position, slot in ipairs(GRID) do
        local found = stack(slot)
        if not found or found.name ~= PISTON_GRID[position] then
          return false, "no matching recipe"
        end
      end
      for _, slot in ipairs(GRID) do
        world.slots[slot] = nil
      end
      world.slots[world.selected] = { name = PISTON, count = 1 }
      return true
    end
    world.api = api
    world.chest = { list = function()
      local listing = {}
      for index, found in ipairs(world.inbox) do
        listing[index] = { name = found.name, count = found.count }
      end
      return listing
    end }
    return world
  end

  local function lay_out(world)
    for position, slot in ipairs(GRID) do
      world.slots[slot] = { name = PISTON_GRID[position], count = 1 }
    end
  end

  t.it("teaching reads the grid, crafts once and keeps the pattern", function()
    local bench = t.fresh_import()("logistics_bench")
    local world = stub_world()
    lay_out(world)
    local recipe = assert(bench.teach(world.api))
    t.eq(recipe.output, PISTON)
    t.eq(recipe.makes, 1)
    t.eq(recipe.pattern[1], PLANKS)
    t.eq(recipe.pattern[5], IRON)
    t.eq(world.outbox[1].name, PISTON, "the result went into the chest below")
    local needs = bench.needs(recipe.pattern)
    t.eq(needs[COBBLE], 4)
    t.eq(needs[PLANKS], 3)
  end)

  t.it("teaching refuses a grid that is not one set", function()
    local bench = t.fresh_import()("logistics_bench")
    local world = stub_world()
    t.ok(not bench.read_grid(world.api), "empty")
    world.slots[4] = { name = PLANKS, count = 1 }
    local _, err = bench.read_grid(world.api)
    t.ok(err:find("not part of the grid"), err)
    world.slots[4] = nil
    world.slots[1] = { name = PLANKS, count = 2 }
    _, err = bench.read_grid(world.api)
    t.ok(err:find("exactly one"), err)
  end)

  local function piston_recipe(bench)
    local pattern = {}
    for position, item in ipairs(PISTON_GRID) do
      pattern[position] = item
    end
    return { [PISTON] = { pattern = pattern, makes = 1 } }, bench
  end

  t.it("a full set in the inbox is crafted into the outbox; extras go back", function()
    local bench = t.fresh_import()("logistics_bench")
    local recipes = piston_recipe(bench)
    local world = stub_world()
    world.inbox = { { name = COBBLE, count = 4 }, { name = PLANKS, count = 5 },
      { name = REDSTONE, count = 1 }, { name = IRON, count = 1 } }
    local output, made = bench.round(world.api, world.chest, recipes)
    t.eq(output, PISTON)
    t.eq(made, 1)
    t.eq(world.outbox[1].name, PISTON)
    local back = 0
    for _, found in ipairs(world.inbox) do
      t.eq(found.name, PLANKS, "only the spare planks went back")
      back = back + found.count
    end
    t.eq(back, 2)
    for slot = 1, 16 do
      t.eq(world.slots[slot], nil, "the turtle ends empty")
    end
  end)

  t.it("half a set waits in the inbox untouched", function()
    local bench = t.fresh_import()("logistics_bench")
    local recipes = piston_recipe(bench)
    local world = stub_world()
    world.inbox = { { name = COBBLE, count = 4 }, { name = PLANKS, count = 3 } }
    t.eq(bench.round(world.api, world.chest, recipes), nil)
    t.eq(#world.inbox, 2, "nothing pulled in")
    t.eq(#world.outbox, 0)
  end)
end

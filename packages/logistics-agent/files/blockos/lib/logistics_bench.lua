--- The workbench: a crafty turtle that crafts grid recipes for its node.
--
-- To its node the workbench is just a machine: two chests with the role "machine", the
-- inbox above the turtle and the outbox below. The node's crafter feeds one set of
-- ingredients into the inbox, waits for the result in the outbox and takes it out, like
-- any Create machine (a step recipe, taught on the node by example). The turtle crafts
-- whenever the inbox holds a complete set for one of its patterns: it pulls the set in,
-- lays it out on its 3x3 grid, puts back anything extra, crafts and drops the result into
-- the outbox. Nothing goes over the network.
--
-- Patterns are taught on the turtle by laying one set out on the grid (`bench teach`).
-- This is the second exception to the read-only turtle rule (after turtle-remote): the
-- workbench selects, sucks, drops, moves items between its slots and crafts, and nothing
-- else (it never moves or digs).
--
-- Pure: the turtle API and the inbox chest are passed in (tests use stubs).
-- @module logistics_bench

local logistics = import("logistics")

local logistics_bench = {}

--- The turtle slots of the 3x3 crafting grid, row by row.
logistics_bench.GRID = { 1, 2, 3, 5, 6, 7, 9, 10, 11 }
--- Where the taught patterns are kept.
logistics_bench.FILE = "etc/blockos/bench-recipes"
--- Turtles have 16 slots.
logistics_bench.SLOTS = 16

local IS_GRID = {}
for _, slot in ipairs(logistics_bench.GRID) do
  IS_GRID[slot] = true
end

local function key_of(detail)
  return detail and logistics.item_key(detail) or nil
end

--- The pattern laid out on the grid: [grid position 1..9] = item key.
-- @tparam table turtle_api
-- @treturn[1] table pattern
-- @treturn[2] nil
-- @treturn[2] string why not
function logistics_bench.read_grid(turtle_api)
  local pattern, any = {}, false
  for slot = 1, logistics_bench.SLOTS do
    local detail = turtle_api.getItemDetail(slot, true)
    if detail and not IS_GRID[slot] then
      return nil, "slot " .. slot .. " is not part of the grid: empty it first"
    end
    if detail then
      if detail.count ~= 1 then
        return nil, "put exactly one item in each grid slot (slot " .. slot .. " has "
          .. detail.count .. ")"
      end
      for position, grid_slot in ipairs(logistics_bench.GRID) do
        if grid_slot == slot then
          pattern[position] = key_of(detail)
        end
      end
      any = true
    end
  end
  if not any then
    return nil, "the grid is empty: lay out one set of the recipe first"
  end
  return pattern
end

--- What one craft takes: [item key] = count.
-- @tparam table pattern
-- @treturn table
function logistics_bench.needs(pattern)
  local needs = {}
  for position = 1, 9 do
    local item = pattern[position]
    if item then
      needs[item] = (needs[item] or 0) + 1
    end
  end
  return needs
end

-- [item key] = count from a chest listing (list() with details where they matter).
local function counts_of(listing)
  local counts = {}
  for _, stack in pairs(listing or {}) do
    local key = logistics.item_key(stack)
    counts[key] = (counts[key] or 0) + stack.count
  end
  return counts
end

--- Which pattern the inbox holds a complete set for, if any (the first by output name).
-- @tparam table recipes [output] = { pattern, makes }
-- @tparam table listing The inbox's list().
-- @treturn string|nil the output
function logistics_bench.ready(recipes, listing)
  local counts = counts_of(listing)
  local outputs = {}
  for output in pairs(recipes) do
    outputs[#outputs + 1] = output
  end
  table.sort(outputs)
  for _, output in ipairs(outputs) do
    local is_full = true
    for item, count in pairs(logistics_bench.needs(recipes[output].pattern)) do
      if logistics.count_of(counts, item) < count then
        is_full = false
      end
    end
    if is_full then
      return output
    end
  end
  return nil
end

local function free_slot(turtle_api, avoid_grid)
  for slot = 1, logistics_bench.SLOTS do
    if turtle_api.getItemCount(slot) == 0 and not (avoid_grid and IS_GRID[slot]) then
      return slot
    end
  end
  return nil
end

local function key_in(turtle_api, slot)
  return key_of(turtle_api.getItemDetail(slot, true))
end

-- Empty every slot into the chest above (the inbox): what is not used goes back.
local function return_all(turtle_api, only_outside_grid)
  for slot = 1, logistics_bench.SLOTS do
    if turtle_api.getItemCount(slot) > 0 and not (only_outside_grid and IS_GRID[slot]) then
      turtle_api.select(slot)
      turtle_api.dropUp()
    end
  end
end

-- Lay the pattern out: each grid slot ends with exactly one of its item, everything else
-- outside the grid.
local function arrange(turtle_api, pattern)
  -- First clear the grid of anything in the wrong place or too much of it.
  for position, slot in ipairs(logistics_bench.GRID) do
    local count = turtle_api.getItemCount(slot)
    if count > 0 then
      local keep = (key_in(turtle_api, slot) == pattern[position]) and 1 or 0
      if count > keep then
        local target = free_slot(turtle_api, true)
        if not target then
          return false
        end
        turtle_api.select(slot)
        turtle_api.transferTo(target, count - keep)
      end
    end
  end
  -- Then fill each grid slot that still needs its item from outside the grid.
  for position, slot in ipairs(logistics_bench.GRID) do
    local want = pattern[position]
    if want and turtle_api.getItemCount(slot) == 0 then
      local moved = false
      for source = 1, logistics_bench.SLOTS do
        local is_spare = not IS_GRID[source] and turtle_api.getItemCount(source) > 0
        if not moved and is_spare and logistics.item_matches(key_in(turtle_api, source), want) then
          turtle_api.select(source)
          moved = turtle_api.transferTo(slot, 1)
        end
      end
      if not moved then
        return false
      end
    end
  end
  return true
end

--- Craft one set from the inbox: pull everything in, lay out the pattern, put back what is
-- not needed, craft, drop the result into the outbox.
-- @tparam table turtle_api
-- @tparam table recipe { pattern, makes }
-- @treturn[1] number how many came out
-- @treturn[2] nil
-- @treturn[2] string why not (everything went back into the inbox)
function logistics_bench.craft_once(turtle_api, recipe)
  turtle_api.select(1)
  local pulled = true
  while pulled and free_slot(turtle_api, false) do
    pulled = turtle_api.suckUp() -- one of the inbox's stacks per call
  end
  if not arrange(turtle_api, recipe.pattern) then
    return_all(turtle_api, false)
    return nil, "could not lay out the pattern"
  end
  return_all(turtle_api, true) -- only the set stays, so crafting may run
  local result_slot = free_slot(turtle_api, true)
  turtle_api.select(result_slot or 16)
  local ok, err = turtle_api.craft(1)
  if not ok then
    return_all(turtle_api, false)
    return nil, "crafting failed: " .. tostring(err)
  end
  local made = 0
  for slot = 1, logistics_bench.SLOTS do
    local count = turtle_api.getItemCount(slot)
    if count > 0 then
      turtle_api.select(slot)
      if turtle_api.dropDown() then
        made = made + count
      end
    end
  end
  turtle_api.select(1)
  return made
end

--- Teach a pattern: one set lies on the grid; craft it once to learn the result, which
-- goes into the outbox.
-- @tparam table turtle_api
-- @treturn[1] table { output, makes, pattern }
-- @treturn[2] nil
-- @treturn[2] string why not
function logistics_bench.teach(turtle_api)
  local pattern, err = logistics_bench.read_grid(turtle_api)
  if not pattern then
    return nil, err
  end
  turtle_api.select(16)
  local ok, craft_error = turtle_api.craft(1)
  if not ok then
    return nil, "that is not a recipe: " .. tostring(craft_error)
  end
  local result = turtle_api.getItemDetail(16, true)
  if not result then
    return nil, "nothing came out"
  end
  turtle_api.dropDown()
  turtle_api.select(1)
  return { output = key_of(result), makes = result.count, pattern = pattern,
    label = result.displayName }
end

--- One round of the workbench service: craft if the inbox holds a full set.
-- @tparam table turtle_api
-- @tparam table inbox The chest above (a peripheral with list()).
-- @tparam table recipes [output] = { pattern, makes }
-- @treturn[1] string|nil what was crafted
-- @treturn[1] number|nil how many
-- @treturn[2] nil
-- @treturn[2] string what went wrong
function logistics_bench.round(turtle_api, inbox, recipes)
  local output = logistics_bench.ready(recipes, inbox.list())
  if not output then
    return nil
  end
  local made, err = logistics_bench.craft_once(turtle_api, recipes[output])
  if not made then
    return nil, err
  end
  return output, made
end

return logistics_bench

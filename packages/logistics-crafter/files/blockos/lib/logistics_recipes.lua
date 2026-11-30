--- Crafting recipes of a logistics node: a sequence of steps run against machines on
-- the node's storage network (blocks with the role "machine": Create basins, depots,
-- presses' input chests, ...).
--
-- A recipe (kept in /etc/blockos/logistics-recipes, by result item):
--   { item, makes = 1, retries = 3, scrap = { item... }, steps = {
--       { kind = "supply", item, count, to, slot? },       -- storage -> machine block
--                                                          -- (slot: e.g. a furnace's fuel)
--       { kind = "wait", item, count, at, timeout },       -- until it shows up there
--       { kind = "retrieve", from },                       -- that block -> storage
--   } }
-- keeps = { item... }: items that stay in the machine (an AE2 inscriber's press). They are
-- never supplied or counted as ingredients, a run only goes to a machine holding them, and
-- emptying the machine leaves them in.
-- An attempt fails when a wait times out or one of the recipe's scrap items turns up
-- where the result is awaited (Create's sequenced assembly can fail into scrap; its
-- in-between items are fine). The machine blocks are then emptied into storage and the steps
-- start again, up to `retries` times.
--
-- A block may be a machine group instead ("@mixers", "@presses:2"): each run takes a
-- free station of it (see logistics_crafter).
--
-- Pure functions over plain tables (tested without hardware).
-- @module logistics_recipes

local logistics = import("logistics")

local logistics_recipes = {}

logistics_recipes.KINDS = { supply = true, wait = true, retrieve = true }
logistics_recipes.DEFAULT_RETRIES = 3
logistics_recipes.DEFAULT_TIMEOUT = 30
logistics_recipes.MIN_TIMEOUT = 5
logistics_recipes.MAX_STEPS = 16

local ITEM_PATTERN = "^[%w_%-%.]+:[%w_%-%./]+$"

local function is_item(text)
  return type(text) == "string" and text:match(ITEM_PATTERN) ~= nil
end

local function is_block(text)
  return type(text) == "string" and text ~= "" and #text <= 64
end

local function positive(number)
  number = tonumber(number)
  return number and number >= 1 and math.floor(number) or nil
end

--- Check one step and clean it.
-- @treturn[1] table
-- @treturn[2] nil
-- @treturn[2] string error message
function logistics_recipes.clean_step(step)
  if type(step) ~= "table" or not logistics_recipes.KINDS[step.kind] then
    return nil, "a step is supply, wait or retrieve"
  end
  if step.kind == "supply" then
    if not (is_item(step.item) and positive(step.count) and is_block(step.to)) then
      return nil, "supply needs an item id, a count and a machine"
    end
    return { kind = "supply", item = step.item, count = positive(step.count), to = step.to,
      slot = positive(step.slot) }
  elseif step.kind == "wait" then
    if not (is_item(step.item) and positive(step.count) and is_block(step.at)) then
      return nil, "wait needs an item id, a count and the block it appears in"
    end
    local timeout = math.max(logistics_recipes.MIN_TIMEOUT,
      positive(step.timeout) or logistics_recipes.DEFAULT_TIMEOUT)
    return { kind = "wait", item = step.item, count = positive(step.count), at = step.at,
      timeout = timeout }
  end
  if not is_block(step.from) then
    return nil, "retrieve needs the block to empty"
  end
  -- slot: only that slot (a furnace's output), so unfinished input and fuel stay in.
  return { kind = "retrieve", from = step.from, slot = positive(step.slot) }
end

--- Check a whole recipe and clean it.
-- @treturn[1] table
-- @treturn[2] nil
-- @treturn[2] string error message
function logistics_recipes.clean(recipe)
  if type(recipe) ~= "table" or not is_item(recipe.item) then
    return nil, "a recipe needs the item id it makes"
  end
  if recipe.cell ~= nil then
    return logistics_recipes.clean_cell(recipe)
  end
  local steps = {}
  -- Ready = a wait, then a retrieve: what comes out is only counted when it is retrieved,
  -- so a recipe that never retrieves would craft on and on.
  local has_wait, retrieves_after_wait = false, false
  for index, step in ipairs(recipe.steps or {}) do
    local clean, err = logistics_recipes.clean_step(step)
    if not clean then
      return nil, "step " .. index .. ": " .. err
    end
    if clean.kind == "wait" then
      has_wait, retrieves_after_wait = true, false
    elseif clean.kind == "retrieve" and has_wait then
      retrieves_after_wait = true
    end
    steps[#steps + 1] = clean
  end
  if #steps > logistics_recipes.MAX_STEPS then
    return nil, "at most " .. logistics_recipes.MAX_STEPS .. " steps"
  end
  local scrap = {}
  for _, item in ipairs(recipe.scrap or {}) do
    if not is_item(item) then
      return nil, "scrap items are item ids: " .. tostring(item)
    end
    scrap[#scrap + 1] = item
  end
  local keeps = {}
  for _, item in ipairs(recipe.keeps or {}) do
    if not is_item(item) then
      return nil, "items that stay in the machine are item ids: " .. tostring(item)
    end
    keeps[#keeps + 1] = item
  end
  return {
    item = recipe.item,
    makes = positive(recipe.makes) or 1,
    retries = math.max(0,
      math.floor(tonumber(recipe.retries) or logistics_recipes.DEFAULT_RETRIES)),
    scrap = scrap,
    keeps = #keeps > 0 and keeps or nil,
    steps = steps,
    is_ready = retrieves_after_wait or nil,
  }
end

--- Is an item one the recipe keeps in its machine?
-- @tparam table recipe
-- @tparam string item an item key
-- @treturn boolean
function logistics_recipes.is_kept(recipe, item)
  for _, kept in ipairs(recipe.keeps or {}) do
    if logistics.item_matches(item, kept) then
      return true
    end
  end
  return false
end

--- What keeps a recipe from running, in words (nil when it is ready).
-- @tparam table recipe a cleaned recipe
-- @treturn string|nil
function logistics_recipes.not_ready_reason(recipe)
  if recipe.is_ready then
    return nil
  end
  local last_wait = nil
  for index, step in ipairs(recipe.steps or {}) do
    if step.kind == "wait" then
      last_wait = index
    end
  end
  if not last_wait then
    return "add a wait step: what the machine makes and where it shows up"
  end
  return "add a retrieve step after the wait: results only count once they are taken out"
end

--- A cell recipe (logistics_cells): what one run puts into the cell and what comes out;
-- no steps. A producer's recipe has no inputs.
--   { item, makes = 1, cell = "<cell name>", inputs = { [item] = count }, timeout? }
-- @treturn[1] table
-- @treturn[2] nil
-- @treturn[2] string error message
function logistics_recipes.clean_cell(recipe)
  if type(recipe.cell) ~= "string" or recipe.cell == "" then
    return nil, "a cell recipe names its cell"
  end
  local inputs = {}
  for item, count in pairs(type(recipe.inputs) == "table" and recipe.inputs or {}) do
    if not is_item(item) or not positive(count) then
      return nil, "inputs are item ids with a count: " .. tostring(item)
    end
    inputs[item] = positive(count)
  end
  return {
    item = recipe.item,
    makes = positive(recipe.makes) or 1,
    cell = recipe.cell,
    inputs = inputs,
    timeout = positive(recipe.timeout),
    retries = 0,
    scrap = {},
    steps = {},
    is_ready = true,
  }
end

--- An empty recipe to add steps to by hand.
function logistics_recipes.new(item)
  return { item = item, makes = 1, retries = logistics_recipes.DEFAULT_RETRIES, scrap = {},
    steps = {} }
end

--- Every block a recipe uses (emptied after a failed attempt).
-- @treturn {string...}
function logistics_recipes.blocks(recipe)
  local seen, blocks = {}, {}
  for _, step in ipairs(recipe.steps) do
    local block = step.to or step.at or step.from
    if block and not seen[block] then
      seen[block] = true
      blocks[#blocks + 1] = block
    end
  end
  return blocks
end

--- Ingredients one run needs: [item] = count.
function logistics_recipes.ingredients(recipe)
  local needs = {}
  for item, count in pairs(recipe.inputs or {}) do
    needs[item] = count
  end
  for _, step in ipairs(recipe.steps) do
    if step.kind == "supply" and not logistics_recipes.is_kept(recipe, step.item) then
      needs[step.item] = (needs[step.item] or 0) + step.count
    end
  end
  return needs
end

--- Does a block's content mean the attempt failed? Only the recipe's scrap items
-- count: machines hold in-between items while they work.
-- @tparam table recipe
-- @tparam table contents [item] = count, of the block the result is awaited in
-- @treturn string|nil the scrap item found
function logistics_recipes.failed_item(recipe, contents)
  for _, item in ipairs(recipe.scrap) do
    if logistics.count_of(contents, item) > 0 then
      return item
    end
  end
  return nil
end

--- How many runs make at least `count` items.
function logistics_recipes.runs_for(recipe, count)
  return math.max(1, math.ceil(count / math.max(1, recipe.makes)))
end

------------------------------------------------------------------------------
-- Teaching: a draft recipe from what a player did at the machines
------------------------------------------------------------------------------

--- Turn observations into a draft recipe.
-- @tparam string item The result.
-- @tparam table seen
--   supplies  [block] = { [item] = most seen added at once }
--   order     optional { { block, item }... } in the order the player supplied them
--   result    { block, count, seconds } where the result first appeared, or nil
-- @treturn[1] table recipe (cleaned)
-- @treturn[2] nil
-- @treturn[2] string error message
function logistics_recipes.draft(item, seen)
  if not seen.result then
    return nil, "the result never showed up in a machine; nothing to learn"
  end
  local steps = {}
  local order = seen.order
  if not order then
    -- No order known: by block, then item id.
    order = {}
    local blocks = {}
    for block in pairs(seen.supplies or {}) do
      blocks[#blocks + 1] = block
    end
    table.sort(blocks)
    for _, block in ipairs(blocks) do
      local items = {}
      for ingredient in pairs(seen.supplies[block]) do
        items[#items + 1] = ingredient
      end
      table.sort(items)
      for _, ingredient in ipairs(items) do
        order[#order + 1] = { block = block, item = ingredient }
      end
    end
  end
  for _, entry in ipairs(order) do
    local count = (seen.supplies[entry.block] or {})[entry.item]
    if entry.item ~= item and count then
      steps[#steps + 1] = { kind = "supply", item = entry.item, count = count, to = entry.block }
    end
  end
  if #steps == 0 then
    return nil, "no ingredients went into a machine; nothing to learn"
  end
  local result = seen.result
  -- Room for a slow machine: three times as long as it took, at least the minimum.
  local timeout = math.max(logistics_recipes.MIN_TIMEOUT, math.ceil(result.seconds * 3))
  steps[#steps + 1] = { kind = "wait", item = item, count = result.count, at = result.block,
    timeout = timeout }
  steps[#steps + 1] = { kind = "retrieve", from = result.block }
  return logistics_recipes.clean({ item = item, makes = result.count, steps = steps })
end

--- One line per step, for people.
function logistics_recipes.describe_step(step)
  if step.kind == "supply" then
    local slot = step.slot and (" slot " .. step.slot) or ""
    return string.format("supply %d %s -> %s%s", step.count, step.item, step.to, slot)
  elseif step.kind == "wait" then
    return string.format("wait for %d %s in %s (%ds)", step.count, step.item, step.at,
      step.timeout)
  end
  if step.slot then
    return string.format("retrieve slot %d of %s", step.slot, step.from)
  end
  return "retrieve everything from " .. step.from
end

return logistics_recipes

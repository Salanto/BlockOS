--- Cells: machines BlockOS does not drive, behind an inbox and an outbox.
--
-- A cell is any build that takes items in and gives items out: a row of furnaces behind
-- a funnel, three Create mixers fed by belts, a player's own sand-and-dye line. The node
-- puts one run's inputs into the cell's inbox and takes whatever comes out of its outbox;
-- the mod's own transport does everything in between. A producer is a cell with only an
-- outbox (a cobblestone generator, a farm), optionally switched on by redstone while
-- something is wanted.
--
--   bulk  one input per run (furnaces, crushers): runs of different recipes may share it
--   kit   several inputs per run (basins, alloy smelters): one recipe at a time, each run
--         fed as a whole set, so two recipes never mix in one machine
--
-- A cell may have several feed chests instead of one inbox (`feeds`: item -> chest), like
-- an assembly line whose deployers each have their own chest; items without one go to the
-- inbox. Places in the world (water, a Mana Pool, a belt line) are cells too: the node never
-- sees what is in between, only the chests around it.
--
-- What comes out is credited to the oldest open run for that item (first in, first out).
-- Items no run waits for (byproducts, lucky extras) simply go to storage.
--
-- How many runs a cell takes at once is learned: it starts at 1 and grows by one each
-- time output arrives while it was full, up to its ceiling; a stall halves it. A cell that
-- gives nothing for twice its learned run time (the recipe's timeout until learned)
-- stalls; after STALLS stalls in a row its runs fail and the inbox is emptied into storage.
-- @module logistics_cells

local logistics = import("logistics")

local logistics_cells = {}

--- The most runs one cell takes at once.
logistics_cells.MAX_SLOTS = 64
--- Stalls in a row before a cell's runs fail.
logistics_cells.STALLS = 3
--- Seconds a run may take before anything is learned (a recipe may say otherwise).
logistics_cells.DEFAULT_TIMEOUT = 60
--- Seconds between tries to bring a missing ingredient from other nodes.
logistics_cells.FETCH_RETRY_SECONDS = 10
--- Seconds a run waits for ingredients the node cannot get before its job gives up.
logistics_cells.INGREDIENT_WAIT = 120
--- The 16 colours, for recipe families ("red_dye" -> "red_concrete" for every colour).
logistics_cells.COLOURS = { "white", "orange", "magenta", "light_blue", "yellow", "lime",
  "pink", "gray", "light_gray", "cyan", "purple", "blue", "brown", "green", "red", "black" }

--- Redstone for producer switches (tests replace it).
logistics_cells.env = {
  set_output = function(switch, on)
    if switch.relay then
      return peripheral.call(switch.relay, "setOutput", switch.side, on)
    end
    return redstone.setOutput(switch.side, on)
  end,
}

local NAME_PATTERN = "^[%w_%-]+$"
local SIDES = { top = true, bottom = true, left = true, right = true, front = true, back = true }

--- Check a cell's definition and clean it.
-- @tparam string name
-- @tparam table def { kind?, inbox?, feeds? = { [item] = chest }, outbox, mode? = "bulk" |
--   "kit", max?, producer?, switch? = { side, relay? }, block? }
-- @treturn[1] table
-- @treturn[2] nil
-- @treturn[2] string why not
function logistics_cells.clean(name, def)
  if type(name) ~= "string" or not name:match(NAME_PATTERN) or #name > 24 then
    return nil, "cell names use letters, digits, - and _ (at most 24)"
  end
  if type(def) ~= "table" or type(def.outbox) ~= "string" then
    return nil, "a cell needs an outbox chest"
  end
  local producer = def.producer == true
  local feeds = nil
  if def.feeds ~= nil and not producer then
    if type(def.feeds) ~= "table" then
      return nil, "feed chests are item ids with a chest"
    end
    for item, chest in pairs(def.feeds) do
      if type(item) ~= "string" or type(chest) ~= "string" or chest == def.outbox then
        return nil, "each feed chest is an item id and a chest other than the outbox"
      end
      feeds = feeds or {}
      feeds[item] = chest
    end
  end
  if not producer and type(def.inbox) ~= "string" and not feeds then
    return nil, "a cell needs an inbox or feed chests (a producer only an outbox)"
  end
  if def.inbox and def.inbox == def.outbox then
    return nil, "the inbox and the outbox must be different chests"
  end
  local mode = def.mode or "bulk"
  if mode ~= "bulk" and mode ~= "kit" then
    return nil, "a cell is bulk or kit"
  end
  local switch = nil
  if def.switch then
    if type(def.switch) ~= "table" or not SIDES[def.switch.side] then
      return nil, "a switch needs a side (top, bottom, left, right, front or back)"
    end
    switch = { side = def.switch.side, relay = type(def.switch.relay) == "string"
      and def.switch.relay or nil }
  end
  local max = tonumber(def.max)
  return {
    kind = type(def.kind) == "string" and def.kind or nil,
    inbox = (not producer) and type(def.inbox) == "string" and def.inbox or nil,
    feeds = feeds,
    outbox = def.outbox,
    mode = mode,
    max = max and math.max(1, math.min(logistics_cells.MAX_SLOTS, math.floor(max))) or nil,
    producer = producer or nil,
    switch = switch,
    block = type(def.block) == "string" and def.block or nil,
  }
end

--- Every chest that feeds a cell: its inbox and its feed chests, each once.
-- @tparam table def
-- @treturn {string...}
function logistics_cells.feed_chests(def)
  local list, seen = {}, {}
  local function add(chest)
    if chest and not seen[chest] then
      seen[chest] = true
      list[#list + 1] = chest
    end
  end
  add(def.inbox)
  local items = {}
  for item in pairs(def.feeds or {}) do
    items[#items + 1] = item
  end
  table.sort(items)
  for _, item in ipairs(items) do
    add(def.feeds[item])
  end
  return list
end

--- The colour a recipe's items share, if any ("minecraft:red_dye" and "...:red_concrete").
-- @tparam table recipe { item, inputs }
-- @treturn string|nil
function logistics_cells.colour_of(recipe)
  local function has(id, colour)
    local name = tostring(id):match(":(.*)$") or tostring(id)
    return ("_" .. name .. "_"):find("_" .. colour .. "_", 1, true) ~= nil
  end
  -- light_blue before blue, light_gray before gray: the longest names first.
  local colours = { table.unpack(logistics_cells.COLOURS) }
  table.sort(colours, function(a, b) return #a > #b end)
  for _, colour in ipairs(colours) do
    if has(recipe.item, colour) then
      for input in pairs(recipe.inputs or {}) do
        if has(input, colour) then
          return colour
        end
      end
    end
  end
  return nil
end

--- The same recipe in another colour: every item id with the colour gets the new one.
-- @tparam table recipe
-- @tparam string from
-- @tparam string to
-- @treturn table
function logistics_cells.recolour(recipe, from, to)
  local function swap(id)
    local namespace, name = tostring(id):match("^(.-):(.*)$")
    local swapped = ("_" .. name .. "_"):gsub("_" .. from:gsub("%p", "%%%0") .. "_",
      "_" .. to .. "_", 1):sub(2, -2)
    return namespace .. ":" .. swapped
  end
  local copy = {}
  for key, value in pairs(recipe) do
    copy[key] = value
  end
  copy.item = swap(recipe.item)
  copy.inputs = {}
  for input, count in pairs(recipe.inputs or {}) do
    copy.inputs[swap(input)] = count
  end
  return copy
end

--- Create the cell runner of a crafter.
-- @tparam table options
--   node    the logistics node (contents, retrieve, supply, stored)
--   fetch   optional function(item, count, block, tag?) -> { moved }: from other nodes,
--           for the batch with that tag (it may use what was reserved for it)
--   clock   function() -> seconds
--   finish  function(job, state, why): end a job (the crafter's)
--   note    optional function(level, format, ...)
-- @treturn table cells
function logistics_cells.new(options)
  local node, clock = options.node, options.clock
  local note = options.note or function() end
  local cells = { state = {} }

  local function state_of(name)
    local state = cells.state[name]
    if not state then
      state = { inside = {}, slots = 1, stalls = 0, pending = {},
        fetched_at = setmetatable({}, { __mode = "k" }) } -- [job] = { [input] = clock }
      cells.state[name] = state
    end
    return state
  end

  -- Runs of a job that are inside the cell now.
  local function inside_of(state, job)
    local count = 0
    for _, run in ipairs(state.inside) do
      if run.job == job then
        count = count + 1
      end
    end
    return count
  end

  local function makes_of(recipe)
    return math.max(1, recipe and recipe.makes or 1)
  end

  -- Runs a job still has to start (beyond what is inside).
  local function runs_to_start(state, job, recipe)
    local coming = inside_of(state, job) * makes_of(recipe)
    local missing = job.count - job.made - coming
    return math.max(0, math.ceil(missing / makes_of(recipe)))
  end

  --- Machine figures for the capability map.
  -- @tparam string name
  -- @tparam table def
  -- @treturn table { slots, busy, kind, cell = true }
  function cells.unit(name, def)
    local state = state_of(name)
    return { slots = def.producer and 1 or state.slots, busy = def.producer
      and (state.on and 1 or 0) or #state.inside, kind = def.kind, cell = true,
      block = def.block }
  end

  --- How many runs of an item the cell could start now, beyond its jobs' own.
  -- @tparam string name
  -- @tparam table def
  -- @tparam string item
  -- @tparam {table...} jobs the crafter's jobs for this cell
  -- @tparam table recipes
  -- @treturn number
  function cells.free(name, def, item, jobs, recipes)
    local state = state_of(name)
    if def.producer then
      return #jobs == 0 and 1 or 0
    end
    local planned = #state.inside
    for _, job in ipairs(jobs) do
      planned = planned + runs_to_start(state, job, recipes[job.item])
      if def.mode == "kit" and job.item ~= item then
        return 0 -- one recipe at a time
      end
    end
    return math.max(0, state.slots - planned)
  end

  -- Output arrived: credit it to the oldest runs waiting for that item.
  local function credit(state, item, count, now, def)
    local was_full = #state.inside >= state.slots
    local index = 1
    while count > 0 and index <= #state.inside do
      local run = state.inside[index]
      if logistics.item_matches(item, run.item) then
        local taken = math.min(count, run.expect - run.got)
        run.got = run.got + taken
        run.job.made = run.job.made + taken
        count = count - taken
        if run.got >= run.expect then
          table.remove(state.inside, index)
          local took = now - run.fed_at
          state.learned = state.learned and (state.learned * 0.7 + took * 0.3) or took
          if was_full then
            state.slots = math.min(def.max or logistics_cells.MAX_SLOTS, state.slots + 1)
          end
        else
          index = index + 1
        end
      else
        index = index + 1
      end
    end
    state.last_out, state.stalls = now, 0
  end

  -- One run's set into the inbox: from the node's storage, the rest from other nodes.
  -- What is already in (state.pending) counts, so a set is topped up over rounds.
  local function feed_set(state, def, job, recipe)
    local pending = state.pending[job] or {}
    state.pending[job] = pending
    local short = nil
    local inputs = {}
    for input in pairs(recipe.inputs or {}) do
      inputs[#inputs + 1] = input
    end
    table.sort(inputs)
    for _, input in ipairs(inputs) do
      -- Its own feed chest, else the inbox.
      local chest = (def.feeds or {})[input] or def.inbox
      if not chest then
        return false, "no chest feeds " .. input
      end
      local missing = recipe.inputs[input] - (pending[input] or 0)
      if missing > 0 and node.stored(input) > 0 then
        local result = node.supply(input, missing, chest)
        pending[input] = (pending[input] or 0) + (result and result.moved or 0)
        missing = recipe.inputs[input] - pending[input]
      end
      local asked = state.fetched_at[job] or {}
      state.fetched_at[job] = asked
      local last = asked[input]
      local fetch_due = not last or clock() - last >= logistics_cells.FETCH_RETRY_SECONDS
      if missing > 0 and options.fetch and fetch_due then
        asked[input] = clock()
        local result = options.fetch(input, missing, chest, job.tag)
        pending[input] = (pending[input] or 0) + (result and result.moved or 0)
        missing = recipe.inputs[input] - pending[input]
      end
      if missing > 0 then
        short = short or (missing .. " " .. input)
      end
    end
    if short then
      return false, short
    end
    state.pending[job] = nil
    return true
  end

  local function drain(def)
    for _, chest in ipairs(logistics_cells.feed_chests(def)) do
      node.retrieve(chest)
    end
  end

  local function fail_all(name, state, def, why)
    local failed = {}
    for _, run in ipairs(state.inside) do
      failed[run.job] = true
    end
    state.inside, state.pending, state.stalls = {}, {}, 0
    drain(def)
    for job in pairs(failed) do
      options.finish(job, "failed", why)
    end
    note("warn", "cell %s: %s", name, why)
  end

  local function tick_producer(name, def, jobs, now)
    local state = state_of(name)
    local wants = false
    for _, job in ipairs(jobs) do
      job.state = "running"
      wants = wants or job.made < job.count
    end
    if def.switch and wants ~= (state.on == true) then
      pcall(logistics_cells.env.set_output, def.switch, wants)
      state.on = wants
      state.last_out = now
    elseif not def.switch then
      state.on = wants
    end
    local out = node.contents(def.outbox) or {}
    if next(out) and node.retrieve(def.outbox) ~= nil then
      for item, count in pairs(out) do
        for _, job in ipairs(jobs) do
          if count > 0 and logistics.item_matches(item, job.item) and job.made < job.count then
            local taken = math.min(count, job.count - job.made)
            job.made, count = job.made + taken, count - taken
          end
        end
      end
      state.last_out = now
    end
    for _, job in ipairs(jobs) do
      if job.made >= job.count then
        options.finish(job, "done")
      end
    end
    local timeout = 2 * (state.learned or logistics_cells.DEFAULT_TIMEOUT)
    if wants and now - (state.last_out or now) > timeout then
      for _, job in ipairs(jobs) do
        job.note = "the producer gave nothing for " .. math.floor(now - state.last_out) .. " s"
      end
    end
  end

  --- One round of a cell: collect what came out, notice stalls, feed runs, finish jobs.
  -- @tparam string name
  -- @tparam table def
  -- @tparam {table...} jobs the crafter's jobs whose recipe uses this cell, oldest first
  -- @tparam table recipes
  function cells.tick(name, def, jobs, recipes)
    local now = clock()
    if def.producer then
      return tick_producer(name, def, jobs, now)
    end
    local state = state_of(name)
    -- Runs of jobs that are gone (cancelled) no longer wait for anything.
    local alive = {}
    for _, job in ipairs(jobs) do
      alive[job] = true
    end
    for index = #state.inside, 1, -1 do
      if not alive[state.inside[index].job] then
        table.remove(state.inside, index)
      end
    end
    -- 1. Collect: counted only once it really left the outbox.
    local out = node.contents(def.outbox) or {}
    if next(out) and node.retrieve(def.outbox) ~= nil then
      for item, count in pairs(out) do
        credit(state, item, count, now, def)
      end
    end
    -- 2. Stalls.
    if #state.inside > 0 then
      local oldest = state.inside[1]
      local recipe = recipes[oldest.item] or {}
      local limit = 2 * (state.learned or recipe.timeout or logistics_cells.DEFAULT_TIMEOUT)
      local since = math.max(state.last_out or 0, oldest.fed_at)
      if now - since > limit then
        state.stalls = state.stalls + 1
        state.slots = math.max(1, math.floor(state.slots / 2))
        state.last_out = now
        if state.stalls >= logistics_cells.STALLS then
          fail_all(name, state, def, "nothing came out of the cell " .. state.stalls .. " times")
          return
        end
        oldest.job.note = "the cell is slow or stuck (" .. state.stalls .. ")"
      end
    end
    -- 3. Feed while there is room.
    for _, job in ipairs(jobs) do
      local recipe = recipes[job.item]
      local kit_busy = def.mode == "kit" and #state.inside > 0 and state.inside[1].item ~= job.item
      while recipe and not kit_busy and #state.inside < state.slots
        and runs_to_start(state, job, recipe) > 0 do
        local fed, short = feed_set(state, def, job, recipe)
        if not fed then
          job.state, job.note = "waiting", "needs " .. short
          job.waiting_since = job.waiting_since or now
          if now - job.waiting_since > logistics_cells.INGREDIENT_WAIT then
            state.pending[job] = nil
            if #state.inside == 0 then
              drain(def)
            end
            options.finish(job, "failed", "missing " .. short)
          end
          break
        end
        job.waiting_since, job.note, job.state = nil, nil, "running"
        state.inside[#state.inside + 1] = { job = job, item = job.item, expect = makes_of(recipe),
          got = 0, fed_at = now }
      end
    end
    -- 4. Finished jobs.
    for _, job in ipairs(jobs) do
      if job.made >= job.count and inside_of(state, job) == 0 then
        options.finish(job, "done")
      end
    end
  end

  return cells
end

return logistics_cells

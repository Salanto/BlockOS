--- The crafter of a logistics node: runs crafting jobs against the node's machines,
-- several at once, and learns recipes from a player doing a craft once.
--
-- It sits on the node's own computer and calls the node directly (supply, contents,
-- retrieve): checking machines every second costs no network traffic. Only two
-- things cross the network: the controller's "craft" when a watched item runs low,
-- and a "supply" request to the controller when an ingredient is not on this node
-- (it arrives through the ports straight into the machine).
--
-- Jobs and runs: a job wants N items; it does runs of the recipe until it has them.
-- Each run claims the blocks it uses for as long as it runs, so jobs on different
-- machines run side by side and two recipes for the same basin take turns. A recipe
-- may name a machine group ("@mixers", or "@presses:2" for the second block of a
-- station) instead of one block: each run then takes a free station of the group, so
-- three mixers make three batches at once. Before a run its blocks are emptied into
-- storage (leftovers would fake a result); a run counts what really came out.
--
-- A failed attempt (timeout, listed scrap, nothing came out) empties the run's blocks
-- and starts that run again, up to the recipe's retries; then the job fails. Listed
-- scrap goes to the node's recycle block when it has one (what the recycler recovers
-- comes back through an input chest), everything else into storage. Scrap already in
-- storage is sent to the recycler now and then too.
-- @module logistics_crafter

local logistics = import("logistics")
local logistics_recipes = import("logistics_recipes")
local logistics_cells = import("logistics_cells")
local logistics_scan = import("logistics_scan")
local logistics_known = import("logistics_known")
-- The ME crafting unit, when logistics-me is installed.
local has_me, logistics_me = pcall(import, "logistics_me")

local logistics_crafter = {}

--- How long a run waits for a missing ingredient before the job gives up.
logistics_crafter.INGREDIENT_WAIT = 120
--- Most runs one job does (a refill of thousands is split over several jobs).
logistics_crafter.MAX_RUNS = 64
logistics_crafter.MAX_JOBS = 8
logistics_crafter.HISTORY = 5
--- Peripheral calls (moves, looks into machines) one round may make: crafting slows only
-- itself, never the node's sorting. More work waits for the next round.
logistics_crafter.MAX_CALLS = 32
--- Seconds between tries to bring a missing ingredient from other nodes.
logistics_crafter.FETCH_RETRY_SECONDS = 10
--- Seconds between asks for work when there was nothing (the hub may say otherwise).
logistics_crafter.CLAIM_SECONDS = 5
--- Most runs of one recipe offered in one claim.
logistics_crafter.MAX_FREE_RUNS = 16
--- Teaching ends by itself after this long (a forgotten teach would stop all jobs).
logistics_crafter.TEACH_SECONDS = 600
--- Seconds between sending scrap found in storage to the recycler.
logistics_crafter.RECYCLE_SECONDS = 30
--- Seconds a look into a free machine (for items that stay in it) is trusted.
logistics_crafter.HOLDS_SECONDS = 30

--- Split a block reference: "@group:2" -> "group", 2; "@group" -> "group", 1. The node
-- may be named in front, "@craft-a/mixers", to tell groups of the same name apart.
-- @treturn string|nil group name (nil for a plain block)
-- @treturn number position in the station
-- @treturn string|nil the node, when named
function logistics_crafter.group_ref(ref)
  local text = tostring(ref)
  local node, rest = text:match("^@([%w_%-]+)/(.+)$")
  local group, position = ("@" .. (rest or text:sub(2))):match("^@([%w_%-]+):?(%d*)$")
  if not group or text:sub(1, 1) ~= "@" then
    return nil
  end
  return group, tonumber(position) or 1, node
end

--- Create a crafter.
-- @tparam table options
--   node     the logistics node (supply, contents, retrieve, stored, machines)
--   recipes  [item] = recipe, changed in place
--   groups   optional [name] = { station = { block... }... }, changed in place
--   cells    optional [name] = cell definition (logistics_cells), changed in place
--   save     function() -> true | nil, err (recipes and groups)
--   fetch    optional function(item, count, machine, tag?) -> { moved } | nil, err: bring an
--            ingredient from other nodes (through the controller)
--   clock    optional function() -> seconds
--   log      optional { info, warn }
-- @treturn table crafter
function logistics_crafter.new(options)
  -- The node, with the moves this crafter makes counted against its round's budget.
  local real_node = options.node
  local budget = math.huge
  local node = setmetatable({}, { __index = real_node })
  for _, name in ipairs({ "supply", "contents", "retrieve", "recycle" }) do
    if real_node[name] then
      node[name] = function(...)
        budget = budget - 1
        return real_node[name](...)
      end
    end
  end
  local recipes = options.recipes
  local groups = options.groups or {}
  local cell_defs = options.cells or {}
  local clock = options.clock or function() return os.clock() end
  local log = options.log
  local crafter = { jobs = {}, history = {}, teaching = nil, claims = {}, groups = groups,
    recycled_at = nil }

  local function note(level, format, ...)
    if log and log[level] then
      log[level](format, ...)
    end
  end

  ---------------------------------------------------------------------------
  -- Recipes and groups
  ---------------------------------------------------------------------------

  function crafter.recipe(item)
    return recipes[item]
  end

  --- Add or replace a recipe (checked first).
  function crafter.set_recipe(recipe)
    local clean, err = logistics_recipes.clean(recipe)
    if not clean then
      return nil, err
    end
    recipes[clean.item] = clean
    local saved, save_error = options.save()
    if not saved then
      return nil, save_error
    end
    return clean
  end

  function crafter.forget(item)
    if not recipes[item] then
      return nil, "no recipe for " .. tostring(item)
    end
    recipes[item] = nil
    crafter.refresh_known() -- a known machine's own recipe comes back
    return options.save()
  end

  --- Define a machine group: interchangeable stations, each a list of blocks in the
  -- same order (e.g. { { "depot_1", "out_1" }, { "depot_2", "out_2" } }).
  -- @tparam string name
  -- @tparam[opt] {table...} stations nil removes the group
  function crafter.set_group(name, stations)
    if not tostring(name):match("^[%w_%-]+$") then
      return nil, "group names use letters, digits, - and _"
    end
    if stations then
      local size = nil
      for _, station in ipairs(stations) do
        size = size or #station
        if #station == 0 or #station ~= size then
          return nil, "every station of a group needs the same number of blocks"
        end
      end
      if not size then
        return nil, "a group needs at least one station"
      end
    end
    groups[name] = stations
    crafter.refresh_known()
    return options.save()
  end

  ---------------------------------------------------------------------------
  -- Known machines: groups that make their kind's recipes without any setup
  ---------------------------------------------------------------------------

  -- The kind and slot layout of a group: from the block it was scanned as, else from its
  -- first block's name ("minecraft:furnace_3").
  local function kind_of(stations)
    local first = stations[1] and stations[1][1]
    local block = stations.block or (first and logistics_scan.block_id(first))
    local layout = logistics_scan.LAYOUTS[block or ""]
    if layout and #(stations[1] or {}) == 1 then
      return layout.kind, layout
    end
    return nil
  end

  --- Does any group make recipes by its kind (so the hub's library matters here)?
  function crafter.has_known()
    for _, stations in pairs(groups) do
      if kind_of(stations) then
        return true
      end
    end
    return false
  end

  -- A step recipe for one library recipe on a group: inputs into the input slot (fuel into
  -- the fuel slot), wait for the batch, take back only the output slot.
  local function known_recipe(name, layout, def)
    local inputs = {}
    for item in pairs(def.inputs) do
      inputs[#inputs + 1] = item
    end
    table.sort(inputs)
    local steps = {}
    for _, item in ipairs(inputs) do
      local is_fuel = logistics_scan.FUELS[item] and layout.fuel
      steps[#steps + 1] = { kind = "supply", item = item, count = def.inputs[item],
        to = "@" .. name, slot = is_fuel and layout.fuel or layout.input }
    end
    steps[#steps + 1] = { kind = "wait", item = def.item, count = def.makes or 1, at = "@" .. name,
      timeout = def.timeout }
    steps[#steps + 1] = { kind = "retrieve", from = "@" .. name, slot = layout.output }
    local clean = logistics_recipes.clean({ item = def.item, makes = def.makes, steps = steps })
    if clean then
      clean.from_known, clean.kind = true, layout.kind
    end
    return clean
  end

  --- Give every group of known machines the recipes of its kind: the hub's library first,
  -- then the built-in ones. A recipe the node has already (taught, or a cell's) wins; these
  -- are made again whenever groups or the library change, and never saved.
  function crafter.refresh_known()
    for item, recipe in pairs(recipes) do
      if recipe.from_known then
        recipes[item] = nil
      end
    end
    local names = {}
    for name in pairs(groups) do
      names[#names + 1] = name
    end
    table.sort(names)
    for _, name in ipairs(names) do
      local kind, layout = kind_of(groups[name])
      if kind then
        local defs = {}
        for _, def in pairs(crafter.library_recipes or {}) do
          if def.kind == kind then
            defs[#defs + 1] = def
          end
        end
        table.sort(defs, function(a, b) return a.item < b.item end)
        for _, def in ipairs(logistics_known.recipes(kind)) do
          defs[#defs + 1] = def
        end
        for _, def in ipairs(defs) do
          if not recipes[def.item] then
            recipes[def.item] = known_recipe(name, layout, def)
          end
        end
      end
    end
  end

  -- The crafter's jobs the ME system runs.
  local function me_jobs()
    local list = {}
    for _, job in ipairs(crafter.jobs) do
      local recipe = recipes[job.item]
      if recipe and recipe.me then
        list[#list + 1] = job
      end
    end
    return list
  end

  --- Machine units for the capability map: each group is a unit with one slot per
  -- station; a plain machine block used by a recipe is a unit with one slot.
  -- @treturn table [unit] = { slots, busy }
  function crafter.units()
    local units = {}
    if crafter.me and crafter.me.available() then
      units[logistics_me.UNIT] = crafter.me.unit(me_jobs())
    end
    for name, stations in pairs(groups) do
      local busy = 0
      for _, station in ipairs(stations) do
        for _, block in ipairs(station) do
          if crafter.claims[block] then
            busy = busy + 1
            break
          end
        end
      end
      units["@" .. name] = { slots = #stations, busy = busy }
    end
    for _, recipe in pairs(recipes) do
      for _, ref in ipairs(recipe.is_ready and logistics_recipes.blocks(recipe) or {}) do
        if not logistics_crafter.group_ref(ref) then
          units[ref] = { slots = 1, busy = crafter.claims[ref] and 1 or 0 }
        end
      end
    end
    for name, def in pairs(cell_defs) do
      units[name] = crafter.cell_runner.unit(name, def)
    end
    return units
  end

  ---------------------------------------------------------------------------
  -- Cells (logistics_cells): machines behind an inbox and an outbox
  ---------------------------------------------------------------------------

  crafter.cells = cell_defs

  --- Define a cell (or a producer), or remove it with nil.
  -- @tparam string name
  -- @tparam[opt] table def see logistics_cells.clean
  -- @treturn[1] table|boolean the cleaned definition, true when removed
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function crafter.set_cell(name, def)
    if def == nil then
      if not cell_defs[name] then
        return nil, "no cell called " .. tostring(name)
      end
      cell_defs[name] = nil
      local saved, err = options.save()
      if not saved then
        return nil, err
      end
      return true
    end
    local clean, err = logistics_cells.clean(name, def)
    if not clean then
      return nil, err
    end
    if groups[name] then
      return nil, "there is a machine group called " .. name .. " already"
    end
    cell_defs[name] = clean
    local saved, save_error = options.save()
    if not saved then
      return nil, save_error
    end
    return clean
  end

  --- Take over the hub's library: each recipe for a kind this node has a cell of becomes
  -- a recipe for that cell (the first such cell by name). Recipes taught on this node win;
  -- library recipes are never saved here (`from_library`).
  -- @tparam table library { version, recipes = { [item] = { item, makes, kind, inputs } } }
  function crafter.set_library(library)
    for item, recipe in pairs(recipes) do
      -- Cells take the library first; known machines fill in after (refresh_known).
      if recipe.from_library or recipe.from_known then
        recipes[item] = nil
      end
    end
    local cells_by_kind = {}
    local names = {}
    for name in pairs(cell_defs) do
      names[#names + 1] = name
    end
    table.sort(names)
    for _, name in ipairs(names) do
      local kind = cell_defs[name].kind
      if kind and not cell_defs[name].producer and not cells_by_kind[kind] then
        cells_by_kind[kind] = name
      end
    end
    for item, recipe in pairs(type(library.recipes) == "table" and library.recipes or {}) do
      local cell = cells_by_kind[recipe.kind]
      if cell and not recipes[item] then
        local clean = logistics_recipes.clean({ item = item, makes = recipe.makes, cell = cell,
          inputs = recipe.inputs, timeout = recipe.timeout })
        if clean then
          clean.from_library = true
          recipes[item] = clean
        end
      end
    end
    crafter.library_version = library.version
    crafter.library_recipes = type(library.recipes) == "table" and library.recipes or {}
    crafter.refresh_known()
  end

  -- The crafter's jobs whose recipe runs in a cell, oldest first.
  local function cell_jobs(name)
    local list = {}
    for _, job in ipairs(crafter.jobs) do
      local recipe = recipes[job.item]
      if recipe and recipe.cell == name then
        list[#list + 1] = job
      end
    end
    return list
  end

  --- What the controller learns from each report.
  function crafter.summary()
    local list, needs, makes, kinds = {}, {}, {}, {}
    for item, recipe in pairs(recipes) do
      if recipe.is_ready then
        list[#list + 1] = item
        needs[item] = logistics_recipes.ingredients(recipe)
        makes[item] = recipe.makes or 1
        local def = recipe.cell and cell_defs[recipe.cell]
        kinds[item] = def and def.kind or recipe.kind or (recipe.me and logistics_me.UNIT) or nil
      end
    end
    table.sort(list)
    local jobs = {}
    for _, job in ipairs(crafter.jobs) do
      jobs[#jobs + 1] = { item = job.item, count = job.count, made = job.made,
        state = job.state, running = #job.runs, note = job.note, tag = job.tag }
    end
    for _, job in ipairs(crafter.history) do
      jobs[#jobs + 1] = job
    end
    -- needs: what one run takes, so the controller only asks when it can be made.
    -- claims: this crafter asks for work itself (CraftNet), so it is never pushed jobs;
    -- units: its machines and how busy they are (the capability map).
    -- kinds: the cell kind of each cell recipe (for path orders and the capability map).
    return { recipes = list, needs = needs, makes = makes, kinds = kinds, jobs = jobs,
      claims = true, units = crafter.units(),
      load = math.floor((crafter.load or 0) * 100 + 0.5) / 100 }
  end

  ---------------------------------------------------------------------------
  -- Claims: which blocks a run holds
  ---------------------------------------------------------------------------

  local function release(run)
    for _, block in ipairs(run.blocks) do
      if crafter.claims[block] == run then
        crafter.claims[block] = nil
      end
    end
  end

  -- What free blocks were seen to hold (for recipes that keep an item in their machine):
  -- [block] = { at, items }. A free machine's contents rarely change, and looking costs a
  -- peripheral call, so a look is trusted for HOLDS_SECONDS.
  local held = {}
  local function holds_kept(recipe, blocks)
    for _, kept in ipairs(recipe.keeps or {}) do
      local is_found = false
      for _, block in ipairs(blocks) do
        local seen = held[block]
        if not seen or clock() - seen.at >= logistics_crafter.HOLDS_SECONDS then
          seen = { at = clock(), items = node.contents(block) or {} }
          held[block] = seen
        end
        is_found = is_found or logistics.count_of(seen.items, kept) > 0
      end
      if not is_found then
        return false
      end
    end
    return true
  end

  -- Pick blocks for a new run of a recipe: plain blocks must be free; each group
  -- reference gets a free station. A recipe that keeps an item in its machine (a press)
  -- only gets blocks holding it. Returns the binding and the block list, or nil.
  local function bind(recipe, taken)
    local binding, blocks = {}, {}
    taken = taken or {}
    local function take(block)
      if crafter.claims[block] or taken[block] then
        return false
      end
      taken[block] = true
      blocks[#blocks + 1] = block
      return true
    end
    for _, ref in ipairs(logistics_recipes.blocks(recipe)) do
      local group = logistics_crafter.group_ref(ref)
      if not group and not (holds_kept(recipe, { ref }) and take(ref)) then
        return nil
      elseif group and not binding[group] then
        local chosen = nil
        for _, station in ipairs(groups[group] or {}) do
          local is_free = true
          for _, block in ipairs(station) do
            if crafter.claims[block] or taken[block] then
              is_free = false
            end
          end
          if is_free and holds_kept(recipe, station) then
            chosen = station
            break
          end
        end
        if not chosen then
          return nil
        end
        binding[group] = chosen
        for _, block in ipairs(chosen) do
          take(block)
        end
      end
    end
    return binding, blocks
  end

  --- What could start right now: for each ready recipe, how many runs its free machines
  -- take at once (at most MAX_FREE_RUNS). Nothing while teaching, while a job waits for
  -- machines (it goes first) or when the job list is full.
  -- @treturn table [item] = { runs, makes }
  function crafter.free()
    local free = {}
    if crafter.teaching or #crafter.jobs >= logistics_crafter.MAX_JOBS then
      return free
    end
    for _, job in ipairs(crafter.jobs) do
      local recipe = recipes[job.item]
      if job.state == "queued" and not (recipe and (recipe.cell or recipe.me)) then
        return free
      end
    end
    local me_free = crafter.me and crafter.me.free(me_jobs()) or 0
    for item, recipe in pairs(recipes) do
      local def = recipe.cell and cell_defs[recipe.cell]
      -- A cell being taught offers nothing (its recipes match no branch below).
      if recipe.is_ready and def and not crafter.is_cell_taught(recipe.cell) then
        local runs = math.min(logistics_crafter.MAX_FREE_RUNS,
          crafter.cell_runner.free(recipe.cell, def, item, cell_jobs(recipe.cell), recipes))
        if runs > 0 then
          free[item] = { runs = runs, makes = recipe.makes or 1 }
        end
      elseif recipe.is_ready and recipe.me then
        if me_free > 0 then
          -- bulk: one run makes one item and a batch may be large (one craftItem call).
          free[item] = { runs = me_free * logistics_me.RUNS_PER_CPU, makes = 1, bulk = true }
        end
      elseif recipe.is_ready and not recipe.cell then
        local taken, runs = {}, 0
        while runs < logistics_crafter.MAX_FREE_RUNS and bind(recipe, taken) do
          runs = runs + 1
        end
        if runs > 0 then
          free[item] = { runs = runs, makes = recipe.makes or 1 }
        end
      end
    end
    return free
  end

  -- The block a step's reference means in this run.
  local function resolve(run, ref)
    local group, position = logistics_crafter.group_ref(ref)
    if not group then
      return ref
    end
    local station = run.binding[group]
    return station and station[position]
  end

  -- What a run leaves in its machines: the items its recipe keeps there.
  local function empty_run(run)
    for _, block in ipairs(run.blocks) do
      node.retrieve(block, nil, run.keep)
    end
  end

  ---------------------------------------------------------------------------
  -- Jobs and runs
  ---------------------------------------------------------------------------

  -- A job by item and tag (CraftNet tags each order's job; jobs without a tag are the
  -- ones started on this node or by older controllers).
  local function find_job(item, tag)
    for index, job in ipairs(crafter.jobs) do
      if job.item == item and job.tag == tag then
        return job, index
      end
    end
    return nil
  end

  -- Is this job still in the list (it may have finished while a run advanced)?
  local function index_of(job)
    for index, each in ipairs(crafter.jobs) do
      if each == job then
        return index
      end
    end
    return nil
  end

  --- Start (or extend) a job.
  -- @tparam string item
  -- @tparam number count How many to make.
  -- @tparam[opt] string tag CraftNet's job tag: jobs with different tags are separate
  --   (they take turns on shared machines), the same tag extends its job.
  -- @treturn[1] table { item, count, state }
  -- @treturn[2] nil
  -- @treturn[2] string error message
  function crafter.start(item, count, tag)
    local recipe = recipes[item]
    if not (recipe and recipe.is_ready) then
      return nil, "no recipe for " .. tostring(item) .. " on this node"
    end
    local most = recipe.me and logistics_me.RUNS_PER_CPU
      or logistics_crafter.MAX_RUNS * recipe.makes
    count = math.min(math.max(1, math.floor(count)), most)
    local job = find_job(item, tag)
    if job then
      job.count = math.max(job.count, job.made + count)
      return { item = item, count = job.count, state = job.state, tag = tag }
    end
    if #crafter.jobs >= logistics_crafter.MAX_JOBS then
      return nil, "too many crafting jobs waiting"
    end
    job = { item = item, count = count, made = 0, state = "queued", runs = {}, tag = tag }
    crafter.jobs[#crafter.jobs + 1] = job
    return { item = item, count = count, state = job.state, tag = tag }
  end

  local function finish(job, state, why)
    for _, run in ipairs(job.runs) do
      empty_run(run)
      release(run)
    end
    job.runs = {}
    local index = index_of(job)
    if index then
      table.remove(crafter.jobs, index)
    end
    -- `at` (real ms) lets the controller tell a new failure from one it already raised.
    table.insert(crafter.history, 1, { item = job.item, count = job.count, made = job.made,
      state = state, note = why, at = os.epoch("utc"), tag = job.tag })
    while #crafter.history > logistics_crafter.HISTORY do
      table.remove(crafter.history)
    end
    note(state == "done" and "info" or "warn", "crafting %s: %s (%d of %d)%s", job.item,
      state, job.made, job.count, why and (": " .. why) or "")
  end

  -- Jobs whose recipe runs in a cell are run by the cell runner, not step by step.
  crafter.cell_runner = logistics_cells.new({
    node = node,
    fetch = options.fetch,
    clock = clock,
    note = note,
    finish = function(job, state, why)
      if index_of(job) then
        finish(job, state, why)
      end
    end,
  })

  crafter.me = has_me and logistics_me.new({
    node = node,
    clock = clock,
    note = note,
    finish = function(job, state, why)
      if index_of(job) then
        finish(job, state, why)
      end
    end,
  }) or nil

  --- Stop a job; what is in its machines goes back to storage.
  -- @tparam string item
  -- @tparam[opt] string tag The job's tag; without one, the first job for the item.
  function crafter.cancel(item, tag)
    local job = find_job(item, tag)
    if not job and tag == nil then
      for _, each in ipairs(crafter.jobs) do
        if each.item == item then
          job = each
          break
        end
      end
    end
    if not job then
      return nil, "no job for " .. tostring(item)
    end
    finish(job, "cancelled")
    return true
  end

  local function new_run(job, recipe)
    local binding, blocks = bind(recipe)
    if not binding then
      return nil
    end
    local run = { binding = binding, blocks = blocks, step = 1, supplied = 0, attempt = 0,
      produced = 0, step_started = clock() }
    if recipe.keeps then
      run.keep = function(key) return logistics_recipes.is_kept(recipe, key) end
    end
    for _, block in ipairs(blocks) do
      crafter.claims[block] = run
    end
    -- Leftovers from before (a restart, a player) would fake a result.
    empty_run(run)
    job.runs[#job.runs + 1] = run
    return run
  end

  local function end_run(job, run)
    release(run)
    for index, other in ipairs(job.runs) do
      if other == run then
        table.remove(job.runs, index)
        break
      end
    end
  end

  local function restart_step(run)
    run.step, run.supplied, run.fetched_at, run.produced = 1, 0, nil, 0
    run.step_started = clock()
  end

  local function next_step(job, recipe, run)
    run.step = run.step + 1
    run.supplied, run.fetched_at = 0, nil
    run.step_started = clock()
    job.note = nil
    if run.step <= #recipe.steps then
      return
    end
    -- The run is over: count what really came out.
    job.made = job.made + run.produced
    end_run(job, run)
  end

  -- Listed scrap in the run's blocks goes to the recycler (when there is one).
  local function recycle_scrap(recipe, run)
    if #recipe.scrap == 0 or not (node.has_recycler and node.has_recycler()) then
      return
    end
    for _, block in ipairs(run.blocks) do
      local contents = node.contents(block) or {}
      for _, item in ipairs(recipe.scrap) do
        local count = logistics.count_of(contents, item)
        if count > 0 then
          node.recycle(item, count, block)
        end
      end
    end
  end

  -- Every listed scrap item of any recipe.
  local function scrap_items()
    local items, seen = {}, {}
    for _, recipe in pairs(recipes) do
      for _, item in ipairs(recipe.scrap or {}) do
        if not seen[item] then
          seen[item] = true
          items[#items + 1] = item
        end
      end
    end
    return items
  end

  -- Scrap that ended up in storage anyway (from before there was a recycler, or from a
  -- player) goes to the recycler as well.
  local function recycle_stored()
    local now = clock()
    if crafter.recycled_at and now - crafter.recycled_at < logistics_crafter.RECYCLE_SECONDS then
      return
    end
    crafter.recycled_at = now
    if not (node.has_recycler and node.has_recycler()) then
      return
    end
    for _, item in ipairs(scrap_items()) do
      local stored = node.stored(item)
      if stored > 0 then
        node.recycle(item, stored)
      end
    end
  end

  -- A failed attempt: scrap to the recycler, the rest of the run's blocks back to
  -- storage, then the run starts again or the job gives up.
  local function attempt_failed(job, recipe, run, why)
    recycle_scrap(recipe, run)
    empty_run(run)
    run.attempt = run.attempt + 1
    if run.attempt > recipe.retries then
      finish(job, "failed", why)
      return
    end
    note("warn", "crafting %s: %s; trying again (%d of %d)", job.item, why, run.attempt,
      recipe.retries)
    restart_step(run)
    job.note = why
  end

  local function run_supply(job, recipe, run, step)
    local machine = resolve(run, step.to)
    local missing = step.count - run.supplied
    if missing > 0 and node.stored(step.item) > 0 then
      local result = node.supply(step.item, missing, machine, step.slot)
      run.supplied = run.supplied + (result and result.moved or 0)
      missing = step.count - run.supplied
    end
    local fetch_due = not run.fetched_at
      or clock() - run.fetched_at >= logistics_crafter.FETCH_RETRY_SECONDS
    if missing > 0 and fetch_due and options.fetch then
      -- Once per step: the controller brings it from other nodes into the machine.
      run.fetched_at = clock()
      local result = options.fetch(step.item, missing, machine, job.tag)
      run.supplied = run.supplied + (result and result.moved or 0)
      missing = step.count - run.supplied
    end
    if missing <= 0 then
      next_step(job, recipe, run)
      return
    end
    job.state, job.note = "waiting", "needs " .. missing .. " " .. step.item
    if clock() - run.step_started > logistics_crafter.INGREDIENT_WAIT then
      finish(job, "failed", "missing " .. step.item)
    end
  end

  local function run_wait(job, recipe, run, step)
    local contents = node.contents(resolve(run, step.at)) or {}
    local scrap = logistics_recipes.failed_item(recipe, contents)
    if scrap then
      attempt_failed(job, recipe, run, "made " .. scrap)
    elseif logistics.count_of(contents, step.item) >= step.count then
      next_step(job, recipe, run)
    elseif clock() - run.step_started > step.timeout then
      attempt_failed(job, recipe, run, "timed out waiting for " .. step.item)
    end
  end

  local function run_retrieve(job, recipe, run, step)
    local block = resolve(run, step.from)
    local before = logistics.count_of(node.contents(block) or {}, recipe.item)
    if node.retrieve(block, step.slot, run.keep) == nil then
      job.note = "the results cannot leave " .. tostring(block) .. " yet"
      return -- counted once they really leave
    end
    run.produced = run.produced + before
    local is_last = run.step == #recipe.steps
    if is_last and run.produced == 0 then
      attempt_failed(job, recipe, run, "nothing came out")
      return
    end
    next_step(job, recipe, run)
  end

  local function advance(job, recipe, run)
    local step = recipe.steps[run.step]
    if step.kind == "supply" then
      run_supply(job, recipe, run, step)
    elseif step.kind == "wait" then
      run_wait(job, recipe, run, step)
    else
      run_retrieve(job, recipe, run, step)
    end
  end

  -- Start as many runs as the job still needs and free machines allow.
  local function start_runs(job, recipe)
    while job.made + #job.runs * recipe.makes < job.count do
      if not new_run(job, recipe) then
        break
      end
    end
  end

  local function tick_job(job)
    local recipe = recipes[job.item]
    if not (recipe and recipe.is_ready) then
      finish(job, "failed", "the recipe is gone")
      return
    end
    start_runs(job, recipe)
    if #job.runs == 0 then
      if job.made >= job.count then
        finish(job, "done")
      else
        job.state = "queued" -- its machines are busy with other jobs
      end
      return
    end
    job.state = "running"
    local runs = table.move(job.runs, 1, #job.runs, 1, {}) -- runs may end meanwhile
    for _, run in ipairs(runs) do
      if not index_of(job) then
        return -- the job finished (failed) meanwhile
      end
      advance(job, recipe, run)
    end
    if index_of(job) and #job.runs == 0 and job.made >= job.count then
      finish(job, "done")
    end
  end

  --- Advance every job by at most one step per run (called every second).
  function crafter.tick()
    if crafter.teaching then
      if clock() - crafter.teaching.started > logistics_crafter.TEACH_SECONDS then
        note("warn", "teaching %s ran out of time", crafter.teaching.item)
        crafter.teaching = nil
      end
      return
    end
    budget = logistics_crafter.MAX_CALLS
    local jobs = table.move(crafter.jobs, 1, #crafter.jobs, 1, {}) -- jobs may end meanwhile
    for _, job in ipairs(jobs) do
      local recipe = recipes[job.item]
      if budget > 0 and index_of(job) and not (recipe and (recipe.cell or recipe.me)) then
        tick_job(job)
      end
    end
    if crafter.me then
      local ok, err = pcall(crafter.me.refresh, recipes)
      if not ok then
        note("warn", "reading the ME system: %s", tostring(err))
      end
      local list = me_jobs()
      for _, job in ipairs(list) do
        if index_of(job) then
          crafter.me.tick(job, list)
        end
      end
    end
    local names = {}
    for name in pairs(cell_defs) do
      names[#names + 1] = name
    end
    table.sort(names)
    -- Start with a different cell each round, so a busy one never starves the rest.
    local first = (crafter.rounds or 0) % math.max(1, #names)
    crafter.rounds = (crafter.rounds or 0) + 1
    for index = 1, #names do
      local name = names[(first + index - 1) % #names + 1]
      if budget > 0 and not crafter.is_cell_taught(name) then
        crafter.cell_runner.tick(name, cell_defs[name], cell_jobs(name), recipes)
      end
    end
    -- How much of its round crafting used (0..1), smoothed: a node that is always near 1
    -- would do better with its busy machines on a crafting-only node.
    local used = math.min(1, (logistics_crafter.MAX_CALLS - math.max(0, budget))
      / logistics_crafter.MAX_CALLS)
    crafter.load = (crafter.load or 0) * 0.8 + used * 0.2
    budget = math.huge
    -- A cell recipe whose cell was removed cannot run.
    for _, job in ipairs(jobs) do
      local recipe = recipes[job.item]
      if index_of(job) and recipe and recipe.cell and not cell_defs[recipe.cell] then
        finish(job, "failed", "the cell " .. recipe.cell .. " is gone")
      end
    end
    recycle_stored()
  end

  ---------------------------------------------------------------------------
  -- Teaching: watch a player craft once
  ---------------------------------------------------------------------------

  --- Start watching the machines. Jobs pause meanwhile (at most TEACH_SECONDS).
  function crafter.teach_start(item)
    local machines = node.machines()
    if #machines == 0 then
      return nil, "no machines yet: give the machine blocks the 'machine' role first"
    end
    local before = {}
    for _, block in ipairs(machines) do
      before[block] = node.contents(block) or {}
    end
    local peak = {}
    for block, items in pairs(before) do
      peak[block] = {}
      for each, count in pairs(items) do
        peak[block][each] = count
      end
    end
    -- peak: the most of each item seen in a block (an item whose count never went down
    -- stays in the machine); last: the latest look.
    -- first: when each item first went into each block (a chain's in-between item goes
    -- into the first machine as something new, then into the next).
    crafter.teaching = { item = item, before = before, supplies = {}, order = {},
      started = clock(), peak = peak, last = {}, first = {} }
    return machines
  end

  --- Look at the machines once; returns what was seen so far.
  -- @treturn table { supplies = { [block] = { [item] = count } }, order, result?,
  --   changed_at? (clock of the last change: the teaching screen says how long it is quiet) }
  function crafter.teach_poll()
    local teaching = crafter.teaching
    if not teaching then
      return nil, "not teaching"
    end
    for block, before in pairs(teaching.before) do
      local contents = node.contents(block) or {}
      teaching.last[block] = contents
      local peak = teaching.peak[block] or {}
      teaching.peak[block] = peak
      for item, count in pairs(contents) do
        peak[item] = math.max(peak[item] or 0, count)
      end
      for item, count in pairs(contents) do
        local added = count - (before[item] or 0)
        if added > 0 and logistics.item_matches(item, teaching.item) then
          -- Machines often finish one item at a time (a furnace: 1, 2, ... 8 ingots): keep
          -- the most seen, and the time of the last one for the timeout.
          local result = teaching.result
          if not result then
            teaching.result = { block = block, count = added,
              seconds = clock() - teaching.started }
            teaching.changed_at = clock()
          elseif result.block == block and added > result.count then
            result.count, result.seconds = added, clock() - teaching.started
            teaching.changed_at = clock()
          end
        elseif added > 0 and (not teaching.result or (teaching.supplies[block] or {})[item]) then
          -- (Something new once the result is out is a byproduct, not an ingredient.)
          local seen = teaching.supplies[block] or {}
          if not seen[item] then
            -- The order the player put things in (a furnace wants its input first).
            teaching.order[#teaching.order + 1] = { block = block, item = item }
            teaching.first[block] = teaching.first[block] or {}
            teaching.first[block][item] = clock()
          end
          if added > (seen[item] or 0) then
            teaching.changed_at = clock()
          end
          seen[item] = math.max(seen[item] or 0, added)
          teaching.supplies[block] = seen
        end
      end
    end
    return teaching
  end

  -- Items that stay in the machine (a press): in a block the recipe uses, there before
  -- the craft or put in by the player, and their count never went down.
  local function kept_items(teaching, blocks)
    local keeps, seen = {}, {}
    for _, block in ipairs(blocks) do
      local before = teaching.before[block] or {}
      local supplied = teaching.supplies[block] or {}
      for item, count in pairs(teaching.last[block] or {}) do
        local was_there = (before[item] or 0) > 0 or supplied[item]
        local never_used = count > 0 and count >= ((teaching.peak[block] or {})[item] or 0)
        if was_there and never_used and not seen[item]
          and not logistics.item_matches(item, teaching.item) then
          seen[item] = true
          keeps[#keeps + 1] = item
        end
      end
    end
    table.sort(keeps)
    return keeps
  end

  -- A chain: an item that turned up in one machine (beside what went in), left it, and went
  -- into another. It is the first machine's product and the next one's ingredient.
  -- @treturn table|nil { item, from, count, seconds }
  local function find_chain(teaching)
    for from, items in pairs(teaching.supplies) do
      for item, count in pairs(items) do
        local others, started = false, nil
        for other, _ in pairs(items) do
          if other ~= item then
            others = true
            local at = teaching.first[from][other]
            started = started and math.min(started, at) or at
          end
        end
        local first_here = teaching.first[from][item]
        local now_there = (teaching.last[from] or {})[item] or 0
        local left_it = now_there < ((teaching.peak[from] or {})[item] or 0)
        for to, later in pairs(teaching.supplies) do
          local first_there = to ~= from and later[item] and teaching.first[to][item]
          if others and left_it and first_there and first_here < first_there then
            return { item = item, from = from, count = count, seconds = first_here - started }
          end
        end
      end
    end
    return nil
  end

  -- Split a chain off the teaching: the first machine's recipe for the in-between item;
  -- what is left is the recipe for what was taught.
  local function split_chain(teaching, chain)
    local supplies, order = {}, {}
    for item, count in pairs(teaching.supplies[chain.from]) do
      if item ~= chain.item then
        supplies[item] = count
      end
    end
    local rest = {}
    for _, entry in ipairs(teaching.order) do
      if entry.block == chain.from then
        if entry.item ~= chain.item then
          order[#order + 1] = entry
        end
      else
        rest[#rest + 1] = entry
      end
    end
    teaching.supplies[chain.from], teaching.order = nil, rest
    return logistics_recipes.draft(chain.item, { supplies = { [chain.from] = supplies },
      order = order, result = { block = chain.from, count = chain.count,
        seconds = chain.seconds } })
  end

  --- Stop watching and save the draft recipe. A chain (something made in one machine and
  -- carried to the next) gives two recipes: the second result is the first machine's.
  -- @treturn[1] table the recipe for what was taught
  -- @treturn[1] table|nil the recipe for the in-between item, when it was a chain
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function crafter.teach_finish()
    local teaching = crafter.teach_poll()
    crafter.teaching = nil
    if not teaching then
      return nil, "not teaching"
    end
    local chain = find_chain(teaching)
    local first_step = chain and split_chain(teaching, chain) or nil
    local draft, err = logistics_recipes.draft(teaching.item, teaching)
    if not draft then
      return nil, err
    end
    if first_step then
      logistics_scan.fill_slots(first_step, groups)
      local saved, save_error = crafter.set_recipe(first_step)
      if not saved then
        return nil, save_error
      end
      first_step = saved
    end
    -- What stays in the machine is no ingredient: no supply step for it.
    local keeps = kept_items(teaching, logistics_recipes.blocks(draft))
    if #keeps > 0 then
      draft.keeps = keeps
      local steps = {}
      for _, step in ipairs(draft.steps) do
        if not (step.kind == "supply" and logistics_recipes.is_kept(draft, step.item)) then
          steps[#steps + 1] = step
        end
      end
      draft.steps = steps
    end
    -- Fuel into a furnace's fuel slot, the rest into its input slot.
    logistics_scan.fill_slots(draft, groups)
    local old = recipes[teaching.item]
    if old then
      -- Keep what was tuned by hand.
      draft.retries, draft.scrap = old.retries, old.scrap
      draft.keeps = draft.keeps or old.keeps
    end
    local saved, save_error = crafter.set_recipe(draft)
    if not saved then
      return nil, save_error
    end
    return saved, first_step
  end

  function crafter.teach_cancel()
    crafter.teaching = nil
    return true
  end

  ---------------------------------------------------------------------------
  -- Teaching a cell: watch one set go through it
  ---------------------------------------------------------------------------

  -- The cell runner leaves a cell alone while it is taught (it would empty the outbox
  -- and feed the inbox), and nothing is offered for it.
  local function cell_teaching(name)
    local teaching = crafter.cell_teaching
    if teaching and clock() - teaching.started > logistics_crafter.TEACH_SECONDS then
      note("warn", "teaching the cell %s ran out of time", teaching.name)
      crafter.cell_teaching = nil
      teaching = nil
    end
    return teaching ~= nil and (name == nil or teaching.name == name)
  end
  crafter.is_cell_taught = cell_teaching

  --- Start watching a cell's inbox and outbox. Its runs pause meanwhile.
  -- @tparam string name
  -- @treturn[1] table the cell's definition
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function crafter.cell_teach_start(name)
    local def = cell_defs[name or ""]
    if not def or def.producer then
      return nil, "no cell called " .. tostring(name)
    end
    local state = crafter.cell_runner.state[name]
    if state and #state.inside > 0 then
      return nil, "the cell " .. name .. " is working: wait until it is done, or cancel its jobs"
    end
    -- Every feed chest is watched: what goes into any of them is an input.
    local last_in = {}
    for _, chest in ipairs(logistics_cells.feed_chests(def)) do
      last_in[chest] = node.contents(chest) or {}
    end
    crafter.cell_teaching = { name = name, started = clock(), inputs = {}, outputs = {},
      last_in = last_in, last_out = node.contents(def.outbox) or {}, gap = 0 }
    return def
  end

  -- What was added to a chest since the last look: [item] = count.
  local function added_since(before, now)
    local added = {}
    for item, count in pairs(now) do
      local more = count - (before[item] or 0)
      if more > 0 then
        added[item] = more
      end
    end
    return added
  end

  --- Look at the cell once. Items put into the inbox are inputs (counted as they arrive,
  -- so a funnel that pulls them on at once still counts); items arriving in the outbox
  -- are the result.
  -- @treturn table { inputs, outputs, first_in?, last_out_at?, changed_at?, gap, is_done }
  --   is_done: something came out and nothing new for twice the longest wait between
  --   outputs (at least 5 s), so a slow machine is not cut short.
  function crafter.cell_teach_poll()
    local teaching = crafter.cell_teaching
    if not teaching then
      return nil, "not teaching a cell"
    end
    local def = cell_defs[teaching.name]
    local now = clock()
    local outbox = node.contents(def.outbox) or {}
    for chest, before in pairs(teaching.last_in) do
      local inside = node.contents(chest) or {}
      for item, count in pairs(added_since(before, inside)) do
        teaching.inputs[item] = (teaching.inputs[item] or 0) + count
        teaching.first_in = teaching.first_in or now
        teaching.changed_at = now
      end
      teaching.last_in[chest] = inside
    end
    local out = added_since(teaching.last_out, outbox)
    if next(out) then
      teaching.gap = math.max(teaching.gap, now - (teaching.last_out_at or teaching.first_in
        or teaching.started))
      teaching.last_out_at, teaching.changed_at = now, now
      for item, count in pairs(out) do
        teaching.outputs[item] = (teaching.outputs[item] or 0) + count
      end
    end
    teaching.last_out = outbox
    local quiet = now - (teaching.changed_at or now)
    teaching.is_done = teaching.last_out_at ~= nil
      and quiet >= math.max(5, 2 * teaching.gap)
    return teaching
  end

  --- Stop watching: the recipe it learned (not saved yet: the player checks it first).
  -- The outbox is emptied into storage.
  -- @treturn[1] table recipe { item, makes, cell, inputs, timeout }
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function crafter.cell_teach_finish()
    local teaching = crafter.cell_teach_poll()
    crafter.cell_teaching = nil
    if not teaching then
      return nil, "not teaching a cell"
    end
    if next(teaching.inputs) == nil then
      return nil, "nothing was put into "
        .. table.concat(logistics_cells.feed_chests(cell_defs[teaching.name]), " or ")
    end
    -- The result is what came out most of (byproducts simply go to storage).
    local item, makes = nil, 0
    for each, count in pairs(teaching.outputs) do
      if count > makes or (count == makes and item and each < item) then
        item, makes = each, count
      end
    end
    if not item then
      return nil, "nothing came out of the outbox " .. cell_defs[teaching.name].outbox
    end
    node.retrieve(cell_defs[teaching.name].outbox)
    local took = (teaching.last_out_at or clock()) - (teaching.first_in or teaching.started)
    return { item = item, makes = makes, cell = teaching.name, inputs = teaching.inputs,
      timeout = math.max(10, math.ceil(took * 3)) }
  end

  function crafter.cell_teach_cancel()
    crafter.cell_teaching = nil
    return true
  end

  --- Which machines here could make an item, by kind: the library's and the built-in
  -- recipes say which kinds make it (for "show me once": the machine to pick first).
  -- @tparam string item
  -- @treturn {table...} { { kind, machines = { name... } } }, by kind
  function crafter.suggest(item)
    local kinds = {}
    local library = (crafter.library_recipes or {})[item]
    if library and library.kind then
      kinds[library.kind] = true
    end
    for _, kind in ipairs({ "@smelt", "@blast", "@smoke" }) do
      for _, def in ipairs(logistics_known.recipes(kind)) do
        if def.item == item then
          kinds[kind] = true
        end
      end
    end
    local by_kind = {}
    for name, stations in pairs(groups) do
      local kind = kind_of(stations)
      if kind and kinds[kind] then
        by_kind[kind] = by_kind[kind] or {}
        table.insert(by_kind[kind], "@" .. name)
      end
    end
    for name, def in pairs(cell_defs) do
      if def.kind and kinds[def.kind] then
        by_kind[def.kind] = by_kind[def.kind] or {}
        table.insert(by_kind[def.kind], name)
      end
    end
    local list = {}
    for kind, machines in pairs(by_kind) do
      table.sort(machines)
      list[#list + 1] = { kind = kind, machines = machines }
    end
    table.sort(list, function(a, b) return a.kind < b.kind end)
    return list
  end

  ---------------------------------------------------------------------------
  -- Setting up a place: the chests around something the node cannot see
  ---------------------------------------------------------------------------

  -- New blocks since the setup started, sorted.
  local function new_blocks(setup)
    local list = {}
    for _, row in ipairs(node.list_storages()) do
      if not setup.known[row.handle] and not row.is_missing then
        list[#list + 1] = row.handle
      end
    end
    table.sort(list)
    return list
  end

  local function end_place()
    crafter.place_setup = nil
    if real_node.set_new_role then
      real_node.set_new_role(nil)
    end
  end

  --- Start setting up a place (water, a Mana Pool, a belt line: a cell whose chests are
  -- found, not named). The node notes the blocks it sees now and holds new ones back (no
  -- storage role, so nothing is sorted into them) until the setup ends.
  -- @tparam string name
  -- @tparam[opt] string kind e.g. "@water"
  -- @treturn[1] table the setup (see place_poll)
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function crafter.place_start(name, kind)
    if type(name) ~= "string" or not name:match("^[%w_%-]+$") or #name > 24 then
      return nil, "place names use letters, digits, - and _ (at most 24)"
    end
    if cell_defs[name] or groups[name] then
      return nil, "there is a cell or machine group called " .. name .. " already"
    end
    local known = {}
    for _, row in ipairs(node.list_storages()) do
      known[row.handle] = true
    end
    if real_node.set_new_role then
      real_node.set_new_role("ignore")
    end
    crafter.place_setup = { name = name, kind = kind, phase = "build", known = known, new = {},
      feeds = {}, seen = {}, started = clock() }
    return crafter.place_setup
  end

  -- Was this item put into a feed chest (so a chest receiving it is where things come back)?
  local function was_fed(setup, item)
    for _, fed in pairs(setup.feeds) do
      if logistics.item_matches(item, fed) or logistics.item_matches(fed, item) then
        return true
      end
    end
    return false
  end

  --- Look once.
  -- @treturn table setup { name, kind, phase, new = { chest... }, feeds = { [chest] = item },
  --   returns?, travel? }; phases: build (waiting for new chests), feed (one item into each
  --   chest that feeds it; one that turns up in another new chest marks where things come
  --   back), return (put any item into the chest results come back to), ready
  function crafter.place_poll()
    local setup = crafter.place_setup
    if not setup then
      return nil, "not setting up a place"
    end
    setup.new = new_blocks(setup)
    if setup.phase == "build" or setup.phase == "ready" then
      return setup
    end
    local now = clock()
    for _, chest in ipairs(setup.new) do
      local inside = node.contents(chest) or {}
      local before = setup.seen[chest] or {}
      for item, count in pairs(inside) do
        if count > (before[item] or 0) and not setup.feeds[chest] and chest ~= setup.returns then
          if setup.phase == "return" or was_fed(setup, item) then
            setup.returns, setup.travel = chest, setup.fed_at and (now - setup.fed_at) or nil
            if setup.phase == "return" then
              setup.phase = "ready"
            end
          else
            setup.feeds[chest], setup.fed_at = item, now
          end
        end
      end
      setup.seen[chest] = inside
    end
    return setup
  end

  --- On to the next phase (the player says the build is done, or every feed chest got its
  -- item).
  -- @treturn[1] table setup
  -- @treturn[2] nil
  -- @treturn[2] string why not yet
  function crafter.place_next()
    local setup = crafter.place_poll()
    if not setup then
      return nil, "not setting up a place"
    end
    if setup.phase == "build" then
      if #setup.new == 0 then
        return nil, "no new chests yet: they show up once they are on the wired modem"
      end
      setup.phase = "feed"
      for _, chest in ipairs(setup.new) do
        setup.seen[chest] = node.contents(chest) or {}
      end
    elseif setup.phase == "feed" then
      if next(setup.feeds) == nil then
        return nil, "put one item into the chest that feeds it first"
      end
      if not setup.returns then
        local others = {}
        for _, chest in ipairs(setup.new) do
          if not setup.feeds[chest] then
            others[#others + 1] = chest
          end
        end
        if #others ~= 1 then
          setup.phase = "return" -- which one is it? the player shows it
          return setup
        end
        setup.returns = others[1] -- the only new chest left
      end
      setup.phase = "ready"
    end
    return setup
  end

  --- Make the place: a cell with the chests found (one feed chest: its inbox; several:
  -- a feed chest per item, one set per run). Their roles are set, what was put in as a
  -- marker goes back to storage, and new blocks get their usual role again.
  -- @treturn[1] table the cell's definition
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function crafter.place_finish()
    local setup = crafter.place_poll()
    if not setup or setup.phase ~= "ready" then
      return nil, "the place is not found yet"
    end
    local chests = {}
    for chest in pairs(setup.feeds) do
      chests[#chests + 1] = chest
    end
    table.sort(chests)
    local def = { kind = setup.kind, outbox = setup.returns }
    if #chests == 1 then
      def.inbox = chests[1]
    else
      def.feeds, def.mode = {}, "kit"
      for _, chest in ipairs(chests) do
        def.feeds[setup.feeds[chest]] = chest
      end
    end
    for _, chest in ipairs(chests) do
      local ok, err = node.set_storage({ storage = chest, role = "machine" })
      if not ok then
        return nil, err
      end
    end
    local ok, err = node.set_storage({ storage = setup.returns, role = "machine" })
    if not ok then
      return nil, err
    end
    local clean, cell_error = crafter.set_cell(setup.name, def)
    if not clean then
      return nil, cell_error
    end
    end_place()
    for _, chest in ipairs(chests) do
      node.retrieve(chest) -- the markers go back to storage
    end
    note("info", "place %s set up: %s in, %s out", setup.name, table.concat(chests, ", "),
      setup.returns)
    return clean
  end

  function crafter.place_cancel()
    end_place()
    return true
  end

  crafter.refresh_known()
  return crafter
end

return logistics_crafter

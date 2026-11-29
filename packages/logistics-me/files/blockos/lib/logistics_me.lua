--- The ME crafting unit "@me": an AE2 ME system crafts for CraftNet like a cell. Its
-- recipes are what the ME system can craft (listCraftableItems, read again every minute);
-- its slots are the crafting CPUs (getCraftingCPUs). A batch is one craftItem call; it is
-- done once isItemCrafting says no more and the node's stock of the item rose. AE2 uses
-- its own stock for ingredients, so CraftNet reserves nothing for it.
--
-- The bridge's API (AP 0.7) has no job id, no progress and no cancel: a cancelled batch
-- only stops being followed, the ME system finishes it anyway. Whether craftItem refuses
-- or queues a job with missing ingredients is not documented: it is treated as a failed
-- start and tried again, three times.
-- @module logistics_me

local logistics_me = {}

--- Seconds between reading the craftable items again.
logistics_me.REFRESH_SECONDS = 60
--- Seconds a batch may take before it counts as failed.
logistics_me.TIMEOUT_SECONDS = 600
--- Failed starts before a batch gives up.
logistics_me.STARTS = 3
--- Items one free CPU is offered for (a run makes one item; the hub caps bulk batches).
logistics_me.RUNS_PER_CPU = 256
--- The unit's name in capabilities and path orders.
logistics_me.UNIT = "@me"

--- How the bridge is found (tests replace it): a wrapped meBridge or nil.
logistics_me.env = {
  find = function()
    return peripheral.find("meBridge")
  end,
}

--- Create the runner.
-- @tparam table options
--   node    the logistics node (stored(item))
--   clock   function() -> seconds
--   note    function(level, format, ...)
--   finish  function(job, state, why)
-- @treturn table runner
function logistics_me.new(options)
  local clock, node = options.clock, options.node
  local runner = { refreshed_at = nil }

  local function bridge()
    local ok, found = pcall(logistics_me.env.find)
    return ok and found or nil
  end

  --- Is there an ME Bridge?
  function runner.available()
    return bridge() ~= nil
  end

  --- Keep the "@me" recipes in step with what the ME system can craft. Recipes of the
  -- node's own (taught, cells, library) win over ME ones of the same item.
  -- @tparam table recipes The crafter's recipes, changed in place.
  function runner.refresh(recipes)
    local now = clock()
    if runner.refreshed_at and now - runner.refreshed_at < logistics_me.REFRESH_SECONDS then
      return
    end
    runner.refreshed_at = now
    local craftable = {}
    local found = bridge()
    if found then
      local ok, items = pcall(found.listCraftableItems)
      for _, entry in ipairs(ok and type(items) == "table" and items or {}) do
        if type(entry) == "table" and type(entry.name) == "string" then
          craftable[entry.name] = true
        end
      end
    end
    for item, recipe in pairs(recipes) do
      if recipe.me and not craftable[item] then
        recipes[item] = nil
      end
    end
    for item in pairs(craftable) do
      if not recipes[item] then
        recipes[item] = { item = item, makes = 1, me = true, is_ready = true, steps = {},
          scrap = {}, retries = 0 }
      end
    end
  end

  local function cpus()
    local found = bridge()
    local ok, list = pcall(found and found.getCraftingCPUs or error)
    local total, busy = 0, 0
    for _, cpu in ipairs(ok and type(list) == "table" and list or {}) do
      total = total + 1
      if type(cpu) == "table" and cpu.isBusy then
        busy = busy + 1
      end
    end
    return total, busy
  end

  local function running(jobs)
    local count = 0
    for _, job in ipairs(jobs) do
      if job.me_run then
        count = count + 1
      end
    end
    return count
  end

  --- The unit for the capability map: { slots, busy, kind }.
  -- @tparam table jobs The crafter's ME jobs.
  function runner.unit(jobs)
    local total, busy = cpus()
    return { slots = total, busy = math.min(total, math.max(busy, running(jobs))),
      kind = logistics_me.UNIT }
  end

  --- How many CPUs are free (a job just started may not show as busy yet).
  -- @tparam table jobs
  -- @treturn number
  function runner.free(jobs)
    local total, busy = cpus()
    return math.max(0, total - math.max(busy, running(jobs)))
  end

  local function start(job, found, jobs)
    if runner.free(jobs) < 1 then
      job.note = "waiting for a free crafting CPU"
      return
    end
    -- Two batches of one item would both see the same rise in stock (the bridge follows
    -- crafts by item, not by job): one at a time.
    for _, other in ipairs(jobs) do
      if other ~= job and other.item == job.item and other.me_run then
        job.note = "waiting for the other batch of this item"
        return
      end
    end
    local want = job.count - job.made
    local base = node.stored(job.item)
    local ok, started, err = pcall(found.craftItem, { name = job.item, count = want })
    if ok and started then
      job.state, job.note = "running", nil
      job.me_run = { base = base, want = want, at = clock() }
      return
    end
    job.me_starts = (job.me_starts or 0) + 1
    job.note = "the ME system did not start it: " .. tostring(ok and err or started)
    if job.me_starts >= logistics_me.STARTS then
      options.finish(job, "failed", job.note)
    end
  end

  -- The job stopped crafting: count what came in, then done, or start again for the rest.
  -- The node's stock only changes when it reads its storage (every poll_seconds), so the
  -- count waits for two reads that ended after the stop; a node without the counter
  -- (tests, older nodes) is read on the next round of the crafter.
  local function settle(job, run)
    if not run.stopped_at then
      run.stopped_at = clock()
      run.reads_at_stop = node.reads
      return
    end
    if run.reads_at_stop and (node.reads or 0) < run.reads_at_stop + 2 then
      job.note = "counting what the ME system made"
      return
    end
    local made = math.max(0, math.min(run.want, node.stored(job.item) - run.base))
    job.made = job.made + made
    job.me_run = nil
    if job.made >= job.count then
      options.finish(job, "done")
    elseif made == 0 then
      job.me_starts = (job.me_starts or 0) + 1
      job.state, job.note = "queued", "the ME system made nothing"
      if job.me_starts >= logistics_me.STARTS then
        options.finish(job, "failed", job.note)
      end
    else
      job.state = "queued"
    end
  end

  --- One round of an ME job.
  -- @tparam table job
  -- @tparam table jobs Every ME job of the crafter (for free CPUs).
  function runner.tick(job, jobs)
    local found = bridge()
    if not found then
      job.note = "no ME Bridge on this node"
      return
    end
    local run = job.me_run
    if not run then
      return start(job, found, jobs)
    end
    local ok, crafting = pcall(found.isItemCrafting, { name = job.item })
    if ok and crafting and not run.stopped_at then
      if clock() - run.at > logistics_me.TIMEOUT_SECONDS then
        job.me_run = nil
        options.finish(job, "failed", "the ME system took too long")
      end
      return
    end
    settle(job, run)
  end

  return runner
end

return logistics_me

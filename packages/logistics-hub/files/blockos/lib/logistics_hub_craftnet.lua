--- The hub's CraftNet part: orders, refills and the jobs they send to crafting nodes.
-- Part of the hub (see logistics_hub): attached to a hub when it is made.
--
-- The books (craftnet_book) hold what players and watches want. Every round
-- (hub.craftnet_tick, after the levels and from the controller's loop) each open demand
-- that has no job gets one: the node with the recipe is asked to craft what is left,
-- tagged with the demand's job tag. The node's reports carry its jobs with their tags,
-- so progress, the end of a job and failures come back without asking. A job the node
-- never shows is forgotten after CRAFT_RETRY_SECONDS and sent again; a job for a
-- demand that is gone (cancelled) is stopped on its node.
--
-- Nothing is sent while the hub warms up after a restart: the totals are not known yet.
-- @module logistics_hub_craftnet

local logistics = import("logistics")
local logistics_hub = import("logistics_hub")
local craftnet_book = import("craftnet_book")

local logistics_hub_craftnet = {}

--- The books are saved at most this often (seconds) unless an id was handed out.
logistics_hub_craftnet.SAVE_SECONDS = 5

local OPEN_JOB = { queued = true, running = true, waiting = true }
local ENDED_JOB = { done = true, failed = true, cancelled = true }

--- Add this part's functions to a hub.
-- @tparam table hub
-- @tparam table internal What the hub shares with its parts.
function logistics_hub_craftnet.attach(hub, internal)
  local options, log = internal.options, internal.log
  local book_options = options.book or {}
  local book = craftnet_book.new({ now = book_options.now })
  book.restore(book_options.state)
  hub.book = book
  local saved_at = nil
  local function defer(job)
    (options.defer or function(work) work() end)(job)
  end

  local function raise(fields)
    local raise_alert = options.raise_alert
    if not raise_alert then
      return
    end
    fields.source = "logistics"
    defer(function() raise_alert(fields) end)
  end

  --- Save the books if they changed: right away when an id was handed out (ids must
  -- never repeat), else at most every SAVE_SECONDS.
  -- @tparam[opt] boolean force
  function hub.save_book(force)
    if not book.is_dirty or not book_options.save then
      return
    end
    local now = logistics_hub.env.clock()
    local is_due = force or book.ids_changed or not saved_at
      or now - saved_at >= logistics_hub_craftnet.SAVE_SECONDS
    if not is_due then
      return
    end
    local ok, err = book_options.save(book.state())
    if ok then
      book.saved()
      saved_at = now
    else
      log("could not save the crafting orders: %s", tostring(err))
    end
  end

  ---------------------------------------------------------------------------
  -- What nodes report
  ---------------------------------------------------------------------------

  local function crafting_of(name)
    local entry = hub.nodes[name]
    return entry and entry.report.crafting or nil
  end

  local function jobs_of(name)
    local crafting = crafting_of(name)
    return crafting and crafting.jobs or {}
  end

  -- An open job of the node for this item that has no tag (started before CraftNet).
  local function untagged_open_job(name, item)
    for _, job in ipairs(jobs_of(name)) do
      if job.item == item and job.tag == nil and OPEN_JOB[job.state] then
        return job
      end
    end
    return nil
  end

  -- Did the node's last job for this item fail? (Then wait longer before asking.)
  local function failed_last(name, item)
    for _, job in ipairs(jobs_of(name)) do
      if job.item == item then
        return job.state == "failed"
      end
    end
    return false
  end

  -- Are the ingredients of one run in storage somewhere?
  local function has_ingredients(name, item)
    local crafting = crafting_of(name)
    local needs = crafting and crafting.needs and crafting.needs[item]
    local totals = hub.totals()
    for ingredient, count in pairs(needs or {}) do
      if ((totals[ingredient] or {}).count or 0) < count then
        return false
      end
    end
    return true
  end

  -- Only the nodes a demand may use (its orderer's view); nil = every node.
  local function visible_for(demand)
    if not demand.nodes then
      return nil
    end
    local allowed = {}
    for _, name in ipairs(demand.nodes) do
      allowed[name] = true
    end
    return function(name)
      return allowed[name] == true
    end
  end

  local function stock_of(item)
    return ((hub.totals()[item] or {}).count) or 0
  end

  ---------------------------------------------------------------------------
  -- Delivering finished orders
  ---------------------------------------------------------------------------

  local function deliver(order)
    if order.is_delivering then
      return
    end
    order.is_delivering = true
    defer(function()
      local output = nil
      for _, row in ipairs(hub.list_storages()) do
        if row.node == order.output.node and row.handle == order.output.handle then
          output = row
        end
      end
      local result, err
      if output then
        result, err = hub.request(order.item, order.count, output)
      else
        err = "the output chest " .. tostring(order.output.handle) .. " is gone"
      end
      order.is_delivering = nil
      local moved = result and (result.moved or 0) or 0
      book.delivered(order, moved >= order.count, err or
        (result and moved < order.count and ("only " .. moved .. " reached the output")))
      hub.save_book()
    end)
  end

  ---------------------------------------------------------------------------
  -- One round
  ---------------------------------------------------------------------------

  local function held_alert(demand)
    local id = demand.order or demand.id -- what `logistics order resume` takes
    raise({ key = ("craft-held/" .. id):sub(1, 64), level = "warn",
      title = "Crafting " .. (demand.label or demand.item) .. " is held",
      text = tostring(demand.reason) .. " (logistics order resume " .. id .. ")" })
  end

  local function job_ended(demand, job)
    local result = book.end_job(demand, job.state, job.made, job.note)
    if result == "held" then
      held_alert(demand)
    end
    if job.state == "failed" then
      demand.asked_at = logistics_hub.env.clock()
    end
  end

  -- A demand with a job: follow it in its node's report.
  local function follow(demand, now)
    local job = demand.job
    local entry = hub.nodes[job.node]
    if job.untagged then
      if not (entry and untagged_open_job(job.node, demand.item)) then
        book.lose_job(demand)
      end
      return
    end
    for _, reported in ipairs(entry and jobs_of(job.node) or {}) do
      if reported.tag == job.tag then
        job.seen = true
        if ENDED_JOB[reported.state] then
          job_ended(demand, reported)
        else
          book.job_progress(demand, reported.made)
        end
        return
      end
    end
    -- Not in the report: not arrived yet, or lost on the way (or the node is gone).
    job.sent_at = job.sent_at or now
    if now - job.sent_at >= logistics_hub.CRAFT_RETRY_SECONDS then
      book.lose_job(demand, job.seen and "the node lost the job" or nil)
    end
  end

  -- A demand without a job: send one, or say why not.
  local function send(demand, now)
    local visible = visible_for(demand)
    local left = book.left(demand, stock_of(demand.item))
    if left <= 0 then
      return
    end
    local name = hub.crafter_for(demand.item, visible)
    if not name then
      book.block(demand, "no node has a recipe for " .. (demand.label or demand.item))
      return
    end
    if demand.target and untagged_open_job(name, demand.item) then
      book.adopt_job(demand, name)
      return
    end
    local wait = failed_last(name, demand.item) and logistics_hub.CRAFT_BACKOFF_SECONDS or 0
    if demand.asked_at and now - demand.asked_at < wait then
      return
    end
    if not has_ingredients(name, demand.item) then
      book.block(demand, "waiting for ingredients")
      return
    end
    local proxy = hub.nodes[name].proxy
    if not proxy.craft then
      book.block(demand, "node " .. name .. " cannot be asked to craft")
      return
    end
    local tag = book.start_job(demand, name, left)
    demand.job.sent_at, demand.asked_at = now, now
    defer(function()
      local result, err = proxy.craft(demand.item, left, tag)
      if not result and demand.job and demand.job.tag == tag then
        book.lose_job(demand, tostring(err))
      end
    end)
  end

  -- Jobs on nodes for demands that are gone or moved on: stop them (asked again at most
  -- every CRAFT_RETRY_SECONDS while the node still shows the job).
  local stopping = {} -- [tag] = clock of the last stop sent
  local function stop_orphans(now)
    for name, entry in pairs(hub.nodes) do
      for _, job in ipairs(jobs_of(name)) do
        if job.tag and OPEN_JOB[job.state] then
          local demand, is_known = book.by_tag(job.tag)
          local id = craftnet_book.parse_tag(job.tag)
          local is_ours = id ~= nil and (is_known or id < book.next_id)
          local last = stopping[job.tag]
          local is_due = not last or now - last >= logistics_hub.CRAFT_RETRY_SECONDS
          if not demand and is_ours and is_due and entry.proxy.craft_cancel then
            local item, tag = job.item, job.tag
            stopping[tag] = now
            defer(function() entry.proxy.craft_cancel(item, tag) end)
          end
        end
      end
    end
  end

  --- One CraftNet round: follow jobs, send new ones, deliver finished orders, save.
  function hub.craftnet_tick()
    if hub.is_warming() then
      return
    end
    local now = logistics_hub.env.clock()
    book.prune()
    for _, demand in ipairs(book.open()) do
      if demand.job then
        follow(demand, now)
      end
      if not demand.job and (demand.state == "open" or demand.state == "blocked") then
        send(demand, now)
      end
    end
    for _, order in pairs(book.orders) do
      if order.state == "delivering" then
        deliver(order)
      end
    end
    stop_orphans(now)
    hub.save_book()
  end

  --- Keep stocked: low watched items with a recipe get a level demand; stocked ones lose
  -- it (hub.check_levels calls this).
  -- @tparam table states [item] = level state
  function hub.keep_stocked(states)
    for item, state in pairs(states) do
      local watch = hub.config.watches[item]
      if state.is_low and watch and hub.crafter_for(item) then
        book.set_level(item, logistics.recovery_level(watch), state.label)
      elseif not state.is_low then
        book.drop_level(item)
      end
    end
    for item in pairs(book.levels) do
      if not states[item] then
        book.drop_level(item) -- no longer watched
      end
    end
    hub.craftnet_tick()
  end

  ---------------------------------------------------------------------------
  -- Players
  ---------------------------------------------------------------------------

  --- Place an order.
  -- @tparam string item
  -- @tparam number count
  -- @tparam[opt] table output A storage row (from list_storages) to deliver to.
  -- @tparam[opt] string by Who ordered it.
  -- @tparam[opt] function visible The orderer's view of the nodes.
  -- @tparam[opt] string label
  -- @treturn[1] table { order = id, item, count, state, node? }
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function hub.order(item, count, output, by, visible, label)
    if not hub.crafter_for(item, visible) then
      return nil, "no node has a recipe for " .. (label or item)
    end
    local nodes = nil
    if visible then
      nodes = hub.node_names(visible)
    end
    local order, demand_or_error = book.order({ item = item, count = count, label = label,
      by = by, nodes = nodes,
      output = output and { node = output.node, handle = output.handle } or nil })
    if not order then
      return nil, demand_or_error
    end
    hub.save_book(true)
    hub.craftnet_tick()
    local demand = book.demands[order.demand]
    return { order = order.id, item = item, count = order.count,
      state = demand and demand.state or order.state,
      node = demand and demand.job and demand.job.node,
      reason = demand and demand.reason }
  end

  --- Orders and refills, newest first.
  -- @treturn {table...}
  function hub.orders()
    return book.list()
  end

  --- Cancel an order or a refill; its running jobs stop on their nodes.
  -- @tparam number id
  -- @treturn[1] table { stopped }
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function hub.order_cancel(id)
    local stop, err = book.cancel(id)
    if not stop then
      return nil, err
    end
    for _, job in ipairs(stop) do
      local entry = hub.nodes[job.node]
      if entry and entry.proxy.craft_cancel then
        defer(function() entry.proxy.craft_cancel(job.item, job.tag) end)
      end
    end
    hub.save_book(true)
    return { stopped = #stop }
  end

  --- Resume a held order or refill.
  -- @tparam number id
  -- @treturn[1] table {}
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function hub.order_resume(id)
    local ok, err = book.resume(id)
    if not ok then
      return nil, err
    end
    raise({ key = ("craft-held/" .. id):sub(1, 64), level = "ok",
      title = "Crafting order #" .. id .. " resumed" })
    hub.save_book(true)
    hub.craftnet_tick()
    return {}
  end
end

return logistics_hub_craftnet

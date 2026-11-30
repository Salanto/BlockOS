--- The hub's CraftNet part: orders, refills, and the batches crafting nodes work on.
-- Part of the hub (see logistics_hub): attached to a hub when it is made.
--
-- The books (craftnet_book) hold what players and watches want. Work goes out in two
-- ways:
--
--   claim  a node with free machines asks (hub.claim) and gets batches of the most
--          urgent demands it can start now. Nothing is handed out in advance, so new
--          machines help at once and a lost node simply stops asking.
--   push   a node that does not ask (older crafter) is sent its job, as before.
--
-- Every batch reserves the ingredients it was given and holds a lease. Its node renews
-- the lease by reporting the job (with the batch's tag) every round; a lease that runs
-- out gives the rest of the work back. Free stock = stock - reserved - held, and that is
-- what players can request.
--
-- Chains: every round each open demand is checked against its recipe. Whatever its
-- ingredients lack beyond free stock, what is held for it and what its child demands
-- will still bring, becomes a child demand (when some node can make it), with the
-- order's priority. What a child makes is held for its parent. A recipe that would need
-- its own result (a loop) or a chain deeper than MAX_DEPTH is refused, and a demand
-- whose ingredient nothing makes is blocked with the reason.
--
-- The library: recipes kept on the hub that name a cell kind (@smelt) instead of a node,
-- so every node with a cell of that kind can run them. Nodes fetch it when the version in
-- a claim answer changes. A path order per item says which kind to prefer when several
-- nodes can make it.
--
-- Nothing is handed out while the hub warms up after a restart: stock is not known yet.
-- @module logistics_hub_craftnet

local logistics = import("logistics")
local logistics_hub = import("logistics_hub")
local craftnet_book = import("craftnet_book")

local logistics_hub_craftnet = {}

--- The books are saved at most this often (seconds) unless an id was handed out.
logistics_hub_craftnet.SAVE_SECONDS = 5
--- A new batch must show up in a report within this long, or it is given back.
logistics_hub_craftnet.FIRST_LEASE_SECONDS = 30
--- A batch its node reports keeps its lease this long after the last report.
logistics_hub_craftnet.LEASE_SECONDS = 120
--- Most runs one batch takes, so a big order spreads over every free machine.
logistics_hub_craftnet.MAX_BATCH_RUNS = 16
--- Most items one batch of a bulk unit (an ME system: free = { runs, makes, bulk }) gets.
logistics_hub_craftnet.MAX_BULK_RUNS = 256
--- How long a node waits before asking again when there was nothing for it.
logistics_hub_craftnet.WAIT_SECONDS = 5
--- Answers to recent claims, by ask id (a repeated ask gets the same answer).
logistics_hub_craftnet.KEEP_ANSWERS = 64
--- Deepest chain (an order's ingredients' ingredients ...).
logistics_hub_craftnet.MAX_DEPTH = 8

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
  -- The library: { version, recipes = { [item] = recipe }, order = { [item] = { kind... } } }
  local library_options = options.library or {}
  local library = type(library_options.state) == "table" and library_options.state or {}
  library.recipes = type(library.recipes) == "table" and library.recipes or {}
  library.order = type(library.order) == "table" and library.order or {}
  library.version = tonumber(library.version) or 0
  hub.library = library
  local answers, answer_order = {}, {} -- recent claim answers by "node/ask"
  local stopping = {} -- [tag] = clock of the last stop sent for a stray job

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

  --- Save the books if they changed: right away when asked or when an id was handed out
  -- (ids must never repeat), else at most every SAVE_SECONDS.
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
  -- Stock and what nodes report
  ---------------------------------------------------------------------------

  --- How many of an item nobody has claimed: stock - reserved - held.
  -- @tparam string item
  -- @tparam[opt] function visible
  -- @treturn number free
  -- @treturn number reserved (and held) for crafting
  function hub.free_stock(item, visible)
    local stock = ((hub.totals(visible)[item] or {}).count) or 0
    local taken = (book.reserved()[item] or 0) + (book.held()[item] or 0)
    return math.max(0, stock - taken), taken
  end

  --- How many of an item a caller may take: free stock plus what is set aside for it.
  -- @tparam string item
  -- @tparam[opt] function visible
  -- @tparam[opt] number own Reserved or held items the caller may use as well.
  -- @treturn number may take
  -- @treturn number reserved and held for others
  function hub.free_for(item, visible, own)
    local free, taken = hub.free_stock(item, visible)
    own = math.max(0, math.min(own or 0, taken))
    return free + own, taken - own
  end

  --- What a batch reserved, by its tag: [item] = count (empty for an unknown tag).
  -- @tparam[opt] string tag
  -- @treturn table
  function hub.reserved_by(tag)
    local _, batch = book.by_tag(tag or "")
    return batch and batch.reserved or {}
  end

  local function crafting_of(name)
    local entry = hub.nodes[name]
    return entry and entry.report.crafting or nil
  end

  local function jobs_of(name)
    local crafting = crafting_of(name)
    return crafting and crafting.jobs or {}
  end

  -- Does the node ask for work itself (a crafter that claims)?
  local function claims(name)
    local crafting = crafting_of(name)
    return crafting ~= nil and crafting.claims == true
  end

  local function untagged_open_job(name, item)
    for _, job in ipairs(jobs_of(name)) do
      if job.item == item and job.tag == nil and OPEN_JOB[job.state] then
        return job
      end
    end
    return nil
  end

  local function failed_last(name, item)
    for _, job in ipairs(jobs_of(name)) do
      if job.item == item then
        return job.state == "failed"
      end
    end
    return false
  end

  -- What one run of the node's recipe for an item takes: [ingredient] = count.
  local function needs_of(name, item)
    local crafting = crafting_of(name)
    return crafting and crafting.needs and crafting.needs[item] or {}
  end

  -- How many one run of the node's recipe makes.
  local function makes_of(name, item)
    local crafting = crafting_of(name)
    local makes = crafting and crafting.makes and crafting.makes[item]
    return math.max(1, math.floor(tonumber(makes) or 1))
  end

  -- What a demand may use of an ingredient: free stock plus what is held for it.
  local function available_for(demand, ingredient)
    return hub.free_stock(ingredient) + book.hold_of(demand.id, ingredient)
  end

  -- How many runs the stock covers for a demand (at most `most`).
  local function runs_covered(needs, most, demand)
    local runs = most
    for ingredient, count in pairs(needs) do
      if count > 0 then
        local have = demand and available_for(demand, ingredient) or hub.free_stock(ingredient)
        runs = math.min(runs, math.floor(have / count))
      end
    end
    return math.max(0, runs)
  end

  local function scaled(needs, runs)
    local result = {}
    for ingredient, count in pairs(needs) do
      result[ingredient] = count * runs
    end
    return result
  end

  -- Only the nodes a demand may use (its orderer's view); nil = every node.
  local function allows(demand, name)
    if not demand.nodes then
      return true
    end
    for _, allowed in ipairs(demand.nodes) do
      if allowed == name then
        return true
      end
    end
    return false
  end

  local function visible_for(demand)
    if not demand.nodes then
      return nil
    end
    return function(name)
      return allows(demand, name)
    end
  end

  ---------------------------------------------------------------------------
  -- Following batches
  ---------------------------------------------------------------------------

  local function held_alert(demand)
    local id = demand.order or demand.id -- what `logistics order resume` takes
    raise({ key = ("craft-held/" .. id):sub(1, 64), level = "warn",
      title = "Crafting " .. (demand.label or demand.item) .. " is held",
      text = tostring(demand.reason) .. " (logistics order resume " .. id .. ")" })
  end

  local function batch_ended(demand, tag, job)
    local result = book.end_batch(demand, tag, job.state, job.made, job.note)
    if result == "held" then
      held_alert(demand)
    end
    if job.state == "failed" then
      demand.asked_at = logistics_hub.env.clock()
    end
  end

  -- One batch: renew its lease from its node's report, or give it back.
  local function follow_batch(demand, tag, batch, now)
    if batch.untagged then
      if not (hub.nodes[batch.node] and untagged_open_job(batch.node, demand.item)) then
        book.lose_batch(demand, tag)
      end
      return
    end
    for _, job in ipairs(jobs_of(batch.node)) do
      if job.tag == tag then
        batch.seen = true
        batch.lease_until = now + logistics_hub_craftnet.LEASE_SECONDS
        if ENDED_JOB[job.state] then
          batch_ended(demand, tag, job)
        else
          book.progress(demand, tag, job.made)
        end
        return
      end
    end
    -- Not reported (yet): the lease decides. After a restart every batch gets a full one.
    batch.lease_until = batch.lease_until or (now + logistics_hub_craftnet.LEASE_SECONDS)
    if now >= batch.lease_until then
      book.lose_batch(demand, tag, batch.seen and ("node " .. batch.node .. " lost a batch")
        or nil)
    end
  end

  ---------------------------------------------------------------------------
  -- Pushing to nodes that do not ask
  ---------------------------------------------------------------------------

  local function push(demand, now)
    local visible = visible_for(demand)
    local left = book.left(demand, hub.free_stock(demand.item))
    if left <= 0 then
      return
    end
    local name = hub.crafter_for(demand.item, visible)
    if not name then
      book.block(demand, "no node has a recipe for " .. (demand.label or demand.item))
      return
    end
    if claims(name) then
      return -- it asks for work itself; nothing to push
    end
    if demand.target and untagged_open_job(name, demand.item) then
      book.adopt(demand, name)
      return
    end
    for _, batch in pairs(demand.batches) do
      if batch.node == name then
        return -- one pushed job per node at a time
      end
    end
    local wait = failed_last(name, demand.item) and logistics_hub.CRAFT_BACKOFF_SECONDS or 0
    if demand.asked_at and now - demand.asked_at < wait then
      return
    end
    local needs = needs_of(name, demand.item)
    if runs_covered(needs, 1, demand) < 1 then
      book.block(demand, "waiting for ingredients")
      return
    end
    local proxy = hub.nodes[name].proxy
    if not proxy.craft then
      book.block(demand, "node " .. name .. " cannot be asked to craft")
      return
    end
    local tag = book.start_batch(demand, name, left, { reserved = needs, pushed = true,
      lease_until = now + logistics_hub_craftnet.FIRST_LEASE_SECONDS })
    book.take_hold(demand.id, needs)
    demand.asked_at = now
    defer(function()
      local result, err = proxy.craft(demand.item, left, tag)
      if not result and demand.batches[tag] then
        book.lose_batch(demand, tag, tostring(err))
      end
    end)
  end

  -- Jobs on nodes whose batch is gone (cancelled, given back, from before a restart
  -- that lost it): stop them, at most once every CRAFT_RETRY_SECONDS each.
  local function stop_strays(now)
    for name, entry in pairs(hub.nodes) do
      for _, job in ipairs(jobs_of(name)) do
        if job.tag and OPEN_JOB[job.state] then
          local demand = book.by_tag(job.tag)
          local id = craftnet_book.parse_tag(job.tag)
          local last = stopping[job.tag]
          local is_due = not last or now - last >= logistics_hub.CRAFT_RETRY_SECONDS
          if not demand and id and id < book.next_id and is_due and entry.proxy.craft_cancel then
            local item, tag = job.item, job.tag
            stopping[tag] = now
            defer(function() entry.proxy.craft_cancel(item, tag) end)
          end
        end
      end
    end
  end

  -- Finished orders with an output: carry the items there.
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
        result, err = hub.request(order.item, order.count, output, nil, nil,
          { held = order.count })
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
  -- Chains
  ---------------------------------------------------------------------------

  local function label_of(item)
    return ((hub.totals()[item] or {}).label) or item
  end

  -- The recipe for an item: among online nodes that have one, the first whose kind comes
  -- first in the item's path order (library.order), else the first by name.
  -- @treturn string|nil node, table needs per run, number makes per run
  local function recipe_for(item, visible)
    local order = library.order[item] or {}
    local best, best_rank = nil, math.huge
    for _, name in ipairs(hub.node_names(visible)) do
      local entry = hub.nodes[name]
      local crafting = entry.report.crafting
      if crafting and not internal.is_stale(entry) then
        for _, craftable in ipairs(crafting.recipes or {}) do
          if craftable == item then
            local kind = crafting.kinds and crafting.kinds[item]
            local rank = #order + 1
            for index, wanted in ipairs(order) do
              if wanted == kind then
                rank = index
              end
            end
            if rank < best_rank then
              best, best_rank = name, rank
            end
          end
        end
      end
    end
    if best then
      return best, needs_of(best, item), makes_of(best, item)
    end
    return nil
  end

  local function has_ancestor(demand, item)
    local each = demand.parent and book.demands[demand.parent]
    while each do
      if each.item == item then
        return true
      end
      each = each.parent and book.demands[each.parent]
    end
    return false
  end

  local LIVE = { open = true, blocked = true, held = true }

  -- What the demand's child demands for an ingredient will still bring.
  local function coming(demand, ingredient)
    local total = 0
    for _, child in ipairs(book.children(demand.id)) do
      if child.item == ingredient and LIVE[child.state] then
        total = total + math.max(0, child.want - book.made(child))
      end
    end
    return total
  end

  -- Post child demands for what the demand's ingredients lack (see the module comment).
  local function expand(demand)
    local left = book.left(demand, hub.free_stock(demand.item))
    if left <= 0 then
      return
    end
    local name, needs, makes = recipe_for(demand.item, visible_for(demand))
    if not name then
      book.block(demand, "no node has a recipe for " .. (demand.label or demand.item))
      return
    end
    local runs = math.ceil(left / makes)
    local missing = {}
    local ingredients = {}
    for ingredient in pairs(needs) do
      ingredients[#ingredients + 1] = ingredient
    end
    table.sort(ingredients)
    for _, ingredient in ipairs(ingredients) do
      local short = needs[ingredient] * runs - available_for(demand, ingredient)
        - coming(demand, ingredient)
      if short > 0 then
        local label = label_of(ingredient)
        if has_ancestor(demand, ingredient) or ingredient == demand.item then
          missing[#missing + 1] = short .. " " .. label .. " (its recipe needs itself)"
        elseif (demand.depth or 0) >= logistics_hub_craftnet.MAX_DEPTH then
          missing[#missing + 1] = short .. " " .. label .. " (chain too deep)"
        elseif recipe_for(ingredient, visible_for(demand)) then
          local child, err = book.child(demand, ingredient, short, label)
          if not child then
            missing[#missing + 1] = short .. " " .. label .. " (" .. tostring(err) .. ")"
          end
        else
          missing[#missing + 1] = short .. " " .. label .. " (nothing makes it)"
        end
      end
    end
    if #missing > 0 then
      book.block(demand, "needs " .. table.concat(missing, ", "))
    else
      book.unblock(demand) -- whatever it waited for is coming; claims say if not
    end
  end

  -- Child demands whose parent finished or went away: stop and drop them.
  local function drop_orphans(now)
    for _, demand in pairs(book.demands) do
      local parent = demand.parent and book.demands[demand.parent]
      local is_orphan = demand.parent and (not parent or not LIVE[parent.state])
      if is_orphan and demand.state ~= "done" then
        for _, job in ipairs(book.drop(demand)) do
          local entry = hub.nodes[job.node]
          if entry and entry.proxy.craft_cancel then
            stopping[job.tag] = now
            defer(function() entry.proxy.craft_cancel(job.item, job.tag) end)
          end
        end
      elseif is_orphan then
        book.drop(demand)
      end
    end
  end

  -- How many of an item could still be made from what is left (`left(item)`), following
  -- recipes down at most a few levels. Nothing is changed.
  local function makeable(item, left, visible, depth)
    local name, needs, makes = recipe_for(item, visible)
    if not name or depth > 3 then
      return 0
    end
    local runs = math.huge
    for ingredient, per_run in pairs(needs) do
      if per_run > 0 then
        local have = left(ingredient) + makeable(ingredient, left, visible, depth + 1)
        runs = math.min(runs, math.floor(have / per_run))
      end
    end
    if runs == math.huge then
      return 0
    end
    return runs * makes
  end

  --- What an order would take: what gets made, what comes out of stock, what is missing.
  -- Nothing is reserved; it is an estimate from stock as it is now.
  -- @tparam string item
  -- @tparam number count
  -- @tparam[opt] function visible
  -- @treturn table
  --   make, use, missing  [item] = n: made, taken from stock, nothing makes it
  --   ok                  nothing is missing
  --   steps               what gets made, ingredients first: { item, count, runs, makes, node,
  --                       kind?, needs = { [item] = per run } }
  --   left                [item] = free stock after the order, for every item it uses
  --   used_up             { { item, count, can_make } }: items the order empties, and how many
  --                       more the network could still make from what is left (0: nothing
  --                       here makes more; a player should be told)
  function hub.preview(item, count, visible)
    local free, make, use, missing = {}, {}, {}, {}
    local steps, step_of = {}, {}
    local function stock(each)
      if free[each] == nil then
        free[each] = hub.free_stock(each, visible)
      end
      return free[each]
    end
    local craft
    local function need(each, amount, path, depth)
      local take = math.min(stock(each), amount)
      if take > 0 then
        free[each] = free[each] - take
        use[each] = (use[each] or 0) + take
      end
      if amount - take > 0 then
        craft(each, amount - take, path, depth)
      end
    end
    function craft(each, amount, path, depth)
      local name, needs, makes = recipe_for(each, visible)
      if not name or path[each] or depth > logistics_hub_craftnet.MAX_DEPTH then
        missing[each] = (missing[each] or 0) + amount
        return
      end
      local runs = math.ceil(amount / makes)
      make[each] = (make[each] or 0) + runs * makes
      path[each] = true
      for ingredient, per_run in pairs(needs) do
        need(ingredient, per_run * runs, path, depth + 1)
      end
      path[each] = nil
      -- After its ingredients: the list reads in the order things get made.
      local step = step_of[each]
      if step then
        step.runs, step.count = step.runs + runs, step.count + runs * makes
      else
        local crafting = crafting_of(name)
        step = { item = each, count = runs * makes, runs = runs, makes = makes, node = name,
          kind = crafting and crafting.kinds and crafting.kinds[each] or nil, needs = {} }
        for ingredient, per_run in pairs(needs) do
          step.needs[ingredient] = per_run -- its own copy: the report's table stays the node's
        end
        step_of[each] = step
        steps[#steps + 1] = step
      end
    end
    craft(item, count, {}, 0)
    local left, used_up = {}, {}
    -- What is left: the preview's count where it looked, else free stock as it is.
    local function after(each)
      return free[each] ~= nil and free[each] or hub.free_stock(each, visible)
    end
    for each, taken in pairs(use) do
      left[each] = free[each]
      if free[each] <= 0 then
        used_up[#used_up + 1] = { item = each, count = taken,
          can_make = makeable(each, after, visible, 0) }
      end
    end
    table.sort(used_up, function(a, b) return a.item < b.item end)
    return { make = make, use = use, missing = missing, ok = next(missing) == nil,
      steps = steps, left = left, used_up = used_up }
  end

  --- An order's chain, with each part's state and why it waits, and its log.
  -- @tparam number id
  -- @treturn[1] table see craftnet_book.tree
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function hub.order_status(id)
    return book.tree(id)
  end

  --- One CraftNet round: expand chains, renew or give back leases, push to nodes that do
  -- not ask, deliver finished orders, stop stray jobs, save.
  -- Hold chests: tell each node that has one how many of each held item to keep there
  -- (out of reach of AE2, terminals and players). Held items are given to the nodes with
  -- a hold chest that store them, by name. Sent when it changes, and every minute.
  -- Filtered chests win across the network: every node with a port learns the filters of
  -- the other nodes' storage chests, so its inputs send those items there (sent when it
  -- changes, and every minute).
  local away_sent = {}
  local function sync_away(now)
    for name, entry in pairs(hub.nodes) do
      local has_port = false
      for _, block in ipairs(entry.report.blocks or {}) do
        if block.role == "port" then
          has_port = true
        end
      end
      if has_port and not internal.is_stale(entry) and entry.proxy and entry.proxy.away_sync then
        local items = hub.filters_elsewhere(name)
        local key = table.concat(items, ",")
        local sent = away_sent[name]
        if not sent or sent.key ~= key or now - sent.at >= 60 then
          away_sent[name] = { key = key, at = now }
          defer(function() entry.proxy.away_sync(items) end)
        end
      end
    end
  end

  local sync_holds
  local hold_sent = {}
  function sync_holds(now)
    local names = {}
    for name, entry in pairs(hub.nodes) do
      if entry.report.hold and not internal.is_stale(entry) then
        names[#names + 1] = name
      end
    end
    table.sort(names)
    local targets = {}
    for _, name in ipairs(names) do
      targets[name] = {}
    end
    for item, count in pairs(book.held()) do
      local left = count
      for _, name in ipairs(names) do
        local here = math.min(left, internal.count_on(hub.nodes[name], item))
        if here > 0 then
          targets[name][item], left = here, left - here
        end
      end
    end
    hub.hold_targets = targets -- what each node keeps in its hold chests (tidy leaves it)
    for name, items in pairs(targets) do
      local key = textutils.serialise(items, { compact = true })
      local sent = hold_sent[name]
      if not sent or sent.key ~= key or now - sent.at >= 60 then
        hold_sent[name] = { key = key, at = now }
        local entry = hub.nodes[name]
        if entry.proxy and entry.proxy.hold_sync then
          defer(function() entry.proxy.hold_sync(items) end)
        end
      end
    end
  end

  function hub.craftnet_tick()
    if hub.is_warming() then
      return
    end
    local now = logistics_hub.env.clock()
    book.prune()
    drop_orphans(now)
    for _, demand in ipairs(book.open()) do
      expand(demand)
    end
    for _, demand in ipairs(book.open()) do
      for tag, batch in pairs(demand.batches) do
        follow_batch(demand, tag, batch, now)
      end
      if demand.state == "open" or demand.state == "blocked" then
        push(demand, now)
      end
    end
    for _, order in pairs(book.orders) do
      if order.state == "delivering" then
        deliver(order)
      end
    end
    stop_strays(now)
    sync_holds(now)
    sync_away(now)
    hub.save_book()
  end

  ---------------------------------------------------------------------------
  -- Claims: nodes ask for work
  ---------------------------------------------------------------------------

  local function remember(key, answer)
    answers[key] = answer
    answer_order[#answer_order + 1] = key
    while #answer_order > logistics_hub_craftnet.KEEP_ANSWERS do
      answers[table.remove(answer_order, 1)] = nil
    end
  end

  -- Demands the node could work on now, most urgent first: { demand, item }.
  local function candidates(name, free)
    local list = {}
    for item in pairs(free) do
      for _, demand in ipairs(book.open(item)) do
        if allows(demand, name) and book.left(demand, hub.free_stock(item)) > 0 then
          list[#list + 1] = demand
        end
      end
    end
    table.sort(list, craftnet_book.before)
    return list
  end

  --- A node with free machines asks for work.
  -- @tparam string name The node.
  -- @tparam string ask Its id for this ask: asking again with the same id (a lost
  --   answer) gets the same answer, never a second set of batches.
  -- @tparam table free [item] = { runs, makes }: how many runs of each recipe it could
  --   start right now, and how many one run makes.
  -- @treturn table { batches = { { tag, item, count } } } or { wait = seconds }
  function hub.claim(name, ask, free)
    local key = name .. "/" .. tostring(ask)
    if answers[key] then
      return answers[key]
    end
    local wait = { wait = logistics_hub_craftnet.WAIT_SECONDS, library = library.version }
    if hub.is_warming() or not hub.nodes[name] then
      return wait
    end
    local now = logistics_hub.env.clock()
    local room = {}
    for item, offer in pairs(free) do
      -- A bulk unit (an ME system) makes any amount in one go; machines are capped.
      local most = offer.bulk and logistics_hub_craftnet.MAX_BULK_RUNS
        or logistics_hub_craftnet.MAX_BATCH_RUNS
      room[item] = math.min(math.floor(offer.runs or 0), most)
    end
    local batches = {}
    for _, demand in ipairs(candidates(name, free)) do
      local item = demand.item
      local makes = math.max(1, math.floor(free[item].makes or 1))
      local left = book.left(demand, hub.free_stock(item))
      local runs = math.min(room[item], math.ceil(left / makes))
      local needs = needs_of(name, item)
      runs = runs_covered(needs, runs, demand)
      if runs >= 1 then
        local reserved = scaled(needs, runs)
        local tag = book.start_batch(demand, name, runs * makes, { reserved = reserved,
          lease_until = now + logistics_hub_craftnet.FIRST_LEASE_SECONDS })
        book.take_hold(demand.id, reserved)
        room[item] = room[item] - runs
        batches[#batches + 1] = { tag = tag, item = item, count = runs * makes }
      elseif room[item] > 0 then
        book.block(demand, "waiting for ingredients")
      end
    end
    local answer = { wait = wait.wait, library = library.version }
    if #batches > 0 then
      answer = { batches = batches, library = library.version }
      hub.save_book(true) -- saved before the node hears of it
    end
    remember(key, answer)
    return answer
  end

  ---------------------------------------------------------------------------
  -- Keep stocked
  ---------------------------------------------------------------------------

  --- Low watched items with a recipe get a level demand; stocked ones lose it
  -- (hub.check_levels calls this).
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
  -- What the network can do
  ---------------------------------------------------------------------------

  --- Machine slots per node and in total (from the units crafting nodes report).
  -- @tparam[opt] function visible
  -- @treturn table { nodes = { { name, online, units = { [unit] = { slots, busy } },
  --   recipes } }, totals = { [unit] = { slots, busy, nodes } } }
  function hub.capabilities(visible)
    local result = { nodes = {}, totals = {} }
    for _, name in ipairs(hub.node_names(visible)) do
      local entry = hub.nodes[name]
      local crafting = entry.report.crafting
      if crafting then
        local row = { name = name, online = not internal.is_stale(entry),
          units = crafting.units or {}, recipes = #(crafting.recipes or {}),
          kind = entry.report.kind, load = crafting.load }
        result.nodes[#result.nodes + 1] = row
        local counted = {}
        for unit, figures in pairs(row.units) do
          -- Cells add up by their kind (@smelt over every node); the rest by name.
          local name_of_total = type(figures.kind) == "string" and figures.kind or unit
          local total = result.totals[name_of_total] or { slots = 0, busy = 0, nodes = 0 }
          if row.online then
            total.slots = total.slots + (figures.slots or 0)
            total.busy = total.busy + (figures.busy or 0)
          end
          if not counted[name_of_total] then
            counted[name_of_total] = true
            total.nodes = total.nodes + 1
          end
          result.totals[name_of_total] = total
        end
      end
    end
    -- What can be made, and the gaps.
    local craftable, kinds_used = {}, {}
    for _, name in ipairs(hub.node_names(visible)) do
      local entry = hub.nodes[name]
      local crafting = entry.report.crafting
      if crafting and not internal.is_stale(entry) then
        for _, item in ipairs(crafting.recipes or {}) do
          craftable[item] = true
          local kind = crafting.kinds and crafting.kinds[item]
          if kind then
            kinds_used[kind] = true
          end
        end
      end
    end
    local no_machine = {}
    for item, recipe in pairs(library.recipes) do
      kinds_used[recipe.kind] = true
      local total = result.totals[recipe.kind]
      if total and total.slots > 0 then
        craftable[item] = true
      else
        no_machine[recipe.kind] = (no_machine[recipe.kind] or 0) + 1
      end
    end
    result.craftable, result.single_node = 0, {}
    result.no_machine, result.no_recipe = no_machine, {}
    for _ in pairs(craftable) do
      result.craftable = result.craftable + 1
    end
    for unit, total in pairs(result.totals) do
      if total.nodes == 1 and total.slots > 0 then
        result.single_node[#result.single_node + 1] = unit
      end
      if unit:sub(1, 1) == "@" and not kinds_used[unit] then
        result.no_recipe[#result.no_recipe + 1] = unit
      end
    end
    table.sort(result.single_node)
    table.sort(result.no_recipe)
    return result
  end

  ---------------------------------------------------------------------------
  -- The library
  ---------------------------------------------------------------------------

  local function library_changed()
    library.version = library.version + 1
    if library_options.save then
      local ok, err = library_options.save(library)
      if not ok then
        return nil, "could not save the library: " .. tostring(err)
      end
    end
    return true
  end

  --- The library: recipes by item, path orders and the version nodes compare.
  -- @treturn table { version, recipes, order }
  function hub.library_get()
    return { version = library.version, recipes = library.recipes, order = library.order }
  end

  --- Add or replace a library recipe: { item, makes?, kind = "@...", inputs, timeout? }.
  -- @tparam table recipe
  -- @treturn[1] table the recipe kept
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function hub.library_set(recipe)
    if type(recipe) ~= "table" or type(recipe.item) ~= "string"
      or not recipe.item:match("^[%w_%-%.]+:[%w_%-%./]+$") then
      return nil, "a library recipe needs the item id it makes"
    end
    if type(recipe.kind) ~= "string" or not recipe.kind:match("^@[%w_%-]+$") then
      return nil, "a library recipe names a cell kind like @smelt"
    end
    local inputs = {}
    for item, count in pairs(type(recipe.inputs) == "table" and recipe.inputs or {}) do
      if type(item) ~= "string" or type(count) ~= "number" or count < 1 then
        return nil, "inputs are item ids with a count"
      end
      inputs[item] = math.floor(count)
    end
    if next(inputs) == nil then
      return nil, "a library recipe needs inputs"
    end
    local kept = { item = recipe.item, makes = math.max(1, math.floor(tonumber(recipe.makes) or 1)),
      kind = recipe.kind, inputs = inputs, timeout = tonumber(recipe.timeout) }
    library.recipes[recipe.item] = kept
    local ok, err = library_changed()
    if not ok then
      return nil, err
    end
    return kept
  end

  --- Remove a library recipe.
  -- @tparam string item
  function hub.library_del(item)
    if not library.recipes[item] then
      return nil, "the library has no recipe for " .. tostring(item)
    end
    library.recipes[item] = nil
    local ok, err = library_changed()
    if not ok then
      return nil, err
    end
    return {}
  end

  --- Which kinds to prefer for an item, first first (empty: no preference).
  -- @tparam string item
  -- @tparam {string...} order
  function hub.path_order_set(item, order)
    local kinds = {}
    for _, kind in ipairs(type(order) == "table" and order or {}) do
      if type(kind) == "string" and kind:match("^@[%w_%-]+$") then
        kinds[#kinds + 1] = kind
      end
    end
    library.order[item] = #kinds > 0 and kinds or nil
    local ok, err = library_changed()
    if not ok then
      return nil, err
    end
    return { order = kinds }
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
  -- @treturn[1] table { order = id, item, count, state, node?, reason? }
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function hub.order(item, count, output, by, visible, label)
    local name = hub.crafter_for(item, visible)
    if not name then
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
    local working = nil
    for _, batch in pairs(demand and demand.batches or {}) do
      working = batch.node
    end
    return { order = order.id, item = item, count = order.count,
      state = demand and demand.state or order.state, node = working or name,
      reason = demand and demand.reason }
  end

  --- Orders and refills, newest first.
  -- @treturn {table...}
  function hub.orders()
    return book.list()
  end

  --- Cancel an order or a refill; its running batches stop on their nodes.
  -- @tparam number id
  -- @treturn[1] table { stopped }
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function hub.order_cancel(id)
    local stop, err = book.cancel(id)
    if not stop then
      return nil, err
    end
    local now = logistics_hub.env.clock()
    for _, job in ipairs(stop) do
      local entry = hub.nodes[job.node]
      if entry and entry.proxy.craft_cancel then
        stopping[job.tag] = now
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

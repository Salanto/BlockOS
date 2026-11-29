--- CraftNet's books: the orders players place, the demands they make, and the batches
-- machines are working on.
--
-- An order asks for a count of one item and may name an output chest. It makes one
-- counted demand. A watched item that runs low makes a level demand instead (one per
-- item), worked out from the real stock every time, so refills never stack and follow
-- what players take by hand.
--
-- Work goes out in batches. A batch is a job on one node, tagged "<demand>.<attempt>":
-- the tag is new for every batch, so a finished job in a node's history can never be
-- mistaken for a current one. Several batches of one demand can run at once on
-- different nodes. Each batch reserves the ingredients it was given, and holds a lease
-- that its node renews by reporting the job; a lease that runs out gives the work back.
--
--   counted demand  left = want - counted - (what open batches will still make)
--   level demand    left = target - stock - (what open batches will still make)
--
-- counted only goes up by what nodes report as made. A demand whose batches fail
-- MAX_FAILS times in a row is held until a player resumes it. Finished order items
-- going to an output are held for that order, so nothing else takes them.
--
-- Chains: a demand whose ingredients are short gets child demands (book.child) for
-- them. What a child makes is held for its parent (`holds`): it stays in storage, but
-- only the parent may use it, and the parent's batches take it first. Every demand
-- knows its root order, which gives the whole chain the order's priority; cancelling the
-- order cancels the chain and lets the held items go.
--
-- Ids never repeat: the caller saves right after an id is handed out (`ids_changed`).
-- Pure: no peripherals, no network; real time comes from `now` (ms).
-- @module craftnet_book

local craftnet_book = {}

--- At most this many open demands; a new order beyond it is refused with the reason.
craftnet_book.MAX_OPEN = 200
--- Failed batches in a row before a demand is held.
craftnet_book.MAX_FAILS = 3
--- Finished orders kept for the list, newest first.
craftnet_book.KEEP_DONE = 20
--- Finished orders are dropped after this long (real ms), beyond KEEP_DONE.
craftnet_book.DONE_MS = 3600 * 1000
--- Lower goes first.
craftnet_book.PRIORITY = { player = 1, refill = 2 }

local OPEN_STATES = { open = true, blocked = true }
local DONE_STATES = { done = true, cancelled = true }

local function copy(value)
  if type(value) ~= "table" then
    return value
  end
  local result = {}
  for key, entry in pairs(value) do
    result[key] = copy(entry)
  end
  return result
end

--- Split a batch tag into its demand id and attempt.
-- @tparam string tag e.g. "41.2"
-- @treturn number|nil demand id
-- @treturn number|nil attempt
function craftnet_book.parse_tag(tag)
  local demand, attempt = tostring(tag):match("^(%d+)%.(%d+)$")
  return tonumber(demand), tonumber(attempt)
end

--- The order a demand belongs to (its root): orders and refills are their own root.
-- @tparam table demand
-- @treturn number
function craftnet_book.root_of(demand)
  return demand.root or demand.order or demand.id
end

--- Which demand gets work first: player orders before refills, then the older root
-- (a chain's parts keep their order's place), then the older demand.
-- @tparam table a
-- @tparam table b
-- @treturn boolean
function craftnet_book.before(a, b)
  local pa = craftnet_book.PRIORITY[a.priority] or 9
  local pb = craftnet_book.PRIORITY[b.priority] or 9
  if pa ~= pb then
    return pa < pb
  end
  local ra, rb = craftnet_book.root_of(a), craftnet_book.root_of(b)
  if ra ~= rb then
    return ra < rb
  end
  return a.id < b.id
end

--- What a batch will still add: what it was asked for minus what it made so far.
-- @tparam table batch
-- @treturn number
function craftnet_book.still_to_make(batch)
  return math.max(0, (batch.count or 0) - (batch.made or 0))
end

--- Create the books.
-- @tparam[opt] table options { now = function() -> real ms }
-- @treturn table book
function craftnet_book.new(options)
  options = options or {}
  local now = options.now or function() return os.epoch("utc") end
  local book = {
    next_id = 1,
    orders = {},  -- [id] = order
    demands = {}, -- [id] = demand, with batches = { [tag] = batch }
    levels = {},  -- [item] = demand id of its level demand
    holds = {},   -- [demand id] = { [item] = count } made for that demand
    is_dirty = false,
    ids_changed = false,
  }

  local function changed()
    book.is_dirty = true
  end

  local function new_id()
    local id = book.next_id
    book.next_id = id + 1
    book.ids_changed = true
    changed()
    return id
  end

  local function open_count()
    local count = 0
    for _, demand in pairs(book.demands) do
      if OPEN_STATES[demand.state] or demand.state == "held" then
        count = count + 1
      end
    end
    return count
  end

  local function new_demand(fields)
    fields.id = new_id()
    fields.state, fields.fails, fields.attempts = "open", 0, 0
    fields.batches = {}
    fields.created = now()
    book.demands[fields.id] = fields
    return fields
  end

  ---------------------------------------------------------------------------
  -- Making demands
  ---------------------------------------------------------------------------

  --- Place an order.
  -- @tparam table fields { item, count, label?, output? = { node, handle },
  --   by?, nodes? = { name... } (who may make it; nil = any node) }
  -- @treturn[1] table order
  -- @treturn[1] table its demand
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function book.order(fields)
    local count = tonumber(fields.count)
    if type(fields.item) ~= "string" or not count or count < 1 then
      return nil, "an order needs an item and a count of at least 1"
    end
    if open_count() >= craftnet_book.MAX_OPEN then
      return nil, "too many open orders (" .. craftnet_book.MAX_OPEN
        .. "): wait for some to finish or cancel one"
    end
    count = math.floor(count)
    local order = { id = new_id(), item = fields.item, label = fields.label, count = count,
      output = copy(fields.output), by = fields.by, nodes = copy(fields.nodes),
      priority = "player", state = "open", created = now() }
    local demand = new_demand({ item = fields.item, label = fields.label, want = count,
      counted = 0, order = order.id, priority = "player", nodes = copy(fields.nodes) })
    order.demand = demand.id
    book.orders[order.id] = order
    return order, demand
  end

  --- Keep an item stocked up to a target: its one level demand, made or updated.
  -- @tparam string item
  -- @tparam number target
  -- @tparam[opt] string label
  -- @treturn table demand
  function book.set_level(item, target, label)
    local demand = book.demands[book.levels[item] or -1]
    if demand then
      if demand.target ~= target then
        demand.target = target
        changed()
      end
      return demand
    end
    demand = new_demand({ item = item, label = label, target = target, priority = "refill" })
    book.levels[item] = demand.id
    return demand
  end

  --- The item is stocked again: drop its level demand, unless batches still run (they
  -- finish first) or it is held (a player should see that).
  -- @tparam string item
  function book.drop_level(item)
    local demand = book.demands[book.levels[item] or -1]
    if demand and next(demand.batches) == nil and demand.state ~= "held" then
      book.demands[demand.id] = nil
      book.levels[item] = nil
      changed()
    end
  end

  ---------------------------------------------------------------------------
  -- Reading
  ---------------------------------------------------------------------------

  --- What the demand's open batches will still make.
  -- @tparam table demand
  -- @treturn number
  function book.in_work(demand)
    local total = 0
    for _, batch in pairs(demand.batches) do
      total = total + craftnet_book.still_to_make(batch)
    end
    return total
  end

  --- Made so far, including what open batches made already.
  -- @tparam table demand
  -- @treturn number
  function book.made(demand)
    local total = demand.counted or 0
    for _, batch in pairs(demand.batches) do
      total = total + (batch.made or 0)
    end
    if demand.want then
      return math.min(demand.want, total)
    end
    return total
  end

  --- How many are still wanted beyond what is being made.
  -- @tparam table demand
  -- @tparam number stock How many are free in storage now (level demands use it).
  -- @treturn number
  function book.left(demand, stock)
    if demand.target then
      return math.max(0, demand.target - (stock or 0) - book.in_work(demand))
    end
    return math.max(0, demand.want - book.made(demand) - book.in_work(demand))
  end

  --- Demands that may get work, most urgent first: player orders before refills,
  -- then oldest first.
  -- @tparam[opt] string item Only demands for this item.
  -- @treturn {table...}
  function book.open(item)
    local list = {}
    for _, demand in pairs(book.demands) do
      if OPEN_STATES[demand.state] and (item == nil or demand.item == item) then
        list[#list + 1] = demand
      end
    end
    table.sort(list, craftnet_book.before)
    return list
  end

  --- The demand and batch a tag belongs to, if that batch is open.
  -- @tparam string tag
  -- @treturn table|nil demand
  -- @treturn table|nil batch
  -- @treturn boolean whether the tag's demand exists at all
  function book.by_tag(tag)
    local id = craftnet_book.parse_tag(tag)
    local demand = id and book.demands[id]
    if demand and demand.batches[tag] then
      return demand, demand.batches[tag], true
    end
    return nil, nil, demand ~= nil
  end

  --- Every ingredient reserved by open batches: [item] = count.
  -- @treturn table
  function book.reserved()
    local totals = {}
    for _, demand in pairs(book.demands) do
      for _, batch in pairs(demand.batches) do
        for item, count in pairs(batch.reserved or {}) do
          totals[item] = (totals[item] or 0) + count
        end
      end
    end
    return totals
  end

  --- Items held for orders on their way to the output: [item] = count.
  -- @treturn table
  function book.held()
    local totals = {}
    for _, order in pairs(book.orders) do
      if order.state == "delivering" then
        totals[order.item] = (totals[order.item] or 0) + order.count
      end
    end
    for _, items in pairs(book.holds) do
      for item, count in pairs(items) do
        totals[item] = (totals[item] or 0) + count
      end
    end
    return totals
  end

  --- How many of an item are held for a demand.
  -- @tparam number id demand id
  -- @tparam string item
  -- @treturn number
  function book.hold_of(id, item)
    return (book.holds[id] or {})[item] or 0
  end

  local function add_hold(id, item, count)
    if count <= 0 or not book.demands[id] then
      return
    end
    local items = book.holds[id] or {}
    items[item] = (items[item] or 0) + count
    book.holds[id] = items
    changed()
  end

  --- A batch of the demand starts: what it reserved comes out of the demand's holds
  -- first (the same items stop being held and become reserved instead).
  -- @tparam number id
  -- @tparam table reserved [item] = count
  function book.take_hold(id, reserved)
    local items = book.holds[id]
    if not items then
      return
    end
    for item, count in pairs(reserved or {}) do
      if items[item] then
        items[item] = items[item] - math.min(items[item], count)
        if items[item] <= 0 then
          items[item] = nil
        end
      end
    end
    if next(items) == nil then
      book.holds[id] = nil
    end
    changed()
  end

  --- Let a demand's held items go back to free stock.
  -- @tparam number id
  function book.release_holds(id)
    if book.holds[id] then
      book.holds[id] = nil
      changed()
    end
  end

  --- The demands made for a demand's ingredients.
  -- @tparam number id
  -- @treturn {table...}
  function book.children(id)
    local list = {}
    for _, demand in pairs(book.demands) do
      if demand.parent == id then
        list[#list + 1] = demand
      end
    end
    table.sort(list, function(a, b) return a.id < b.id end)
    return list
  end

  --- Add a line to the log of the demand's order (at most 20 kept).
  -- @tparam table demand
  -- @tparam string text
  function book.note(demand, text)
    local order = book.orders[craftnet_book.root_of(demand)]
    if not order then
      return
    end
    order.log = order.log or {}
    table.insert(order.log, "#" .. demand.id .. " " .. text)
    while #order.log > 20 do
      table.remove(order.log, 1)
    end
    changed()
  end

  --- A demand for an ingredient the parent is short of. It takes the parent's priority,
  -- root and allowed nodes; what it makes is held for the parent.
  -- @tparam table parent
  -- @tparam string item
  -- @tparam number want
  -- @tparam[opt] string label
  -- @treturn[1] table demand
  -- @treturn[2] nil
  -- @treturn[2] string why not (too many open demands)
  function book.child(parent, item, want, label)
    if open_count() >= craftnet_book.MAX_OPEN then
      return nil, "too many open demands (" .. craftnet_book.MAX_OPEN .. ")"
    end
    local demand = new_demand({ item = item, label = label, want = math.ceil(want), counted = 0,
      parent = parent.id, root = craftnet_book.root_of(parent), priority = parent.priority,
      nodes = copy(parent.nodes), depth = (parent.depth or 0) + 1 })
    book.note(parent, "needs " .. demand.want .. " " .. (label or item) .. ": #" .. demand.id)
    return demand
  end

  ---------------------------------------------------------------------------
  -- Batches
  ---------------------------------------------------------------------------

  --- A batch of the demand goes to a node.
  -- @tparam table demand
  -- @tparam string node
  -- @tparam number count How many it should make.
  -- @tparam[opt] table extra { reserved = { [item] = n }, lease_until, unit, pushed }
  -- @treturn string the batch's tag
  -- @treturn table the batch
  function book.start_batch(demand, node, count, extra)
    extra = extra or {}
    demand.attempts = (demand.attempts or 0) + 1
    local tag = demand.id .. "." .. demand.attempts
    local batch = { node = node, count = count, made = 0, reserved = copy(extra.reserved),
      lease_until = extra.lease_until, unit = extra.unit, pushed = extra.pushed,
      started = now() }
    demand.batches[tag] = batch
    demand.state, demand.reason = "open", nil
    changed()
    return tag, batch
  end

  --- A level demand takes over a job its node already runs for the item without a tag
  -- (started before CraftNet), so the node is not asked twice.
  -- @tparam table demand
  -- @tparam string node
  function book.adopt(demand, node)
    demand.batches["untagged:" .. node] = { node = node, untagged = true, count = 0, made = 0 }
    changed()
  end

  --- How far a batch is.
  -- @tparam table demand
  -- @tparam string tag
  -- @tparam number made
  function book.progress(demand, tag, made)
    local batch = demand.batches[tag]
    made = math.max(0, made or 0)
    if batch and batch.made ~= made then
      batch.made = made
      changed()
    end
  end

  -- An order whose demand has all it wanted.
  local function finish_order(demand)
    local order = book.orders[demand.order or -1]
    if not order then
      return
    end
    order.state = order.output and "delivering" or "done"
    order.finished = (not order.output) and now() or nil
  end

  --- A batch ended on its node.
  -- @tparam table demand
  -- @tparam string tag
  -- @tparam string state "done", "failed" or "cancelled"
  -- @tparam[opt] number made How many it made in the end.
  -- @tparam[opt] string note Why it failed.
  -- @treturn string|nil "done", "held" or nil: what became of the demand
  function book.end_batch(demand, tag, state, made, note)
    local batch = demand.batches[tag]
    if not batch then
      return nil
    end
    demand.batches[tag] = nil
    local before = demand.counted or 0
    demand.counted = before + math.max(0, made or batch.made or 0)
    if demand.want then
      demand.counted = math.min(demand.want, demand.counted)
    end
    if demand.parent then
      add_hold(demand.parent, demand.item, demand.counted - before)
    end
    book.note(demand, string.format("batch %s on %s: %s, %d made", tag, tostring(batch.node),
      state, math.max(0, made or batch.made or 0)))
    changed()
    if state == "failed" then
      demand.fails = (demand.fails or 0) + 1
      demand.reason = note or "the batch failed"
      if demand.fails >= craftnet_book.MAX_FAILS then
        demand.state = "held"
        demand.reason = "held after " .. demand.fails .. " failed batches: "
          .. tostring(note or "?")
        return "held"
      end
    elseif state == "done" then
      demand.fails = 0
    end
    if demand.want and demand.counted >= demand.want then
      demand.state = "done"
      book.release_holds(demand.id)
      finish_order(demand)
      return "done"
    end
    return nil
  end

  --- A batch nobody reports any more (lease ran out, lost message): forget it. What
  -- it made is kept; the rest becomes wanted again.
  -- @tparam table demand
  -- @tparam string tag
  -- @tparam[opt] string reason
  function book.lose_batch(demand, tag, reason)
    local batch = demand.batches[tag]
    if not batch then
      return
    end
    demand.batches[tag] = nil
    if demand.want then
      local before = demand.counted or 0
      demand.counted = math.min(demand.want, before + (batch.made or 0))
      if demand.parent then
        add_hold(demand.parent, demand.item, demand.counted - before)
      end
    end
    demand.reason = reason
    changed()
  end

  --- Drop a demand that is no longer needed (its parent finished or went away). Its
  -- open batches are returned so the caller can stop them; its holds are let go.
  -- @tparam table demand
  -- @treturn {table...} batches to stop: { node, item, tag }
  function book.drop(demand)
    local stop = {}
    for tag, batch in pairs(demand.batches) do
      if not batch.untagged then
        stop[#stop + 1] = { node = batch.node, item = demand.item, tag = tag }
      end
    end
    book.demands[demand.id] = nil
    book.holds[demand.id] = nil
    changed()
    return stop
  end

  --- Not now: say why (shown in the order list).
  -- @tparam table demand
  -- @tparam string reason
  function book.block(demand, reason)
    if demand.state ~= "blocked" or demand.reason ~= reason then
      demand.state, demand.reason = "blocked", reason
      changed()
    end
  end

  --- Work may go out again (the reason it waited is gone).
  -- @tparam table demand
  function book.unblock(demand)
    if demand.state == "blocked" then
      demand.state, demand.reason = "open", nil
      changed()
    end
  end

  ---------------------------------------------------------------------------
  -- Players
  ---------------------------------------------------------------------------

  -- An order by id (its whole chain), or a refill by its demand's id (with its chain).
  local function demands_of(id)
    local order = book.orders[id]
    local demand = book.demands[id]
    if not order and not (demand and demand.target) then
      return nil, nil
    end
    local root = order and order.id or id
    local list = {}
    for _, each in pairs(book.demands) do
      if craftnet_book.root_of(each) == root then
        list[#list + 1] = each
      end
    end
    table.sort(list, function(a, b) return a.id < b.id end)
    return order, list
  end

  --- Cancel an order (or a refill). Open batches are returned so the caller can stop
  -- them on their nodes.
  -- @tparam number id
  -- @treturn[1] {table...} batches to stop: { node, item, tag }
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function book.cancel(id)
    local order, demands = demands_of(id)
    if not demands then
      return nil, "no order #" .. tostring(id)
    end
    if order and DONE_STATES[order.state] then
      return nil, "order #" .. id .. " is already " .. order.state
    end
    local stop = {}
    for _, demand in ipairs(demands) do
      for tag, batch in pairs(demand.batches) do
        if not batch.untagged then
          stop[#stop + 1] = { node = batch.node, item = demand.item, tag = tag }
        end
      end
      demand.batches = {}
      demand.state = "cancelled"
      book.release_holds(demand.id)
      if demand.target then
        book.demands[demand.id] = nil
        book.levels[demand.item] = nil
      elseif not demand.order then
        book.demands[demand.id] = nil -- a part of a chain: nothing to show any more
      end
    end
    if order then
      order.state, order.finished = "cancelled", now()
    end
    changed()
    return stop
  end

  --- Resume a held order (or refill): its failures are forgotten.
  -- @tparam number id
  -- @treturn[1] boolean true
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function book.resume(id)
    local _, demands = demands_of(id)
    if not demands then
      return nil, "no order #" .. tostring(id)
    end
    local resumed = false
    for _, demand in ipairs(demands) do
      if demand.state == "held" then
        demand.state, demand.fails, demand.reason = "open", 0, nil
        resumed = true
      end
    end
    if not resumed then
      return nil, "#" .. id .. " is not held"
    end
    changed()
    return true
  end

  --- The order's items reached its output (or could not yet).
  -- @tparam table order
  -- @tparam boolean ok
  -- @tparam[opt] string note
  function book.delivered(order, ok, note)
    if ok then
      order.state, order.finished, order.reason = "done", now(), nil
    else
      order.reason = note
    end
    changed()
  end

  --- An order's whole chain for the status view: the root demand first, then each
  -- demand's children under it, depth first.
  -- @tparam number id order id (or a refill's demand id)
  -- @treturn[1] table { order?, rows = { { id, item, label, depth, want?, made, state,
  --   reason?, nodes, held = { [item] = n } } }, log }
  -- @treturn[2] nil
  -- @treturn[2] string why not
  function book.tree(id)
    local order = book.orders[id]
    local root = book.demands[order and order.demand or id]
    if not root then
      return nil, "no order #" .. tostring(id)
    end
    local rows = {}
    local function add(demand, depth)
      local nodes = {}
      for _, batch in pairs(demand.batches) do
        nodes[#nodes + 1] = batch.node
      end
      table.sort(nodes)
      rows[#rows + 1] = { id = demand.id, item = demand.item, label = demand.label,
        depth = depth, want = demand.want or demand.target, made = book.made(demand),
        state = demand.state, reason = demand.reason, nodes = nodes,
        held = copy(book.holds[demand.id] or {}) }
      for _, child in ipairs(book.children(demand.id)) do
        add(child, depth + 1)
      end
    end
    add(root, 0)
    return { order = copy(order), rows = rows, log = copy(order and order.log or {}) }
  end

  --- Orders and refills for the list, newest first.
  -- @treturn {table...} { id, item, label, count, made, state, reason, by, nodes, refill? }
  function book.list()
    local rows = {}
    local function nodes_of(demand)
      local names, seen = {}, {}
      for _, batch in pairs(demand and demand.batches or {}) do
        if not seen[batch.node] then
          seen[batch.node] = true
          names[#names + 1] = batch.node
        end
      end
      table.sort(names)
      return names
    end
    for _, order in pairs(book.orders) do
      local demand = book.demands[order.demand]
      local state = order.state
      if state == "open" and demand then
        state = demand.state
      end
      local nodes = nodes_of(demand)
      rows[#rows + 1] = { id = order.id, item = order.item, label = order.label,
        count = order.count, made = demand and book.made(demand) or order.count,
        state = state, reason = order.reason or (demand and demand.reason), by = order.by,
        nodes = nodes, node = nodes[1], created = order.created }
    end
    for item, id in pairs(book.levels) do
      local demand = book.demands[id]
      if demand then
        local nodes = nodes_of(demand)
        rows[#rows + 1] = { id = id, item = item, label = demand.label, count = demand.target,
          state = demand.state, reason = demand.reason, refill = true, nodes = nodes,
          node = nodes[1], created = demand.created }
      end
    end
    table.sort(rows, function(a, b) return a.id > b.id end)
    return rows
  end

  --- Drop finished orders: older than DONE_MS, or beyond the newest KEEP_DONE.
  function book.prune()
    local finished = {}
    for _, order in pairs(book.orders) do
      if DONE_STATES[order.state] then
        finished[#finished + 1] = order
      end
    end
    table.sort(finished, function(a, b) return a.id > b.id end)
    local time = now()
    for index, order in ipairs(finished) do
      local is_old = time - (order.finished or 0) > craftnet_book.DONE_MS
      if index > craftnet_book.KEEP_DONE or is_old then
        book.orders[order.id] = nil
        for id, demand in pairs(book.demands) do
          if craftnet_book.root_of(demand) == order.id then
            book.demands[id] = nil
            book.holds[id] = nil
          end
        end
        changed()
      end
    end
  end

  ---------------------------------------------------------------------------
  -- Saving
  ---------------------------------------------------------------------------

  --- Everything worth keeping, as one plain table.
  -- @treturn table
  function book.state()
    return { next_id = book.next_id, orders = copy(book.orders), demands = copy(book.demands),
      levels = copy(book.levels), holds = copy(book.holds) }
  end

  --- Saved: clear the change flags.
  function book.saved()
    book.is_dirty, book.ids_changed = false, false
  end

  -- Timers of an old run mean nothing after a restart: they are the hub's clock.
  local RUNTIME = { "asked_at", "is_delivering", "sent_at", "seen" }

  --- Take over a saved state (from book.state), checking its shape. Leases restart:
  -- `lease_until` is cleared and the hub gives every batch a fresh lease.
  -- @tparam table|nil state
  function book.restore(state)
    if type(state) ~= "table" then
      return
    end
    if type(state.next_id) == "number" then
      book.next_id = math.max(book.next_id, math.floor(state.next_id))
    end
    for _, kind in ipairs({ "orders", "demands" }) do
      for id, entry in pairs(type(state[kind]) == "table" and state[kind] or {}) do
        if type(id) == "number" and type(entry) == "table" and type(entry.item) == "string" then
          local kept = copy(entry)
          for _, key in ipairs(RUNTIME) do
            kept[key] = nil
          end
          if kind == "demands" then
            kept.batches = type(kept.batches) == "table" and kept.batches or {}
            for _, batch in pairs(kept.batches) do
              batch.lease_until, batch.seen = nil, nil
            end
          end
          book[kind][id] = kept
          book.next_id = math.max(book.next_id, id + 1)
        end
      end
    end
    for item, id in pairs(type(state.levels) == "table" and state.levels or {}) do
      if type(item) == "string" and book.demands[id] then
        book.levels[item] = id
      end
    end
    for id, items in pairs(type(state.holds) == "table" and state.holds or {}) do
      if book.demands[id] and type(items) == "table" then
        book.holds[id] = copy(items)
      end
    end
  end

  return book
end

return craftnet_book

--- CraftNet's books: the orders players place and the demands that make them.
--
-- An order asks for a count of one item and may name an output chest. It makes one
-- counted demand: left = want - counted, where counted only goes up by what a node
-- reports as made. A watched item that runs low makes a level demand instead (one per
-- item): left = target - stock, worked out again every time, so refills never stack and
-- follow what players take by hand.
--
-- A demand is sent to a node as a job tagged "<demand>.<attempt>". The tag is new for
-- every attempt, so a finished job in a node's history can never be mistaken for the
-- current one. A demand whose jobs fail MAX_FAILS times in a row is held: nothing more
-- is sent until a player resumes it.
--
-- Ids never repeat: the caller saves the books right after an id is handed out
-- (`ids_changed`). Everything else is saved when convenient (`is_dirty`).
--
-- Pure: no peripherals, no network; the time comes from `now` (real milliseconds).
-- @module craftnet_book

local craftnet_book = {}

--- At most this many open demands; a new order beyond it is refused with the reason.
craftnet_book.MAX_OPEN = 200
--- Failed jobs in a row before a demand is held.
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

--- Split a job tag into its demand id and attempt.
-- @tparam string tag e.g. "41.2"
-- @treturn number|nil demand id
-- @treturn number|nil attempt
function craftnet_book.parse_tag(tag)
  local demand, attempt = tostring(tag):match("^(%d+)%.(%d+)$")
  return tonumber(demand), tonumber(attempt)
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
    demands = {}, -- [id] = demand
    levels = {},  -- [item] = demand id of its level demand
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
    local demand = { id = new_id(), item = fields.item, label = fields.label, want = count,
      counted = 0, order = order.id, priority = "player", nodes = copy(fields.nodes),
      state = "open", fails = 0, attempts = 0, created = order.created }
    order.demand = demand.id
    book.orders[order.id] = order
    book.demands[demand.id] = demand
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
    demand = { id = new_id(), item = item, label = label, target = target,
      priority = "refill", state = "open", fails = 0, attempts = 0, created = now() }
    book.demands[demand.id] = demand
    book.levels[item] = demand.id
    return demand
  end

  --- The item is stocked again: drop its level demand, unless a job is still running
  -- (it finishes first) or it is held (a player should see that).
  -- @tparam string item
  function book.drop_level(item)
    local demand = book.demands[book.levels[item] or -1]
    if demand and not demand.job and demand.state ~= "held" then
      book.demands[demand.id] = nil
      book.levels[item] = nil
      changed()
    end
  end

  ---------------------------------------------------------------------------
  -- Reading
  ---------------------------------------------------------------------------

  --- How many are still wanted.
  -- @tparam table demand
  -- @tparam number stock How many are in storage now (only level demands use it).
  -- @treturn number
  function book.left(demand, stock)
    if demand.target then
      return math.max(0, demand.target - (stock or 0))
    end
    return math.max(0, demand.want - demand.counted)
  end

  --- Demands that may get work, most urgent first: player orders before refills,
  -- then oldest first.
  -- @treturn {table...}
  function book.open()
    local list = {}
    for _, demand in pairs(book.demands) do
      if OPEN_STATES[demand.state] then
        list[#list + 1] = demand
      end
    end
    table.sort(list, function(a, b)
      local pa = craftnet_book.PRIORITY[a.priority] or 9
      local pb = craftnet_book.PRIORITY[b.priority] or 9
      if pa ~= pb then
        return pa < pb
      end
      return a.id < b.id
    end)
    return list
  end

  --- The demand a job tag belongs to, if that tag is its current job.
  -- @tparam string tag
  -- @treturn table|nil demand
  -- @treturn boolean whether the tag names a demand at all (known but old: false job)
  function book.by_tag(tag)
    local id = craftnet_book.parse_tag(tag)
    local demand = id and book.demands[id]
    if demand and demand.job and demand.job.tag == tag then
      return demand, true
    end
    return nil, demand ~= nil
  end

  ---------------------------------------------------------------------------
  -- Jobs
  ---------------------------------------------------------------------------

  --- A job for the demand goes to a node.
  -- @tparam table demand
  -- @tparam string node
  -- @tparam number count
  -- @treturn string the job's tag
  function book.start_job(demand, node, count)
    demand.attempts = (demand.attempts or 0) + 1
    local tag = demand.id .. "." .. demand.attempts
    demand.job = { node = node, tag = tag, count = count, base = demand.counted }
    demand.state, demand.reason = "open", nil
    changed()
    return tag
  end

  --- A level demand takes over a job the node already runs for its item (one started
  -- before CraftNet, without a tag), so it is not asked twice.
  -- @tparam table demand
  -- @tparam string node
  function book.adopt_job(demand, node)
    demand.job = { node = node, untagged = true }
    changed()
  end

  --- How far the current job is.
  -- @tparam table demand
  -- @tparam number made
  function book.job_progress(demand, made)
    local job = demand.job
    if not (job and demand.want) then
      return
    end
    local counted = math.min(demand.want, (job.base or 0) + math.max(0, made or 0))
    if counted ~= demand.counted then
      demand.counted = counted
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
    order.finished = order.output and nil or now()
  end

  --- The current job ended on the node.
  -- @tparam table demand
  -- @tparam string state "done", "failed" or "cancelled"
  -- @tparam[opt] number made How many it made in the end.
  -- @tparam[opt] string note Why it failed.
  -- @treturn string|nil "done", "held" or nil: what became of the demand
  function book.end_job(demand, state, made, note)
    book.job_progress(demand, made)
    demand.job = nil
    changed()
    if state == "failed" then
      demand.fails = (demand.fails or 0) + 1
      demand.reason = note or "the job failed"
      if demand.fails >= craftnet_book.MAX_FAILS then
        demand.state = "held"
        demand.reason = "held after " .. demand.fails .. " failed jobs: "
          .. tostring(note or "?")
        return "held"
      end
    elseif state == "done" then
      demand.fails = 0
    end
    if demand.want and demand.counted >= demand.want then
      demand.state = "done"
      finish_order(demand)
      return "done"
    end
    return nil
  end

  --- The node never showed the job (lost message, node gone): forget it, so the next
  -- round sends it again.
  -- @tparam table demand
  -- @tparam[opt] string reason
  function book.lose_job(demand, reason)
    demand.job = nil
    demand.reason = reason
    changed()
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

  ---------------------------------------------------------------------------
  -- Players
  ---------------------------------------------------------------------------

  -- An order by id, or the level demand with that id.
  local function demands_of(id)
    local order = book.orders[id]
    if order then
      return order, { book.demands[order.demand] }
    end
    local demand = book.demands[id]
    if demand and demand.target then
      return nil, { demand }
    end
    return nil, nil
  end

  --- Cancel an order (or a refill). Running jobs are returned so the caller can stop
  -- them on their nodes.
  -- @tparam number id
  -- @treturn[1] {table...} jobs to stop: { node, item, tag }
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
      if demand.job and demand.job.tag then
        stop[#stop + 1] = { node = demand.job.node, item = demand.item, tag = demand.job.tag }
      end
      demand.job = nil
      demand.state = "cancelled"
      if demand.target then
        book.demands[demand.id] = nil
        book.levels[demand.item] = nil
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

  --- The order's items reached its output (or could not).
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

  --- Orders and refills for the list, newest first.
  -- @treturn {table...} { id, item, label, count, made, state, reason, by, node, refill? }
  function book.list()
    local rows = {}
    for _, order in pairs(book.orders) do
      local demand = book.demands[order.demand] or {}
      local state = order.state
      if state == "open" then
        state = demand.state or "open"
      end
      rows[#rows + 1] = { id = order.id, item = order.item, label = order.label,
        count = order.count, made = demand.counted or 0, state = state,
        reason = order.reason or demand.reason, by = order.by,
        node = demand.job and demand.job.node, created = order.created }
    end
    for item, id in pairs(book.levels) do
      local demand = book.demands[id]
      if demand then
        rows[#rows + 1] = { id = id, item = item, label = demand.label, count = demand.target,
          state = demand.state, reason = demand.reason, refill = true,
          node = demand.job and demand.job.node, created = demand.created }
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
        book.demands[order.demand or -1] = nil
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
      levels = copy(book.levels) }
  end

  --- Saved: clear the change flags.
  function book.saved()
    book.is_dirty, book.ids_changed = false, false
  end

  --- Take over a saved state (from book.state), checking its shape.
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
          -- Timers of the old run mean nothing now; a delivery cut short starts over.
          kept.asked_at, kept.is_delivering = nil, nil
          if type(kept.job) == "table" then
            kept.job.sent_at = nil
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
  end

  return book
end

return craftnet_book

--- Talking to the logistics hub, from the `logistics` tool, a board or a program.
--
-- The hub is the controller, found through the domain service record "logistics" (or
-- "logistics-<name>"), or by its rednet name when there is no domain. On a node without
-- a controller (lone mode), or on the controller itself, the local hub's handlers are
-- called directly; a local administrator there always counts as an admin, so a broken
-- role can be fixed at the keyboard.
-- @module logistics_client

local config = import("config")
local rpc = import("rpc")
local wire = import("wire")

local logistics_client = {}

logistics_client.PROTOCOL = "blockos.logistics"
logistics_client.NODE_PROTOCOL = "blockos.logistics.node"
logistics_client.CONTROLLER_FILE = "etc/blockos/logistics-controller"
logistics_client.NODE_FILE = "etc/blockos/logistics-node"
logistics_client.LEVELS_FILE = "etc/blockos/logistics-levels"
--- The storage-monitor config of older versions (migrated by the node).
logistics_client.OLD_FILE = "etc/blockos/storage-monitor"
--- A node's report to the controller (protocol NODE_PROTOCOL, see logistics_node).
logistics_client.REPORT_TOPIC = "report"
logistics_client.REPORT_SCHEMA = {
  node = { type = "string", max = 32 },
  seq = { type = "number", optional = true },
  boot = { type = "number", optional = true },
  totals = "table",
  blocks = { type = "table", optional = true }, -- left out when unchanged
  moves = { type = "table", optional = true },
  sources = { type = "number", optional = true },
  poll_seconds = { type = "number", optional = true },
  pos = { type = "table", optional = true },
  crafting = { type = "table", optional = true }, -- { recipes = {item...}, jobs = {...} }
  kind = { type = "string", optional = true, max = 16 }, -- storage|combined|crafting|access
  hold = { type = "boolean", optional = true }, -- it has a hold chest
}

--- The crafting part of a node's report (logistics-crafter's summary). Every field is
-- optional, so older crafters still pass.
logistics_client.CRAFTING_SCHEMA = {
  recipes = { type = "table", optional = true }, -- { item... } it can make
  needs = { type = "table", optional = true },   -- [item] = { [ingredient] = per run }
  makes = { type = "table", optional = true },   -- [item] = per run
  kinds = { type = "table", optional = true },   -- [item] = cell kind
  jobs = { type = "table", optional = true },    -- { { item, count, made, state, tag? } }
  claims = { type = "boolean", optional = true },
  units = { type = "table", optional = true },   -- [unit] = { slots, busy, kind?, cell? }
  load = { type = "number", optional = true },   -- 0..1 of its rounds used
}

--- Build a node's report event, checked against REPORT_SCHEMA before it goes out.
-- @tparam table report
-- @treturn[1] table A wire event.
-- @treturn[2] nil
-- @treturn[2] string error message
function logistics_client.report_event(report)
  local ok, err = wire.validate(report, logistics_client.REPORT_SCHEMA)
  if not ok then
    return nil, err
  end
  if report.crafting then
    local crafting_ok, crafting_error = wire.validate(report.crafting,
      logistics_client.CRAFTING_SCHEMA)
    if not crafting_ok then
      return nil, "crafting: " .. tostring(crafting_error)
    end
  end
  return wire.event(logistics_client.REPORT_TOPIC, report)
end

local ITEM = { type = "string", max = 128 }
local BLOCK = { type = "string", max = 64 }
local COUNT = { type = "number", min = 1 }
local HOLD = { type = "string", optional = true, max = 40 }
local SEARCH = { type = "string", optional = true, max = 40 }
local TAG = { type = "string", optional = true, max = 16 }

--- Argument schemas of the hub's operations (protocol PROTOCOL), by schema name, declared
-- once: the hub's handlers check every request against them (rpc.with_args), and clients
-- can check what they send. Several operations may share one (order_id); operations
-- without arguments have none. Who calls each operation is in AUDIENCE.
logistics_client.OPS = {
  item = { item = ITEM },
  watch = {
    item = ITEM,
    limit = { type = "number", min = 1 },
    refill_to = { type = "number", min = 0, optional = true }, -- 0 clears it
    label = { type = "string", optional = true, max = 64 },
    outputs = { type = "table", optional = true },
  },
  watch_all = { share = { type = "number", min = 0, optional = true } },
  settings = {
    chime = { type = "boolean", optional = true },
    any_low_outputs = { type = "table", optional = true },
    sound = { type = "table", optional = true },
  },
  -- `storage` and `output` are a peripheral name, (part of) a label, or node/name.
  set_storage = {
    storage = { type = "string", max = 96 },
    role = { type = "string", optional = true, max = 16 },
    label = { type = "string", optional = true, max = 64 },
    pos = { type = "table", optional = true }, -- { x, y, z }: an output becomes a depot
    clear_pos = { type = "boolean", optional = true },
    forget = { type = "boolean", optional = true }, -- drop the entry (missing chests)
    filter = { type = "table", optional = true }, -- { item id | mod:* ... }
    clear_filter = { type = "boolean", optional = true },
    hold = { type = "boolean", optional = true }, -- a hold chest (held items only)
  },
  moves = { since = { type = "number", optional = true } },
  -- One inventory and what it holds (node/name, name or label).
  inspect = { storage = { type = "string", max = 96 } },
  -- `item` is an item id or (part of) its name.
  -- `near` { x, y, z }: deliver to the nearest depot (for turtles and pockets).
  request = {
    item = ITEM,
    count = { type = "number", min = 1 },
    output = { type = "string", optional = true, max = 96 },
    near = { type = "table", optional = true },
  },
  depots = { near = { type = "table", optional = true } },
  craft = { item = ITEM, count = { type = "number", min = 1 } },
  -- CraftNet orders: `output` like request's (delivered there once made).
  order = {
    item = ITEM,
    count = { type = "number", min = 1 },
    output = { type = "string", optional = true, max = 96 },
    preview = { type = "boolean", optional = true }, -- only say what it would take
  },
  order_id = { id = { type = "number", min = 1 } },
  library_set = { recipe = "table" },
  library_del = { item = ITEM },
  path_order = { item = ITEM, order = { type = "table", optional = true } },
  -- A crafting node asks for work: `free` [item] = { runs, makes } (logistics_hub_craftnet).
  claim = {
    node = { type = "string", max = 32 },
    ask = { type = "string", max = 40 },
    free = "table",
  },
  -- A node's crafter asks for an ingredient it lacks, to go into one of its machines.
  supply = {
    node = { type = "string", max = 32 },
    item = ITEM,
    count = { type = "number", min = 1 },
    target = { type = "string", max = 64 },
    tag = { type = "string", optional = true, max = 16 }, -- the batch it is for
  },
  node = { node = { type = "string", max = 32 } },
  -- A crafting-only node sends what waits in its port home.
  deposit = { node = { type = "string", max = 32 }, items = "table" },
}

--- Who calls each operation of the hub: "player" (tools, boards, programs; logistics-users
-- in managed mode), "admin" (logistics-admins) or "machine" (nodes: a joined computer in a
-- domain, anyone without one).
logistics_client.AUDIENCE = {
  status = "player", alerts = "player", catalog = "player", watches = "player",
  nodes = "player", storages = "player", moves = "player", jobs = "player",
  recipes = "player", craft = "player", order = "player", orders = "player",
  order_status = "player", order_cancel = "player", order_resume = "player",
  library = "player", capabilities = "player", depots = "player",
  subscribe_moves = "player", find_start = "player", find_finish = "player",
  request = "player", outputs = "player", inspect = "player", tidy = "player",
  watch = "admin", unwatch = "admin", watch_all = "admin", settings = "admin",
  forget_node = "admin", set_storage = "admin", import_levels = "admin",
  library_set = "admin", library_del = "admin", path_order = "admin", test_sound = "admin",
  claim = "machine", supply = "machine", deposit = "machine",
}

--- The operations a controller (or a hub on the node's computer) calls on a node
-- (protocol NODE_PROTOCOL), declared once: the node's handlers and the controller's
-- proxy are both built from this table. `args` is the order the node's functions take
-- them in ("change" passes the whole table); `once` marks operations that must never
-- run twice for one request (they move items); `timeout` is for slow ones.
logistics_client.NODE_OPS = {
  request = { args = { "item", "count", "output" }, once = true, timeout = 12,
    schema = { item = ITEM, count = COUNT, output = { type = "string", optional = true,
      max = 64 } } },
  set_storage = { args = { "change" }, schema = {
    storage = BLOCK,
    role = { type = "string", optional = true, max = 16 },
    label = { type = "string", optional = true, max = 64 },
    pos = { type = "table", optional = true },
    clear_pos = { type = "boolean", optional = true },
    forget = { type = "boolean", optional = true },
    filter = { type = "table", optional = true }, -- { item id | mod:* ... }
    clear_filter = { type = "boolean", optional = true },
    hold = { type = "boolean", optional = true }, -- a hold chest (held items only)
  } },
  -- What one inventory holds (identifying it), read-only.
  inspect = { args = { "storage" }, timeout = 8, schema = { storage = BLOCK } },
  -- Move what plain storage chests hold into the node's filtered chests (logistics tidy).
  tidy = { args = {}, once = true, timeout = 30, schema = {} },
  -- The filters of storage chests on other nodes: items they take go there from inputs.
  away_sync = { args = { "items" }, schema = { items = { type = "table" } } },
  -- How many of each item to keep in this node's hold chests (what CraftNet holds).
  hold_sync = { args = { "items" }, schema = { items = { type = "table" } } },
  find_start = { args = { "id" }, timeout = 8, schema = { id = SEARCH } },
  find_finish = { args = { "id" }, timeout = 8, schema = { id = SEARCH } },
  -- `hold` names one crossing: each holds the ports until its own last step.
  port_hold = { args = { "seconds", "hold" }, schema = {
    seconds = { type = "number", min = 1, optional = true }, hold = HOLD } },
  to_port = { args = { "item", "count", "port", "hold" }, once = true, timeout = 12,
    schema = { item = ITEM, count = COUNT, port = BLOCK, hold = HOLD } },
  from_port = { args = { "port", "item", "count", "output", "hold" }, once = true,
    timeout = 12, schema = { port = BLOCK, item = ITEM, count = COUNT,
      output = { type = "string", optional = true, max = 64 }, hold = HOLD } },
  push_marker = { args = { "port" }, once = true, schema = { port = BLOCK } },
  -- `tag`: CraftNet's job tag "<demand>.<attempt>" (craftnet_book), reported back.
  craft = { args = { "item", "count", "tag" }, once = true, schema = { item = ITEM,
    count = COUNT, tag = TAG } },
  craft_cancel = { args = { "item", "tag" }, schema = { item = ITEM, tag = TAG } },
  export_levels = { args = {}, once = true, schema = {} },
}

-- The arguments of one call as the node's function takes them.
local function unpack_args(spec, args)
  if spec.args[1] == "change" then
    return args
  end
  local values = {}
  for index, name in ipairs(spec.args) do
    local value = args[name]
    if name == "count" and value then
      value = math.floor(value)
    end
    values[index] = value
  end
  return table.unpack(values, 1, #spec.args)
end

--- A node's rpc handlers, built from NODE_OPS.
-- @tparam table node Has a function per op (node.request(item, count, output), ...).
-- @tparam function guard function(ctx) -> true | nil, err (who may call)
-- @treturn table handlers
function logistics_client.node_handlers(node, guard)
  local handlers = {}
  for op, spec in pairs(logistics_client.NODE_OPS) do
    handlers[op] = rpc.with_args(spec.schema, function(ctx, args)
      local ok, err = guard(ctx)
      if not ok then
        return nil, err
      end
      return node[op](unpack_args(spec, args or {}))
    end)
    if spec.once then
      rpc.once(handlers[op])
    end
  end
  return handlers
end

--- The proxy a controller uses for a node on another computer, built from NODE_OPS.
-- @tparam function call function(op, args, timeout) -> result | nil, err
-- @treturn table proxy (same functions as a node)
function logistics_client.node_proxy(call)
  local proxy = {}
  for op, spec in pairs(logistics_client.NODE_OPS) do
    proxy[op] = function(...)
      local args
      if spec.args[1] == "change" then
        args = ...
      else
        args = {}
        for index, name in ipairs(spec.args) do
          args[name] = select(index, ...)
        end
      end
      return call(op, args, spec.timeout)
    end
  end
  return proxy
end

--- New moves, pushed by the hub to computers that subscribed (protocol
-- MOVES_PROTOCOL, event MOVES_TOPIC { moves }), so wall boards need not ask every second.
-- A subscription (op subscribe_moves) lasts MOVES_LEASE seconds and is renewed.
logistics_client.MOVES_PROTOCOL = "blockos.logistics.moves"
logistics_client.MOVES_TOPIC = "moves"
logistics_client.MOVES_SCHEMA = { moves = "table" }
logistics_client.MOVES_LEASE = 60

--- Operations that move items or wait for every node: a long timeout (a crossing
-- between nodes is a chain of calls). Retrying is safe: rpc runs a request once.
logistics_client.SLOW_OPS = { request = true, find_start = true, find_finish = true, craft = true }
logistics_client.SLOW_TIMEOUT = 30

config.define("blockos.logistics.server", {
  description = "Which logistics controller this computer uses (its name); empty: the default.",
  type = "string",
  roams = true, -- a domain user's profile may choose it (profile set ...)
})
config.define("blockos.logistics.board", {
  description = "Monitor or Create Display Link that shows the logistics board.",
  type = "string",
})
config.define("blockos.logistics.board_style", {
  description = "Board on a monitor: auto (the wall when it fits, else the list), wall, list"
    .. ", craftnet (orders and crafting machines) or master (the whole network).",
  default = "auto",
  type = "string",
})
config.define("blockos.logistics.backup", {
  description = "On the controller: copy the crafting orders, the recipe library and the"
    .. " levels to BAK- floppies (blank ones are claimed) every few minutes.",
  default = false,
  type = "boolean",
})
config.define("blockos.logistics.reactions", {
  description = "Redstone outputs that are on while an item is low: { { item, target, side } }.",
  default = {},
  type = "table",
})

--- The service record type of a controller.
-- @tparam[opt] string name e.g. "kitchen"
-- @treturn string "logistics" or "logistics-kitchen"
function logistics_client.service_type(name)
  if name then
    return "logistics-" .. name
  end
  return "logistics"
end

local function is_local_admin()
  local user = blockos and blockos.user
  return user ~= nil and user.source == "local" and user.is_admin == true
end

--- A connection that calls handlers in this computer directly.
-- @tparam table handlers
-- @tparam string describe
-- @treturn table connection
function logistics_client.local_connection(handlers, describe)
  local connection = { is_local = true, describe = describe or "this computer" }
  function connection.call(op, args)
    local handler = handlers[op]
    if not handler then
      return nil, "unknown operation: " .. op
    end
    local ctx = {
      sender = os.getComputerID(),
      token = blockos.user and blockos.user.token,
      local_admin = is_local_admin(),
    }
    local ok, result, err = pcall(handler, ctx, args or {})
    if not ok then
      return nil, tostring(result)
    end
    return result, err
  end
  return connection
end

--- Find the controller.
-- @tparam[opt] string name Which one, when there are several (default: the
--   blockos.logistics.server setting).
-- @tparam[opt] boolean is_service true for services: they use this computer's
--   setting, never the logged-in user's roaming one.
-- @treturn[1] number Computer ID.
-- @treturn[1] string What to call it.
-- @treturn[2] nil
function logistics_client.find_server(name, is_service)
  local read = is_service and config.get_system or config.get
  name = name or read("blockos.logistics.server")
  if name == "" then
    name = nil
  end
  local service_type = logistics_client.service_type(name)
  local id, label = import("discovery").find(service_type, logistics_client.PROTOCOL,
    { rednet_name = service_type })
  return id, label, service_type
end

--- Connect to the hub.
-- @tparam[opt] string name Which controller, when there are several.
-- @tparam[opt] table options { interactive = true } for programs: an expired
--   login then asks for the password once instead of failing; { is_service = true }
--   for services (see find_server).
-- @treturn[1] table connection { is_local, describe, call(op, args) }
-- @treturn[2] nil
-- @treturn[2] string error message
function logistics_client.connect(name, options)
  local hub = import("services").get("logistics.hub")
  if hub and (name == nil or name == hub.config.name) then
    return logistics_client.local_connection(hub.handlers, hub.describe)
  end
  local server_id, label, service_type = logistics_client.find_server(name,
    options and options.is_service)
  if not server_id then
    return nil, "no logistics controller found (install logistics-controller on a computer)"
  end
  local relogin = options and options.interactive
  return {
    is_local = false,
    describe = label,
    call = function(op, args)
      -- The controller waits for the nodes, which move items a tick per stack. A
      -- retry of a lost answer never moves items twice (rpc runs a request once).
      local call_options = { relogin = relogin }
      if logistics_client.SLOW_OPS[op] then
        call_options.timeout = logistics_client.SLOW_TIMEOUT
      end
      local result, err = rpc.call(server_id, logistics_client.PROTOCOL, op, args, call_options)
      if not result and tostring(err):find("no answer") then
        import("discovery").forget(service_type) -- look it up again next time
      end
      return result, err
    end,
  }
end

return logistics_client

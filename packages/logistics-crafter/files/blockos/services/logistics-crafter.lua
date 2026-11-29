-- logistics-crafter service: runs crafting jobs on this logistics node's machines.
--
-- CraftNet: when its machines are free it asks the hub for work (claim) and runs the
-- batches it gets, each a job tagged with its batch.
--
-- It talks to the logistics-node service on this computer directly, so watching the
-- machines costs no network traffic. The controller asks for a craft when a watched
-- item runs low (it sees this node's recipes in its reports); missing ingredients are
-- asked from the controller once per step and arrive through the ports.

local RECIPES_FILE = "etc/blockos/logistics-recipes"
local GROUPS_FILE = "etc/blockos/logistics-machine-groups"
-- Cells and producers (logistics_cells): machines behind an inbox and an outbox.
local CELLS_FILE = "etc/blockos/logistics-cells"

local function run(ctx)
  local fsx = import("fsx")
  local rpc = import("rpc")
  local logistics_client = import("logistics_client")
  local logistics_crafter = import("logistics_crafter")
  local path = import("paths").top(RECIPES_FILE)
  local groups_path = import("paths").top(GROUPS_FILE)
  local cells_path = import("paths").top(CELLS_FILE)

  -- The node service starts first; wait until it provides its node.
  local services = import("services")
  local node = services.await("logistics.node")

  local recipes = fs.exists(path) and fsx.read_table(path) or {}
  local groups = fs.exists(groups_path) and fsx.read_table(groups_path) or {}
  local cells = fs.exists(cells_path) and fsx.read_table(cells_path) or {}
  local function save()
    -- Library recipes come from the hub again after a restart: not saved here.
    local own = {}
    for item, recipe in pairs(recipes) do
      if not recipe.from_library then
        own[item] = recipe
      end
    end
    local ok = pcall(fsx.write_table, path, own) and pcall(fsx.write_table, groups_path, groups)
      and pcall(fsx.write_table, cells_path, cells)
    if ok then
      return true
    end
    return nil, "could not save the recipes (is the disk full?)"
  end

  -- An ingredient this node lacks: the controller carries it from another node
  -- straight into the machine (a retry is safe: rpc runs a request once).
  local function fetch(item, count, machine, tag)
    if not node.controller_id then
      return nil, "no controller to bring it from another node"
    end
    local hostname = import("net").self_name()
    return rpc.call(node.controller_id, logistics_client.PROTOCOL, "supply",
      { node = hostname, item = item, count = count, target = machine, tag = tag },
      { retries = 1, timeout = 30 })
  end

  local crafter = logistics_crafter.new({
    node = node,
    recipes = recipes,
    groups = groups,
    cells = cells,
    save = save,
    fetch = fetch,
    log = ctx.log,
  })
  node.crafter = crafter
  ctx.provide("logistics.crafter", crafter)

  -- CraftNet: when machines are free, ask for work instead of waiting to be sent it.
  -- The hub is the controller (on this computer or over rednet) or, without one, this
  -- node's own hub. An ask keeps its id when it is sent again after a lost answer, so it
  -- never gets two sets of batches.
  local asks = 0
  local next_ask = 0
  local function hub_here()
    local controller = services.get("logistics.controller")
    if controller then
      return controller
    end
    local lone = services.get("logistics.hub")
    return lone and lone.hub or nil
  end
  local library_checked = nil
  local function ask_for_work()
    local free = crafter.free()
    -- With nothing to offer it still asks now and then while it has cells: the answer
    -- carries the library's version, and library recipes may give its cells work.
    local wants_library = next(crafter.cells) ~= nil and (crafter.library_version == nil
      or not library_checked or os.clock() - library_checked > 60)
    if next(free) == nil and not wants_library then
      return logistics_crafter.CLAIM_SECONDS
    end
    if wants_library then
      library_checked = os.clock()
    end
    asks = asks + 1
    local args = { node = import("net").self_name(), ask = os.epoch("utc") .. ":" .. asks,
      free = free }
    local answer, err
    local hub = hub_here()
    if hub and hub.claim then
      answer = hub.claim(args.node, args.ask, args.free)
    elseif node.controller_id then
      answer, err = rpc.call(node.controller_id, logistics_client.PROTOCOL, "claim", args,
        { retries = 1, timeout = 10 })
    else
      return logistics_crafter.CLAIM_SECONDS
    end
    if not answer then
      ctx.log.warn("asking for crafting work: %s", tostring(err))
      return logistics_crafter.CLAIM_SECONDS
    end
    -- The hub's library changed (or was never fetched): take it over.
    if answer.library and answer.library ~= crafter.library_version then
      local library
      if hub and hub.library_get then
        library = hub.library_get()
      elseif node.controller_id then
        library = rpc.call(node.controller_id, logistics_client.PROTOCOL, "library", {},
          { retries = 1, timeout = 10 })
      end
      if type(library) == "table" then
        crafter.set_library(library)
      end
    end
    for _, batch in ipairs(answer.batches or {}) do
      local started, start_error = crafter.start(batch.item, batch.count, batch.tag)
      if not started then
        ctx.log.warn("batch %s: %s", tostring(batch.tag), tostring(start_error))
      end
    end
    if answer.batches then
      return 1 -- more may be free: ask again soon
    end
    return math.max(2, math.min(30, tonumber(answer.wait) or logistics_crafter.CLAIM_SECONDS))
  end

  local ok, err = pcall(function()
    while true do
      -- The node service restarted: start over with its new node (a restart of this
      -- service; running jobs are asked for again by the controller).
      if services.get("logistics.node") ~= node then
        error("the logistics node restarted", 0)
      end
      crafter.tick()
      if os.clock() >= next_ask then
        -- A little jitter, so nodes woken together do not all ask at once.
        next_ask = os.clock() + ask_for_work() + math.random() * 0.5
      end
      sleep(1)
    end
  end)
  if node.crafter == crafter then
    node.crafter = nil
  end
  if not ok then
    error(err, 0)
  end
end

return {
  name = "logistics-crafter",
  description = "Runs crafting jobs on this node's machines",
  after = { "logistics-node" },
  restart = "on-failure",
  run = run,
}

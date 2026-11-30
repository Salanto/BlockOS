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
  local logistics = import("logistics")
  local logistics_crafter = import("logistics_crafter")
  local path = import("paths").top(RECIPES_FILE)
  local groups_path = import("paths").top(GROUPS_FILE)
  local cells_path = import("paths").top(CELLS_FILE)

  -- The node service starts first; wait until it provides its node.
  local services = import("services")
  local node = services.await("logistics.node")

  local recipes_file = logistics.persisted(path, {})
  local groups_file = logistics.persisted(groups_path, {})
  local cells_file = logistics.persisted(cells_path, {})
  local recipes, groups, cells = recipes_file.state, groups_file.state, cells_file.state
  local function save()
    -- Library, known-machine and ME recipes come back by themselves after a restart: not
    -- saved here.
    local own = {}
    for item, recipe in pairs(recipes) do
      if not recipe.from_library and not recipe.from_known and not recipe.me then
        own[item] = recipe
      end
    end
    local ok = recipes_file.save(own) and groups_file.save(groups) and cells_file.save(cells)
    if ok then
      return true
    end
    return nil, "could not save the recipes (is the disk full?)"
  end

  -- An ingredient this node lacks: the controller carries it from another node
  -- straight into the machine (a retry is safe: rpc runs a request once).
  local link = node.hub_link or import("logistics_hub_link").new(node)
  local function fetch(item, count, machine, tag)
    if not link.has_controller() then
      return nil, "no controller to bring it from another node"
    end
    local hostname = import("net").self_name()
    return link.call("supply",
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
  local library_checked = nil
  local function ask_for_work()
    local free = crafter.free()
    -- With nothing to offer it still asks now and then while it has cells: the answer
    -- carries the library's version, and library recipes may give its cells work.
    local wants_library = (next(crafter.cells) ~= nil or crafter.has_known())
      and (crafter.library_version == nil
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
    local answer, err = link.call("claim", args, { retries = 1, timeout = 10 })
    if not answer and err == "no controller to ask" then
      return logistics_crafter.CLAIM_SECONDS
    end
    if not answer then
      ctx.log.warn("asking for crafting work: %s", tostring(err))
      return logistics_crafter.CLAIM_SECONDS
    end
    -- The hub's library changed (or was never fetched): take it over.
    if answer.library and answer.library ~= crafter.library_version then
      local library = link.call("library", {}, { retries = 1, timeout = 10 })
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

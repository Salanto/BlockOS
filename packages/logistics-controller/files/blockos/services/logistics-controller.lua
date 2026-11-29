-- logistics-controller service: merges the nodes' reports into one catalog, routes
-- requests to the node that can deliver, runs the levels (limits, alarms) and answers
-- players' tools, boards and programs (protocol "blockos.logistics").
--
-- Nodes find it through the domain service record "logistics" (or
-- "logistics-<name>"), else by its rednet name; they report every round. A node that
-- stops reporting is shown as stale, never forgotten automatically.
--
-- Items cross between nodes through ports on a wired main cable (logistics_ports):
-- ports are paired automatically when a node gives a chest the "port" role.
--
-- What every node last reported is saved (/etc/blockos/logistics-nodes, at most once a
-- minute) and taken back at start, so a node in an unloaded chunk still counts after a
-- restart, and the levels wait until the known nodes have reported (hub.is_warming).
-- Reports are only queued where they arrive and handled in a loop of their own: handling
-- one can wait (alarm outputs, alerts), and a report arriving meanwhile must not be lost.

-- The nodes as they last reported (hub.snapshot_nodes).
local NODES_FILE = "etc/blockos/logistics-nodes"
-- CraftNet's orders and demands (craftnet_book), so a restart loses no order.
local BOOK_FILE = "etc/blockos/craftnet-book"
-- CraftNet's shared recipe library and path orders.
local LIBRARY_FILE = "etc/blockos/craftnet-library"
-- Seconds between saves of the node snapshots (reports arrive every few seconds).
local SNAPSHOT_SECONDS = 60
-- Reports waiting to be handled; past this the oldest go (each one is full state).
local MAX_QUEUED_REPORTS = 256

local function config_path()
  return import("paths").top(import("logistics_client").CONTROLLER_FILE)
end

-- How the controller acts on a node elsewhere (built from logistics_client.NODE_OPS).
-- A retry is safe (rpc runs a request once), so a lost answer neither moves items twice
-- nor fails a move that happened.
local function remote_proxy(rpc, id, protocol)
  local proxy = import("logistics_client").node_proxy(function(op, args, timeout)
    return rpc.call(id, protocol, op, args, { retries = 1, timeout = timeout or 5 })
  end)
  proxy.id = id
  return proxy
end

-- Take over a node's lone-mode levels: limits and refill targets. Alarm outputs are
-- left out: they named the node's own sides and relays.
local function merge_levels(config, levels)
  local added = 0
  for item, watch in pairs(levels.watches or {}) do
    if not config.watches[item] then
      config.watches[item] = {
        label = watch.label,
        limit = watch.limit,
        refill_to = watch.refill_to,
        outputs = {},
      }
      added = added + 1
    end
  end
  return added
end

local function run(ctx)
  local rpc = import("rpc")
  local wire = import("wire")
  local logistics = import("logistics")
  local logistics_client = import("logistics_client")
  local logistics_handlers = import("logistics_handlers")
  local logistics_hub = import("logistics_hub")
  local logistics_ports = import("logistics_ports")
  local log = ctx.log

  local path = config_path()
  -- A controller that starts without its books takes the newest BAK- copy (if any).
  local craftnet_backup = import("craftnet_backup")
  local backup_files = {
    ["craftnet-book"] = import("paths").top(BOOK_FILE),
    ["craftnet-library"] = import("paths").top(LIBRARY_FILE),
    ["logistics-controller"] = path,
    ["logistics-nodes"] = import("paths").top(NODES_FILE),
  }
  if ctx.config.get("blockos.logistics.backup", false) then
    local restored = craftnet_backup.restore(backup_files)
    if #restored > 0 then
      log.warn("restored from a BAK- floppy: %s", table.concat(restored, ", "))
    end
  end
  local config_file = logistics.persisted(path, {})
  local config = logistics.normalise(config_file.state)
  local function save()
    if config_file.save(config) then
      return true
    end
    return nil, "could not save the controller config (is the disk full?)"
  end
  if not fs.exists(path) then
    save()
  end

  local hostname = import("net").self_name()
  -- Slow work (pairing a port, asking a node to craft) runs in its own loop, not in
  -- the one receiving reports: waiting for an rpc answer there swallows other nodes'
  -- reports.
  local WORK_EVENT = "logistics_controller_work"
  local work = {}
  local function defer(job)
    work[#work + 1] = job
    os.queueEvent(WORK_EVENT)
  end
  local function work_loop()
    while true do
      local job = table.remove(work, 1)
      if job then
        local done, job_error = pcall(job)
        if not done then
          log.warn("controller work failed: %s", tostring(job_error))
        end
      else
        os.pullEvent(WORK_EVENT)
      end
    end
  end

  local ports = logistics_ports.new(config, save)
  local book_path = import("paths").top(BOOK_FILE)
  local hub = logistics_hub.new({
    library = logistics.persisted(import("paths").top(LIBRARY_FILE)),
    book = logistics.persisted(book_path),
    config = config,
    save = save,
    defer = defer,
    transfer = ports.transfer,
    port_status = ports.status,
    hostname = hostname,
    raise_alert = import("alerts").raise,
    title = "Logistics" .. (config.name and (" " .. config.name) or ""),
    log = log.warn,
  })

  -- Nodes from before a restart: stale until they report, counted in the levels.
  local nodes_file = logistics.persisted(import("paths").top(NODES_FILE))
  hub.restore_nodes(nodes_file.state, function(id)
    return remote_proxy(rpc, id, logistics_client.NODE_PROTOCOL)
  end)
  local snapshot_due, snapshot_at = false, os.clock()
  local backup_at = -math.huge -- the first copy right away
  local function save_snapshot()
    if nodes_file.save(hub.snapshot_nodes()) then
      snapshot_due, snapshot_at = false, os.clock()
    else
      log.warn("could not save the node snapshots (is the disk full?)")
    end
  end

  local handlers, require_admin = logistics_handlers.new(hub)

  --- Move a node's lone-mode levels to the controller (once).
  handlers.import_levels = rpc.with_args({ node = { type = "string", max = 32 } },
    function(request_ctx, args)
      local ok, err = require_admin(request_ctx)
      if not ok then
        return nil, err
      end
      local entry = hub.nodes[args.node]
      if not entry then
        return nil, "no node called " .. args.node .. " has reported yet"
      end
      local levels, export_error = entry.proxy.export_levels()
      if not levels then
        return nil, export_error
      end
      local added = merge_levels(config, levels)
      local saved, save_error = save()
      if not saved then
        return nil, save_error
      end
      hub.check_levels()
      return { added = added }
    end)
  rpc.once(handlers.import_levels) -- the node hands its levels over only once

  ctx.provide("logistics.hub", {
    hub = hub,
    handlers = handlers,
    config = config,
    describe = hostname,
  })
  -- A node on this same computer hands its reports over directly (no rednet).
  ctx.provide("logistics.controller", hub)

  -- Be findable: by rednet name (works without a domain) and, in a domain, as the
  -- "logistics" (or "logistics-<name>") service record.
  local service_type = logistics_client.service_type(config.name)
  local registered, register_error = import("discovery").advertise(service_type,
    logistics_client.PROTOCOL)
  if not registered then
    log.warn("could not register the %s service record: %s", service_type,
      tostring(register_error))
  end

  local function on_report(sender, message)
    local event = wire.parse(message, "event", logistics_client.REPORT_SCHEMA)
    if not event or event.topic ~= logistics_client.REPORT_TOPIC then
      return
    end
    local name = event.data.node
    if not hub.nodes[name] then
      -- The same computer under a new name: a rename, not a second node.
      for old, known in pairs(hub.nodes) do
        if known.proxy.id == sender and hub.rename_node(old, name) then
          ports.rename_node(old, name)
          log.info("node %s is now called %s", old, name)
          break
        end
      end
    end
    local entry = hub.nodes[name]
    if entry and entry.proxy.id ~= sender then
      log.info("node %s now reports from computer #%d", name, sender)
    end
    local proxy = (entry and entry.proxy.id == sender) and entry.proxy
      or remote_proxy(rpc, sender, logistics_client.NODE_PROTOCOL)
    hub.update(name, event.data, proxy)
    snapshot_due = true
    for _, handle in ipairs(ports.check(name, hub.nodes[name].report.blocks)) do
      defer(function()
        local main, err = ports.pair(name, handle, proxy)
        -- A port that does not pair is a notice here (an alert in a domain), with what to do.
        local notice = "logistics_port_" .. name .. "/" .. handle
        if main then
          log.info("port %s/%s is %s on the main cable", name, handle, main)
          import("notices").clear(notice)
        else
          log.warn("pairing port %s/%s: %s", name, handle, tostring(err))
          local text = tostring(err):find("nothing in its chests", 1, true)
            and ("The port of " .. name .. " cannot be paired: it has nothing to use as a"
              .. " marker. Put any item into one of its chests.")
            or ("The port of " .. name .. " is not paired yet: " .. tostring(err))
          if not tostring(err):find("crossing right now", 1, true) then
            import("notices").set(notice, text, "warn")
          end
        end
      end)
    end
  end

  -- Reports wait here between the loop that receives them and the one that handles them.
  local REPORT_EVENT = "logistics_controller_report"
  local reports = {}

  local ok, err = pcall(parallel.waitForAny,
    function() rpc.serve(logistics_client.PROTOCOL, handlers) end,
    -- Several runners, so a slow crossing does not hold up deliveries and crafting
    -- pushes behind it (each job waits on its own rpc calls).
    work_loop,
    work_loop,
    work_loop,
    function()
      -- Levels held back by the 2 s limit (or the warm-up) are checked here.
      while true do
        sleep(logistics_hub.LEVELS_SECONDS)
        hub.check_levels_if_due()
        hub.check_nodes()
        hub.craftnet_tick()
        if snapshot_due and os.clock() - snapshot_at >= SNAPSHOT_SECONDS then
          save_snapshot()
        end
        if ctx.config.get("blockos.logistics.backup", false)
          and os.clock() - backup_at >= craftnet_backup.SECONDS then
          backup_at = os.clock()
          hub.save_book(true)
          if craftnet_backup.save(backup_files) == 0 then
            log.warn("no BAK- floppy to copy the crafting books to (put in a blank one)")
          end
        end
      end
    end,
    function()
      -- Receiving never waits: it only queues.
      while true do
        local _, sender, message, protocol = os.pullEvent("rednet_message")
        if protocol == logistics_client.NODE_PROTOCOL then
          reports[#reports + 1] = { sender = sender, message = message }
          if #reports > MAX_QUEUED_REPORTS then
            table.remove(reports, 1)
          end
          os.queueEvent(REPORT_EVENT)
        end
      end
    end,
    function()
      while true do
        local report = table.remove(reports, 1)
        if report then
          on_report(report.sender, report.message)
        else
          os.pullEvent(REPORT_EVENT)
        end
      end
    end
  )
  if snapshot_due then
    save_snapshot() -- the service is stopping on purpose: keep the latest
  end
  hub.save_book(true)
  hub.stop()
  if not ok then
    error(err, 0)
  end
end

return {
  name = "logistics-controller",
  description = "Merges the logistics nodes, routes requests and runs the levels",
  after = { "net", "domain-client" },
  restart = "on-failure",
  run = run,
}

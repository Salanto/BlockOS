--- Supervised services. A service is `/blockos/services/<name>.lua` returning
-- `{ name, description?, run(ctx) }`. It runs as a scheduler task, never gets
-- `terminate`, and its `print`, `write` and `printError` go to the log (services never
-- draw on the terminal).
--
-- States: running, restarting (crashed, waiting to start again), failed (crashed too
-- often), stopped (run returned). A crash restarts it after a growing wait; MAX_CRASHES
-- crashes within WINDOW seconds mark it failed until it is started again by hand or the
-- computer reboots. Failed services are what the status report sends to the server.
-- @module services

local log = import("log")

local services = {}

--- Crashes within WINDOW seconds that mark a service failed.
services.MAX_CRASHES = 5
services.WINDOW = 120

--- Seconds to wait before restarting after the n-th recent crash.
-- @tparam number crashes
-- @treturn number
function services.backoff(crashes)
  return math.min(2 ^ (crashes - 1), 30)
end

-- The environment a service file and its run function see: the usual globals, with
-- printing sent to the log.
local function service_env(logger)
  local function text(...)
    local parts = table.pack(...)
    for index = 1, parts.n do
      parts[index] = tostring(parts[index])
    end
    return table.concat(parts, " ", 1, parts.n)
  end
  return setmetatable({
    print = function(...) logger.info("%s", text(...)) end,
    write = function(...) logger.info("%s", text(...)) end,
    printError = function(...) logger.error("%s", text(...)) end,
  }, { __index = _G })
end

--- Load one service definition.
-- @tparam string path
-- @treturn[1] table The definition.
-- @treturn[2] nil
-- @treturn[2] string error message
function services.load(path)
  local name = fs.getName(path):gsub("%.lua$", "")
  local env = service_env(log.for_source(name))
  local chunk, load_error = loadfile(path, "t", env)
  if not chunk then
    return nil, load_error
  end
  local ok, definition = pcall(chunk)
  if not ok then
    return nil, tostring(definition)
  end
  if type(definition) ~= "table" or type(definition.run) ~= "function" then
    return nil, path .. " does not return { name, run }"
  end
  definition.name = definition.name or name
  return definition
end

--- Create a supervisor over a scheduler.
-- @tparam table scheduler From scheduler.new.
-- @tparam[opt] table options
--   clock    function() -> seconds (default os.clock)
--   backoff  function(crashes) -> seconds (default services.backoff)
-- @treturn table supervisor { start, start_all, status }
function services.new(scheduler, options)
  options = options or {}
  local clock = options.clock or os.clock
  local backoff = options.backoff or services.backoff
  local supervisor = { entries = {} }

  local function recent_crashes(entry)
    local now, kept = clock(), {}
    for _, time in ipairs(entry.crashes) do
      if now - time <= services.WINDOW then
        kept[#kept + 1] = time
      end
    end
    entry.crashes = kept
    return #kept
  end

  local launch

  local function on_exit(entry, ok, err)
    local logger = log.for_source(entry.definition.name)
    if ok then
      entry.state = "stopped"
      logger.info("stopped")
      return
    end
    entry.last_error = tostring(err)
    entry.crashes[#entry.crashes + 1] = clock()
    local count = recent_crashes(entry)
    logger.error("crashed: %s", entry.last_error)
    if count >= services.MAX_CRASHES then
      entry.state = "failed"
      logger.error("failed: %d crashes in %d s", count, services.WINDOW)
      return
    end
    entry.state = "restarting"
    local wait = backoff(count)
    entry.restart_task = scheduler.spawn(entry.definition.name .. " restart", function()
      sleep(wait)
      launch(entry)
    end)
  end

  launch = function(entry)
    local definition = entry.definition
    local logger = log.for_source(definition.name)
    local ctx = { name = definition.name, log = logger }
    entry.state = "running"
    entry.task = scheduler.spawn(definition.name, function()
      definition.run(ctx)
    end, {
      on_exit = function(ok, err) on_exit(entry, ok, err) end,
    })
  end

  --- Start a service (again).
  -- @tparam table definition From services.load.
  function supervisor.start(definition)
    local entry = supervisor.entries[definition.name]
    if entry then
      -- Started again by hand: the old run and any pending restart go.
      for _, task in ipairs({ entry.task, entry.restart_task }) do
        if not task.is_stopped then
          scheduler.stop(task)
        end
      end
    end
    entry = { definition = definition, crashes = {} }
    supervisor.entries[definition.name] = entry
    launch(entry)
  end

  --- Start every service in a directory. Files that do not load are logged and skipped.
  -- @tparam string dir
  -- @treturn number How many started.
  function supervisor.start_all(dir)
    if not fs.isDir(dir) then
      return 0
    end
    local started = 0
    local names = fs.list(dir)
    table.sort(names)
    for _, file in ipairs(names) do
      if file:match("%.lua$") then
        local definition, err = services.load(fs.combine(dir, file))
        if definition then
          supervisor.start(definition)
          started = started + 1
        else
          log.write("ERROR", "services", "%s: %s", file, tostring(err))
        end
      end
    end
    return started
  end

  --- Every service's state.
  -- @treturn table [name] = { state, crashes, error? }
  function supervisor.status()
    local result = {}
    for name, entry in pairs(supervisor.entries) do
      result[name] = {
        state = entry.state,
        crashes = recent_crashes(entry),
        error = entry.last_error,
      }
    end
    return result
  end

  return supervisor
end

return services

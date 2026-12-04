--- A small coroutine scheduler: runs tasks side by side, hands each the events it waits
-- for, and tells the owner when a task ends. Unlike `parallel`, tasks can be added and
-- stopped while it runs (services restart, the session comes and goes).
--
-- `terminate` (Ctrl+T) only reaches tasks started with `{ terminate = true }`: services
-- must never be stopped by a key press.
-- @module scheduler

local scheduler = {}

--- Create a scheduler.
-- @treturn table { spawn, stop, run, count }
function scheduler.new()
  local self = { tasks = {} }

  --- Add a task. It starts on the scheduler's next turn.
  -- @tparam string name For messages.
  -- @tparam function fn The task's body.
  -- @tparam[opt] table options
  --   terminate  (boolean) also hand it `terminate` events
  --   on_exit    function(ok, err): the task returned (true) or raised (false, err)
  -- @treturn table The task (pass it to stop).
  function self.spawn(name, fn, options)
    options = options or {}
    local task = {
      name = name,
      co = coroutine.create(fn),
      filter = nil,
      is_new = true,
      wants_terminate = options.terminate == true,
      on_exit = options.on_exit,
    }
    self.tasks[#self.tasks + 1] = task
    -- Wake the loop, so a task added from outside a task starts at once.
    os.queueEvent("scheduler_spawn")
    return task
  end

  --- Remove a task without running it again (on_exit is not called).
  -- @tparam table task
  function self.stop(task)
    task.is_stopped = true -- also skipped if the current turn already listed it
    for index, candidate in ipairs(self.tasks) do
      if candidate == task then
        table.remove(self.tasks, index)
        return
      end
    end
  end

  --- How many tasks there are.
  function self.count()
    return #self.tasks
  end

  local function finish(task, ok, err)
    self.stop(task)
    if task.on_exit then
      task.on_exit(ok, err)
    end
  end

  local function resume(task, event)
    local ok, result = coroutine.resume(task.co, table.unpack(event, 1, event.n))
    if not ok then
      finish(task, false, result)
    elseif coroutine.status(task.co) == "dead" then
      finish(task, true)
    else
      task.filter = result
    end
  end

  local function wants(task, event)
    local name = event[1]
    if name == "terminate" then
      return task.wants_terminate
    end
    return task.filter == nil or task.filter == name
  end

  -- Start every task added since the last turn (each gets no event, like a fresh
  -- coroutine), until no more were added meanwhile.
  local function start_new()
    local started = true
    while started do
      started = false
      for _, task in ipairs({ table.unpack(self.tasks) }) do
        if task.is_new and not task.is_stopped then
          task.is_new = false
          started = true
          resume(task, { n = 0 })
        end
      end
    end
  end

  --- Run until no tasks are left.
  function self.run()
    start_new()
    while #self.tasks > 0 do
      local event = table.pack(os.pullEventRaw())
      for _, task in ipairs({ table.unpack(self.tasks) }) do
        if not task.is_new and not task.is_stopped and wants(task, event) then
          resume(task, event)
        end
      end
      start_new()
    end
  end

  return self
end

return scheduler

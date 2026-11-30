--- Coroutine scheduler for background services.
--
-- Works like CC's `parallel`, except that:
--
-- * tasks can be added and removed while it runs,
-- * a crashing task never takes the others down (errors, including
--   "Too long without yielding", are returned from coroutine.resume and passed
--   to the task's exit callback instead of being re-thrown),
-- * `terminate` is never delivered, so Ctrl+T cannot kill services.
--
-- Each task's os.pullEvent filter is respected, which turtle movement and
-- rednet rely on.
-- @module scheduler

local Scheduler = {}
Scheduler.__index = Scheduler

--- The event that starts deferred tasks, one per event (see Scheduler:set_deferred).
local START_EVENT = "blockos_task_start"

--- Create an empty scheduler.
-- @treturn Scheduler
local function new()
  local self = setmetatable({}, Scheduler)
  self.tasks = {}
  self.hooks = {}
  self.pending = {} -- deferred tasks not started yet, in spawn order
  return self
end

local function finish(self, task, ok, err)
  if self.tasks[task.name] == task then
    self.tasks[task.name] = nil
  end
  task.is_dead = true
  if task.on_exit then
    task.on_exit(ok, err)
  end
end

-- The task running right now (nil outside the scheduler, e.g. the user's session).
local running_task = nil

--- Name of the task (service) running right now, or nil. Code that must not act as
-- the logged-in user (rpc's default token) checks it.
local function current()
  return running_task
end

--- Run code as a program, not as the service around it (a remote shell's session
-- runs the admin's programs inside the manage service).
-- @tparam function fn
-- @return What fn returns.
local function outside(fn, ...)
  local previous = running_task
  running_task = nil
  local results = table.pack(fn(...))
  running_task = previous
  return table.unpack(results, 1, results.n)
end

-- Resume a task with an event and record what it waits for next.
local function resume(self, task, ...)
  local previous = running_task
  running_task = task.name
  local ok, filter_or_error = coroutine.resume(task.coroutine, ...)
  running_task = previous
  if not ok then
    finish(self, task, false, filter_or_error)
  elseif coroutine.status(task.coroutine) == "dead" then
    finish(self, task, true)
  else
    task.filter = filter_or_error
  end
end

-- Ask for the next deferred start (once: a start event already queued covers it).
local function queue_start(self)
  if not self.start_queued and #self.pending > 0 then
    self.start_queued = true
    os.queueEvent(START_EVENT)
  end
end

--- Start tasks spawned from now on at a later turn of the scheduler, one per turn, instead
-- of right away. The kernel uses it at boot: whatever a service does before its first
-- yield (reading a large directory, scanning disks) then runs after the login screen is
-- up, and the screen keeps taking keys between services.
-- @tparam boolean is_deferred
function Scheduler:set_deferred(is_deferred)
  self.deferred = is_deferred
end

--- Called as on_started(name, seconds) after a task's first run, with the computer time
-- it took before yielding (the kernel logs slow ones).
-- @tparam function fn
function Scheduler:set_on_started(fn)
  self.on_started = fn
end

-- First run of a task, timed.
local function start(self, task)
  local started = os.clock()
  resume(self, task)
  if self.on_started then
    self.on_started(task.name, os.clock() - started)
  end
end

--- Start a task. It runs immediately until its first yield (deferred: at a later turn).
-- @tparam string name Unique task name.
-- @tparam function fn The task body.
-- @tparam[opt] function on_exit Called as on_exit(ok, err) when the task
--   returns or crashes (not when it is killed).
function Scheduler:spawn(name, fn, on_exit)
  if self.tasks[name] then
    error("task already running: " .. name, 2)
  end
  local task = { name = name, coroutine = coroutine.create(fn), on_exit = on_exit }
  self.tasks[name] = task
  if self.deferred then
    task.is_pending = true
    self.pending[#self.pending + 1] = task
    queue_start(self)
    return
  end
  start(self, task)
end

-- The next deferred task: started now, and the next start asked for.
local function start_next(self)
  self.start_queued = false
  local task = table.remove(self.pending, 1)
  while task and task.is_dead do -- killed before it started
    task = table.remove(self.pending, 1)
  end
  if task then
    task.is_pending = nil
    start(self, task)
  end
  queue_start(self)
end

--- Stop a task without calling its exit callback.
-- @tparam string name
-- @treturn boolean False if no such task was running.
function Scheduler:kill(name)
  local task = self.tasks[name]
  if not task then
    return false
  end
  self.tasks[name] = nil
  task.is_dead = true
  return true
end

--- @tparam string name
-- @treturn boolean
function Scheduler:is_running(name)
  return self.tasks[name] ~= nil
end

--- Register a function that sees every event before the tasks do.
-- @tparam function hook Called as hook(event_name, ...).
function Scheduler:add_hook(hook)
  self.hooks[#self.hooks + 1] = hook
end

--- Deliver one event to every task waiting for it.
-- @tparam table event A packed event (table.pack(os.pullEventRaw())).
function Scheduler:dispatch(event)
  if event[1] == "terminate" then
    return
  end
  if event[1] == START_EVENT then
    start_next(self)
    return
  end
  for _, hook in ipairs(self.hooks) do
    hook(table.unpack(event, 1, event.n))
  end

  -- Copy first: tasks may start or stop other tasks while we iterate.
  local waiting = {}
  for _, task in pairs(self.tasks) do
    waiting[#waiting + 1] = task
  end
  for _, task in ipairs(waiting) do
    local wants_event = task.filter == nil or task.filter == event[1]
    if not task.is_dead and not task.is_pending and wants_event then
      resume(self, task, table.unpack(event, 1, event.n))
    end
  end
end

--- Pull and dispatch events forever.
function Scheduler:run()
  while true do
    self:dispatch(table.pack(os.pullEventRaw()))
  end
end

return { new = new, current = current, outside = outside }

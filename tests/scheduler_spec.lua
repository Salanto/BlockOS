-- The scheduler and supervised services.
return function(t)
  t.it("tasks run side by side and get the events they wait for", function()
    local tasks = t.fresh_import()("scheduler").new()
    local seen = {}
    tasks.spawn("a", function()
      local _, value = os.pullEvent("test_a")
      seen[#seen + 1] = "a" .. value
    end)
    tasks.spawn("b", function()
      local _, value = os.pullEvent("test_b")
      seen[#seen + 1] = "b" .. value
    end)
    tasks.spawn("sender", function()
      os.queueEvent("test_b", 2)
      os.queueEvent("test_a", 1)
    end)
    tasks.run()
    t.eq(table.concat(seen, " "), "b2 a1")
  end)

  t.it("terminate only reaches tasks that asked for it", function()
    local tasks = t.fresh_import()("scheduler").new()
    local got = {}
    local service = tasks.spawn("service", function()
      while true do
        local event = os.pullEventRaw()
        got[#got + 1] = "service:" .. event
      end
    end)
    tasks.spawn("session", function()
      os.queueEvent("terminate")
      local event = os.pullEventRaw("terminate")
      got[#got + 1] = "session:" .. event
      tasks.stop(service)
    end, { terminate = true })
    tasks.run()
    t.eq(table.concat(got, " "):find("service:terminate"), nil)
    t.ok(table.concat(got, " "):find("session:terminate"))
  end)

  t.it("on_exit tells a task's owner how it ended", function()
    local tasks = t.fresh_import()("scheduler").new()
    local results = {}
    tasks.spawn("fine", function() end, {
      on_exit = function(ok) results.fine = ok end,
    })
    tasks.spawn("broken", function() error("boom", 0) end, {
      on_exit = function(ok, err) results.broken = { ok, err } end,
    })
    tasks.run()
    t.eq(results.fine, true)
    t.eq(results.broken[1], false)
    t.eq(results.broken[2], "boom")
  end)

  -- A supervisor over a scheduler, with fast restarts and a clock the test moves.
  local function supervised(import)
    local tasks = import("scheduler").new()
    local now = 0
    local supervisor = import("services").new(tasks, {
      clock = function() return now end,
      backoff = function() return 0 end,
    })
    return tasks, supervisor, function(seconds) now = now + seconds end
  end

  t.it("a crashing service restarts, and fails after too many crashes", function()
    local import = t.fresh_import()
    local tasks, supervisor = supervised(import)
    local runs = 0
    supervisor.start({ name = "flaky", run = function()
      runs = runs + 1
      error("broken " .. runs, 0)
    end })
    tasks.run()
    t.eq(runs, import("services").MAX_CRASHES)
    local status = supervisor.status().flaky
    t.eq(status.state, "failed")
    t.eq(status.error, "broken " .. runs)
  end)

  t.it("crashes far apart never fail a service", function()
    local import = t.fresh_import()
    local tasks, supervisor, advance = supervised(import)
    local runs = 0
    supervisor.start({ name = "rare", run = function()
      runs = runs + 1
      advance(import("services").WINDOW + 1)
      if runs < 8 then
        error("again", 0)
      end
    end })
    tasks.run()
    t.eq(runs, 8)
    t.eq(supervisor.status().rare.state, "stopped")
  end)

  t.it("service files print into the log, never on the terminal", function()
    local import = t.fresh_import()
    local dir = fs.combine(t.sandbox, "blockos/services")
    t.write(dir .. "/hello.lua",
      "return { run = function() print('hello from a service') end }")
    t.write(dir .. "/broken.lua", "return 42")
    local tasks, supervisor = supervised(import)
    t.eq(supervisor.start_all(dir), 1, "the broken definition is skipped")
    tasks.run()
    local text = t.read(import("paths").log())
    t.ok(text:find("hello: hello from a service", 1, true), text)
    t.ok(text:find("broken.lua", 1, true), "the skipped file is logged")
    t.eq(supervisor.status().hello.state, "stopped")
  end)
end

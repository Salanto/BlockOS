-- The login screen and setting a computer up as the server.
return function(t)
  local function hidden_screen(fn)
    local screen = window.create(term.current(), 1, 1, 51, 19, false)
    local previous = term.redirect(screen)
    local results = table.pack(pcall(fn))
    term.redirect(previous)
    assert(results[1], results[2])
    return table.unpack(results, 2, results.n)
  end

  -- A session over a fake domain where ann's password is "pw".
  local function fake_session(import, is_joined)
    local session = import("session")
    session.PAUSE = 0
    local seen = { logins = 0 }
    local fake = {
      is_joined = function() return is_joined end,
      membership = function() return { domain = "home" } end,
      login = function(user, password)
        seen.logins = seen.logins + 1
        if password == "pw" then
          return { user = user, token = "token-" .. user, groups = { "admins", "users" } }
        end
        return nil, "wrong user name or password"
      end,
      call = function(op) seen.called = op end,
    }
    session.env.domain = function() return fake end
    session.env.run_shell = function() seen.user = blockos.user end
    session.env.server_setup = function() return nil end
    _G.blockos = {}
    return session, seen
  end

  local function typed(...)
    local events = {}
    for _, item in ipairs({ ... }) do
      if item == "terminate" then
        events[#events + 1] = { "terminate" }
      else
        events[#events + 1] = { "paste", item }
        events[#events + 1] = { "key", keys.enter }
      end
    end
    return events
  end

  t.it("a user logs in, gets the shell, and is logged out after it", function()
    local session, seen = fake_session(t.fresh_import(), true)
    hidden_screen(function()
      t.with_input(session.run_once, typed("ann", "wrong", "ann", "pw"))
    end)
    t.eq(seen.logins, 2, "the wrong password was refused, then asked again")
    t.eq(seen.user.name, "ann")
    t.eq(seen.user.token, "token-ann")
    t.ok(seen.user.is_admin, "admins are admins")
    t.eq(seen.called, "logout")
    t.eq(blockos.user, nil, "nobody is logged in after the shell")
  end)

  t.it("Ctrl+T does not get past the login screen", function()
    local session, seen = fake_session(t.fresh_import(), true)
    hidden_screen(function()
      t.with_input(session.run_once, typed("terminate", "ann", "terminate", "pw"))
    end)
    t.eq(seen.user.name, "ann")
  end)

  t.it("a computer outside a domain only offers to join", function()
    local session, seen = fake_session(t.fresh_import(), false)
    local joined = false
    session.join_screen = function() joined = true end
    hidden_screen(function()
      t.with_input(session.run_once, typed("j"))
    end)
    t.ok(joined)
    t.eq(seen.user, nil, "no shell without a login")
  end)

  t.it("joining asks what the computer is for, by number", function()
    local session = fake_session(t.fresh_import(), false)
    local roles = {
      { name = "storage-room", description = "a room" },
      { name = "terminal", description = "a terminal" },
    }
    local picked = hidden_screen(function()
      return t.with_input(function() return session.pick_role(roles) end, typed("9", "2"))
    end)
    t.eq(picked[1], "terminal", "a number out of range is asked again")
    local none = hidden_screen(function()
      return t.with_input(function() return session.pick_role(roles) end, typed(""))
    end)
    t.eq(#none, 0, "Enter alone picks no role")
  end)

  t.it("server setup creates the domain and the server serves it to itself", function()
    local import = t.fresh_import()
    local setup = import("server_setup")
    -- Its own domain name: a server elsewhere (the test peer) may still serve "home".
    assert(setup.setup("setup-test", "ann", "secret"))
    t.ok(not setup.setup("setup-test", "bob", "x"), "only once")
    local domain = import("domain")
    t.eq(domain.membership().hostname, "server")
    t.eq(domain.membership().server_id, os.getComputerID())

    local tasks = import("scheduler").new()
    _G.blockos = { spawn = tasks.spawn }
    local definition = import("services").load(
      fs.combine(t.repo, "packages/server/files/blockos/services/server.lua"))
    local server_error
    local server = tasks.spawn("server", function()
      definition.run({ name = "server", log = import("log").for_source("server") })
    end, { on_exit = function(_, err) server_error = err end })
    local login, resolved
    tasks.spawn("client", function()
      login = domain.login("ann", "secret")
      resolved = domain.resolve("server")
      tasks.stop(server)
    end)
    tasks.run()
    t.eq(login and login.user, "ann")
    t.eq(resolved, os.getComputerID(), "server stopped with: " .. tostring(server_error))
    rednet.unhost(domain.PROTOCOL)
    os.setComputerLabel(nil)
  end)
end

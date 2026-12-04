-- The server: its directory, its handlers, and the domain client against it.
return function(t)
  local function new_directory(import)
    local dir = import("directory").new()
    assert(dir.create("home", "ann", "secret"))
    return dir
  end

  t.it("a new domain has its first admin", function()
    local dir = new_directory(t.fresh_import())
    t.ok(dir.is_admin("ann"))
    t.ok(dir.check_password("ann", "secret"))
    t.ok(not dir.check_password("ann", "wrong"))
    t.ok(not dir.create("other", "bob", "x"), "one domain per server")
    t.eq(dir.data.users.ann.hash ~= "secret", true, "no plain password stored")
  end)

  t.it("logins give tokens that expire and end on logout", function()
    local import = t.fresh_import()
    local directory = import("directory")
    local dir = new_directory(import)
    local now = 1000
    directory.env.now = function() return now end
    local session = assert(dir.login("ann", "secret"))
    t.eq(dir.validate(session.token).name, "ann")
    t.ok(dir.validate(session.token).is_admin)
    now = now + directory.SESSION_SECONDS + 1
    t.ok(not dir.validate(session.token), "expired")
    session = assert(dir.login("ann", "secret"))
    dir.logout(session.token)
    t.ok(not dir.validate(session.token), "logged out")
    t.ok(not dir.login("ann", "wrong"))
  end)

  t.it("groups: users always, everyone-groups, and declared groups created once", function()
    local dir = new_directory(t.fresh_import())
    assert(dir.user_add("bob", "pw"))
    local created = dir.groups_ensure({
      { name = "storage-admins" },
      { name = "storage-users", everyone = true },
    })
    t.eq(#created, 2)
    t.eq(#dir.groups_ensure({ { name = "storage-users" } }), 0, "existing groups are kept")
    t.eq(table.concat(dir.groups_of("bob"), " "), "storage-users users")
    assert(dir.group_member("storage-admins", "bob", true))
    t.eq(table.concat(dir.groups_of("bob"), " "), "storage-admins storage-users users")
    assert(dir.user_del("bob"))
    t.eq(dir.data.groups["storage-admins"].members.bob, nil, "gone from groups too")
  end)

  t.it("computers join under a name, rename, and offer services", function()
    local dir = new_directory(t.fresh_import())
    local joined = assert(dir.join(7, "room-1"))
    t.eq(dir.computer_of(joined.computer_token).hostname, "room-1")
    t.ok(not dir.join(8, "room-1"), "another computer cannot take the name")
    assert(dir.join(7, "ores"))
    t.eq(dir.resolve("room-1"), nil, "renamed")
    t.eq(dir.resolve("ores"), 7)
    assert(dir.service_register("storage-room", "ores"))
    t.eq(dir.service_find("storage-room")[1].id, 7)
    dir.leave("ores")
    t.eq(#dir.service_find("storage-room"), 0)
  end)

  -- The server's handlers and the domain client on this computer, in one scheduler.
  local function with_server(import, client)
    local dir = new_directory(import)
    local saves = 0
    local handlers = import("server_handlers").new(dir, function() saves = saves + 1 end)
    local tasks = import("scheduler").new()
    local server = tasks.spawn("server", function()
      import("rpc").serve(import("domain").PROTOCOL, handlers, { spawn = tasks.spawn })
    end)
    local result
    tasks.spawn("client", function()
      result = client(import("domain"), os.getComputerID())
      tasks.stop(server)
    end)
    tasks.run()
    return result, dir, saves
  end

  t.it("a computer joins, logs users in and finds services", function()
    local import = t.fresh_import()
    local result, dir = with_server(import, function(domain, server_id)
      local out = {}
      out.bad_join = select(2, domain.join(server_id, "pc", "ann", "wrong"))
      out.roles = domain.role_list(server_id)
      out.membership = assert(domain.join(server_id, "pc", "ann", "secret",
        { out.roles[1].name }))
      out.config = domain.config()
      local session = assert(domain.login("ann", "secret"))
      out.user = domain.validate(session.token)
      assert(domain.register_service("storage-room"))
      out.rooms = domain.find_service("storage-room")
      out.id = domain.resolve("pc")
      out.status = domain.report({ version = "test", problems = {} })
      return out
    end)
    t.eq(result.bad_join, "wrong user name or password")
    t.eq(result.membership.domain, "home")
    t.eq(result.membership.hostname, "pc")
    t.ok(#result.roles > 0, "the roles are listed before joining")
    t.eq(result.config.roles[1], result.roles[1].name, "the role picked when joining")
    t.eq(result.user.name, "ann")
    t.eq(result.rooms[1].hostname, "pc")
    t.eq(result.id, os.getComputerID())
    t.eq(result.status, true)
    t.eq(dir.status.pc.version, "test")
    t.eq(os.getComputerLabel(), "pc", "the computer is labelled with its name")
    os.setComputerLabel(nil)
  end)

  t.it("admin operations need an admin; computers need their token", function()
    local import = t.fresh_import()
    local result = with_server(import, function(domain, server_id)
      local out = {}
      local rpc = import("rpc")
      out.anonymous = select(2, rpc.call(server_id, domain.PROTOCOL, "resolve", { name = "x" }))
      assert(domain.join(server_id, "pc", "ann", "secret"))
      local ann = assert(domain.login("ann", "secret"))
      out.added = rpc.call(server_id, domain.PROTOCOL, "user_add",
        { name = "bob", password = "pw" }, { token = ann.token })
      local bob = assert(domain.login("bob", "pw"))
      out.bob_adds = select(2, rpc.call(server_id, domain.PROTOCOL, "user_add",
        { name = "eve", password = "pw" }, { token = bob.token }))
      out.bob_passwd = rpc.call(server_id, domain.PROTOCOL, "passwd",
        { password = "new" }, { token = bob.token })
      out.list = rpc.call(server_id, domain.PROTOCOL, "list", {}, { token = bob.token })
      return out
    end)
    t.eq(result.anonymous, "this computer is not in the domain")
    t.eq(result.added, true)
    t.eq(result.bob_adds, "only admins may do that")
    t.eq(result.bob_passwd, true, "anyone may change their own password")
    t.eq(#result.list.users, 2)
    t.eq(result.list.computers[1].hostname, "pc")
    os.setComputerLabel(nil)
  end)

  t.it("a computer joins a server on another computer", function()
    t.peer([[
      local tasks = import("scheduler").new()
      local dir = import("directory").new()
      dir.create("home", "ann", "secret")
      local handlers = import("server_handlers").new(dir, function() end)
      rednet.host(import("domain").PROTOCOL, "home")
      tasks.spawn("server", function()
        import("rpc").serve(import("domain").PROTOCOL, handlers, { spawn = tasks.spawn })
      end)
      tasks.run()
    ]])
    local domain = t.fresh_import()("domain")
    local server_id = domain.find_server("home")
    local peer_error = t.peer_error()
    t.ok(not peer_error, "the peer's server stopped: " .. tostring(peer_error))
    t.eq(server_id, 1, "found by the domain's name")
    assert(domain.join(server_id, "it-host", "ann", "secret"))
    local session = assert(domain.login("ann", "secret"))
    t.eq(domain.validate(session.token).name, "ann")
    os.setComputerLabel(nil)
  end)
end

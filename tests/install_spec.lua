-- The release build, the install command (server and join) and the package store.
return function(t)
  local function hidden(fn)
    local screen = window.create(term.current(), 1, 1, 51, 19, false)
    local previous = term.redirect(screen)
    local results = table.pack(pcall(fn))
    term.redirect(previous)
    return table.unpack(results, 1, results.n)
  end

  local function build(out)
    local ok = hidden(function()
      assert(shell.run(fs.combine(t.repo, "tools/build.lua"), "v-test", out, t.repo))
    end)
    t.ok(ok, "the build failed")
  end

  local function install(...)
    local args = { ... }
    local ok, err = hidden(function()
      local script = assert(loadfile(fs.combine(t.repo, "install/install.lua"), "t", _ENV))
      script(table.unpack(args))
    end)
    return ok, err
  end

  t.it("the build writes every package, the index and the install script", function()
    local out = fs.combine(t.sandbox, "dist")
    build(out)
    local index = textutils.unserialise(t.read(fs.combine(out, "index.lua")))
    t.eq(index.version, "v-test")
    t.ok(index.packages.base and index.packages.server)
    t.ok(fs.exists(fs.combine(out, "install.lua")))
    local pkg = t.fresh_import()("pkg")
    for name, entry in pairs(index.packages) do
      local raw = t.read(fs.combine(out, name .. ".pkg"))
      t.eq(pkg.sum(raw), entry.sum, name .. " matches its index entry")
    end
  end)

  t.it("installing as the server puts base, server and a full store in place", function()
    local out, pc = fs.combine(t.sandbox, "dist"), fs.combine(t.sandbox, "pc")
    build(out)
    local ok, err = install("--server", "--from", out, "--prefix", pc, "--no-reboot")
    t.ok(ok, tostring(err))
    t.ok(fs.exists(fs.combine(pc, "startup.lua")))
    t.ok(fs.exists(fs.combine(pc, "blockos/services/server.lua")))
    local store = textutils.unserialise(t.read(fs.combine(pc, "var/blockos-repo/index.lua")))
    t.eq(store.version, "v-test")
    for name in pairs(store.packages) do
      t.ok(fs.exists(fs.combine(pc, "var/blockos-repo/" .. name .. ".pkg")), name)
    end
  end)

  t.it("a broken download is refused and nothing is installed", function()
    local out, pc = fs.combine(t.sandbox, "dist"), fs.combine(t.sandbox, "pc")
    build(out)
    t.write(fs.combine(out, "base.pkg"), t.read(fs.combine(out, "base.pkg")):sub(1, -20))
    local ok, err = install("--server", "--from", out, "--prefix", pc, "--no-reboot")
    t.ok(not ok)
    t.ok(tostring(err):find("did not download whole"), tostring(err))
    t.ok(not fs.exists(fs.combine(pc, "blockos")))
  end)

  t.it("joining installs base from the server's store", function()
    local out = fs.combine(t.sandbox, "dist")
    build(out)
    local import = t.fresh_import()
    local pkg_store = import("pkg_store")
    for _, name in ipairs({ "base", "server" }) do
      assert(pkg_store.put(t.read(fs.combine(out, name .. ".pkg")), "v-test"))
    end
    if periphemu and not peripheral.isPresent("top") then
      periphemu.create("top", "modem") -- the install needs a modem
    end
    local tasks = import("scheduler").new()
    rednet.host("blockos.domain", "install-test")
    local server = tasks.spawn("store", function()
      import("rpc").serve(import("pkg").PROTOCOL,
        pkg_store.handlers(function() return nil, "no" end), { spawn = tasks.spawn })
    end)
    local ok, err
    tasks.spawn("install", function()
      ok, err = install("--join", "--prefix", fs.combine(t.sandbox, "client"), "--no-reboot")
      tasks.stop(server)
    end)
    tasks.run()
    rednet.unhost("blockos.domain")
    t.ok(ok, tostring(err))
    local client = fs.combine(t.sandbox, "client")
    t.ok(fs.exists(fs.combine(client, "blockos/boot.lua")))
    t.ok(not fs.exists(fs.combine(client, "blockos/services/server.lua")), "only the base")
  end)

  t.it("the store imports a release, then only what changed, and refuses broken files", function()
    local out = fs.combine(t.sandbox, "dist")
    build(out)
    local pkg_store = t.fresh_import()("pkg_store")
    pkg_store.env.get = function(url)
      return t.read(fs.combine(out, url:match("([^/]+)$")))
    end
    local first = assert(pkg_store.import("file:///"))
    t.ok(#first.updated >= 2)
    t.eq(pkg_store.index().version, "v-test")
    local second = assert(pkg_store.import("file:///"))
    t.eq(#second.updated, 0, "nothing changed")
    local index = textutils.unserialise(t.read(fs.combine(out, "index.lua")))
    index.packages.base.sum = 1
    t.write(fs.combine(out, "index.lua"), textutils.serialise(index))
    local _, err = pkg_store.import("file:///")
    t.ok(err and err:find("did not download whole"), tostring(err))
  end)
end

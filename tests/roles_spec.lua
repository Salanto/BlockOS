-- Computer roles: what a computer is for, and installing and updating from the store.
return function(t)
  t.it("roles merge into the packages a computer should have", function()
    local dir = t.fresh_import()("directory").new()
    assert(dir.create("home", "ann", "secret"))
    assert(dir.join(5, "room-1"))
    assert(dir.role_set("storage-room", { "storage-server", "storage" }))
    assert(dir.role_set("terminal", { "storage" }))
    assert(dir.assign("room-1", { "storage-room", "terminal" }))
    local config = dir.config_of("room-1")
    t.eq(table.concat(config.packages, " "), "storage storage-server")
    t.ok(not dir.assign("room-1", { "nope" }), "only existing roles")
    assert(dir.role_del("terminal"))
    t.eq(table.concat(dir.config_of("room-1").roles, " "), "storage-room")
  end)

  -- A store index for packages built on the fly.
  local function package(name, version, depends, groups)
    return { manifest = { name = name, version = version, description = name,
      depends = depends or {}, groups = groups },
      files = { ["blockos/lib/" .. name:gsub("%-", "_") .. ".lua"] =
        "return '" .. version .. "'" } }
  end

  -- The updater against a fake server: a store of packages and the computer's roles.
  local function fake_server(import, packages, wanted)
    local pkg = import("pkg")
    local store = { packages = {} }
    local raws = {}
    for _, bundle in ipairs(packages) do
      local raw = pkg.encode(bundle)
      raws[bundle.manifest.name] = raw
      store.packages[bundle.manifest.name] = { version = bundle.manifest.version,
        depends = bundle.manifest.depends, sum = pkg.sum(raw) }
    end
    local updater = import("updater")
    updater.env.call = function(op, args)
      if op == "index" then
        return store
      end
      return raws[args.name] or nil, "no package " .. tostring(args.name)
    end
    local domain = import("domain")
    domain.config = function() return { roles = { "r" }, packages = wanted } end
    local groups_asked = {}
    domain.ensure_groups = function(groups)
      groups_asked = groups
      return true
    end
    return updater, function() return groups_asked end
  end

  t.it("a computer installs what its roles list, with dependencies, then updates", function()
    local import = t.fresh_import()
    local installer = import("installer")
    local base = assert(import("pkg").read_dir(fs.combine(t.repo, "packages/base")))
    base.manifest.version = "1"
    assert(installer.apply({ base }))

    local store = { base, package("storage", "1"),
      package("storage-server", "1", { storage = true }) }
    local updater = fake_server(import, store, { "storage-server" })
    local changes = assert(updater.run())
    t.eq(#changes, 2, "the role's package and its dependency")
    t.ok(installer.installed().storage and installer.installed()["storage-server"])
    t.eq(#assert(updater.run()), 0, "nothing more to do")

    store[2] = package("storage", "2")
    updater = fake_server(import, store, { "storage-server" })
    changes = assert(updater.run())
    t.eq(changes[1].name, "storage")
    t.eq(changes[1].from, "1")
    t.eq(installer.installed().storage.manifest.version, "2")
  end)

  t.it("a package the store does not have is reported, nothing is installed", function()
    local import = t.fresh_import()
    local updater = fake_server(import, { package("base", "1") }, { "missing-thing" })
    local _, err = updater.run()
    t.ok(err and err:find("no package missing%-thing"), tostring(err))
    t.eq(next(import("installer").installed()), nil)
  end)

  t.it("installed packages' declared groups are sent to the server", function()
    local import = t.fresh_import()
    local updater, asked = fake_server(import, {
      package("base", "1"),
      package("storage", "1", {}, { { name = "storage-admins" },
        { name = "storage-users", everyone = true } }),
    }, { "storage" })
    assert(updater.run())
    assert(updater.ensure_groups())
    t.eq(#asked(), 2)
    t.eq(asked()[2].name, "storage-users")
  end)
end

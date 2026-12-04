-- The package format, the installer, and a real boot of an installed tree.
return function(t)
  local function bundle(name, files, depends)
    return {
      manifest = { name = name, version = "1.0", description = name, depends = depends or {} },
      files = files,
    }
  end

  local function in_sandbox(path)
    return fs.combine(t.sandbox, path)
  end

  -- The base package as it is in the repository.
  local function repo_base(import)
    return assert(import("pkg").read_dir(fs.combine(t.repo, "packages/base")))
  end

  t.it("packages encode, decode and keep to their paths", function()
    local pkg = t.fresh_import()("pkg")
    local raw = pkg.encode(bundle("thing", { ["blockos/lib/thing.lua"] = "return {}" }))
    local decoded = assert(pkg.decode(raw))
    t.eq(decoded.manifest.name, "thing")
    t.ok(not pkg.decode("garbage"))
    local _, err = pkg.decode(pkg.encode(bundle("evil", { ["rom/x.lua"] = "" })))
    t.ok(err and err:find("may not write"), tostring(err))
    _, err = pkg.decode(pkg.encode(bundle("Bad Name", {})))
    t.ok(err and err:find("bad package name"), tostring(err))
    t.ok(not pkg.check(bundle("db", { ["blockos/packages.db"] = "" })), "packages.db is ours")
  end)

  t.it("the sum tells a whole download from a changed one", function()
    local pkg = t.fresh_import()("pkg")
    t.eq(pkg.sum("Wikipedia"), 0x11E60398, "Adler-32 of a known string")
    t.ok(pkg.sum("abc") ~= pkg.sum("abd"))
  end)

  t.it("every package in the repository reads and checks", function()
    local pkg = t.fresh_import()("pkg")
    local root = fs.combine(t.repo, "packages")
    for _, name in ipairs(fs.list(root)) do
      local found, err = pkg.read_dir(fs.combine(root, name))
      t.ok(found, name .. ": " .. tostring(err))
      t.eq(found.manifest.name, name)
    end
  end)

  t.it("an install puts the tree, the loader and the package list in place", function()
    local import = t.fresh_import()
    local installer = import("installer")
    local result = assert(installer.apply({ repo_base(import) }))
    t.eq(result.installed[1], "base")
    t.ok(fs.exists(in_sandbox("blockos/boot.lua")))
    t.ok(fs.exists(in_sandbox("startup.lua")), "the loader is written outside the tree")
    t.ok(installer.installed().base, "listed in packages.db")
    t.ok(not fs.exists(in_sandbox("blockos.new")))
    t.ok(not fs.exists(in_sandbox("blockos.old")), "no old copy is kept")
    t.ok(not fs.exists(in_sandbox("etc/blockos/swap")))
  end)

  t.it("an upgrade keeps other packages and drops files that went away", function()
    local import = t.fresh_import()
    local installer = import("installer")
    assert(installer.apply({
      bundle("app", { ["blockos/lib/app.lua"] = "return 1", ["blockos/lib/old.lua"] = "" }),
      bundle("other", { ["blockos/lib/other.lua"] = "return 2" }),
    }))
    assert(installer.apply({ bundle("app", { ["blockos/lib/app.lua"] = "return 3" }) }))
    t.eq(t.read(in_sandbox("blockos/lib/app.lua")), "return 3")
    t.eq(t.read(in_sandbox("blockos/lib/other.lua")), "return 2", "kept from the old tree")
    t.ok(not fs.exists(in_sandbox("blockos/lib/old.lua")), "a file the new version dropped")
  end)

  t.it("nothing changes when a file does not compile or a dependency is missing", function()
    local import = t.fresh_import()
    local installer = import("installer")
    assert(installer.apply({ bundle("app", { ["blockos/lib/app.lua"] = "return 1" }) }))
    local _, err = installer.apply({ bundle("app", { ["blockos/lib/app.lua"] = "return (" }) })
    t.ok(err and err:find("does not compile"), tostring(err))
    _, err = installer.apply({ bundle("needy", {}, { missing = true }) })
    t.ok(err and err:find("needs missing"), tostring(err))
    t.eq(t.read(in_sandbox("blockos/lib/app.lua")), "return 1")
    t.ok(not fs.exists(in_sandbox("blockos.new")))
  end)

  t.it("packages can be removed, the base cannot", function()
    local import = t.fresh_import()
    local installer = import("installer")
    assert(installer.apply({ repo_base(import),
      bundle("app", { ["blockos/lib/app.lua"] = "return 1" }) }))
    assert(installer.apply({}, { remove = { "app" } }))
    t.ok(not fs.exists(in_sandbox("blockos/lib/app.lua")))
    t.ok(installer.installed().base)
    local _, err = installer.apply({}, { remove = { "base" } })
    t.ok(err and err:find("cannot be removed"), tostring(err))
  end)

  t.it("an install refuses when the disk is too small", function()
    local import = t.fresh_import()
    local installer = import("installer")
    local spare = installer.SPARE_BYTES
    installer.SPARE_BYTES = fs.getFreeSpace("/") + 1
    local _, err = installer.apply({ bundle("app", { ["blockos/lib/app.lua"] = "" }) })
    installer.SPARE_BYTES = spare
    t.ok(err and err:find("not enough disk space"), tostring(err))
    t.ok(not fs.exists(in_sandbox("blockos")))
  end)

  t.it("an installed tree boots and starts its services", function()
    local import = t.fresh_import()
    assert(import("installer").apply({ repo_base(import) }))
    t.write(in_sandbox("blockos/services/probe.lua"), table.concat({
      "return { run = function()",
      "  local handle = fs.open('" .. in_sandbox("probe-ran") .. "', 'w')",
      "  handle.write(blockos and 'blockos' or 'no blockos')",
      "  handle.close()",
      "end }",
    }, "\n"))
    local boot = assert(loadfile(in_sandbox("blockos/boot.lua"), "t", _ENV))
    local screen = window.create(term.current(), 1, 1, 51, 19, false)
    local previous = term.redirect(screen) -- the session's shell draws there
    parallel.waitForAny(function() boot(in_sandbox("blockos")) end, function() sleep(0.5) end)
    term.redirect(previous)
    t.eq(t.read(in_sandbox("probe-ran")), "blockos", "the service ran with blockos set up")
    local text = t.read(in_sandbox("var/log/blockos.log")) or ""
    t.ok(text:find("supervisor: booting", 1, true), text)
  end)
end

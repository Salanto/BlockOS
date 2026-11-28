-- The package server: storage across drives, access rules, and installing from it.
return function(t)
  local ME = os.getComputerID()

  local function encode(import, name, version, files, extra)
    local pkg = import("pkg")
    local manifest = { name = name, version = version }
    for key, value in pairs(extra or {}) do
      manifest[key] = value
    end
    files = files or { ["blockos/lib/" .. name .. ".lua"] = "return {}" }
    return pkg.encode({ manifest = manifest, files = files })
  end

  -- Two directories stand in for two disk drives.
  local function new_repo()
    local import = t.fresh_import()
    local repo = import("repo")
    local drives = { t.sandbox .. "/drive1", t.sandbox .. "/drive2" }
    for _, drive in ipairs(drives) do
      fs.makeDir(drive)
    end
    repo.set_roots(drives)
    local rpc = import("rpc")
    rpc.set_user_validator(function(token)
      local users = {
        admin = { name = "admin", groups = { "domain-users", "domain-admins" } },
        engineer = { name = "eng", groups = { "domain-users", "engineers" } },
        guest = { name = "guest", groups = { "domain-users" } },
      }
      return users[token]
    end)
    return import, repo, rpc
  end

  t.it("stores packages on drives and finds them again", function()
    local import, repo = new_repo()
    t.ok(repo.store(encode(import, "alpha", "1.0.0")))
    t.ok(repo.store(encode(import, "beta", "1.0.0")))
    local stored = repo.scan()
    t.ok(stored.alpha and stored.beta)
    t.ok(repo.read("alpha"), "package bytes missing")
    t.ok(repo.store(encode(import, "alpha", "1.1.0")), "replacing a package")
    t.eq(repo.scan().alpha.version, "1.1.0")
    t.ok(not repo.store("not a package"))
  end)

  t.it("a missing drive only hides its own packages", function()
    local import, repo = new_repo()
    repo.store(encode(import, "alpha", "1.0.0"))
    local where = repo.scan().alpha.root
    fs.delete(where)
    t.eq(repo.scan().alpha, nil)
    t.ok(repo.store(encode(import, "beta", "1.0.0")), "the other drive still works")
  end)

  t.it("restricted packages are hidden and refused without the group", function()
    local import, repo = new_repo()
    repo.store(encode(import, "public-tool", "1.0.0"))
    repo.store(encode(import, "secret-tool", "1.0.0"))
    repo.set_rule("secret-tool", { "engineers" })
    local handlers = repo.handlers()

    t.ok(handlers.index({}).packages["public-tool"])
    t.eq(handlers.index({}).packages["secret-tool"], nil, "hidden from anonymous callers")
    t.eq(handlers.index({ token = "guest" }).packages["secret-tool"], nil)
    t.ok(handlers.index({ token = "engineer" }).packages["secret-tool"])

    t.ok(handlers.fetch({}, { name = "public-tool" }))
    local _, err = handlers.fetch({}, { name = "secret-tool" })
    t.eq(err, "login required")
    _, err = handlers.fetch({ token = "guest" }, { name = "secret-tool" })
    t.eq(err, "permission denied")
    t.ok(handlers.fetch({ token = "engineer" }, { name = "secret-tool" }))
  end)

  t.it("publishing needs a domain admin and a valid package", function()
    local import, repo = new_repo()
    local handlers = repo.handlers()
    local raw = encode(import, "tool", "2.0.0")
    t.ok(not handlers.publish({ token = "guest" }, { raw = raw }))
    t.ok(not handlers.publish({ token = "admin" }, { raw = "garbage" }))
    local result = handlers.publish({ token = "admin" }, { raw = raw })
    t.eq(result.name, "tool")
    t.ok(repo.scan().tool)
  end)

  -- One drive and a stand-in for the computer's own disk, with a storage preference.
  local function new_storage_repo(choice)
    local import, repo = new_repo()
    local disk = t.sandbox .. "/drive1"
    local computer = t.sandbox .. "/computer"
    fs.makeDir(computer)
    repo.set_roots({ disk }, computer)
    import("config").set(repo.STORAGE_SETTING, choice)
    return import, repo, disk, computer
  end

  local function with_storage(choice, body)
    local import, repo, disk, computer = new_storage_repo(choice)
    local ok, err = pcall(body, import, repo, disk, computer)
    settings.unset(repo.STORAGE_SETTING)
    if not ok then
      error(err, 0)
    end
  end

  t.it("fills the computer first by default", function()
    with_storage(nil, function(import, repo, _, computer)
      repo.store(encode(import, "alpha", "1.0.0"))
      t.eq(repo.scan().alpha.root, computer)
      t.eq(repo.storage_problem(), nil, "no warning without a disk preference")
      t.eq(repo.offload(), 0, "nothing moves without a disk preference")
    end)
  end)

  t.it("with disks preferred, packages go to disks and move off the computer", function()
    with_storage("computer", function(import, repo, disk)
      repo.store(encode(import, "alpha", "1.0.0"))
      repo.store(encode(import, "beta", "1.0.0"))
      settings.set(repo.STORAGE_SETTING, "disks")
      local moved, problem = repo.check_storage()
      t.eq(moved, 2)
      t.eq(problem, nil)
      t.eq(repo.scan().alpha.root, disk)
      t.eq(repo.scan().beta.root, disk)
      t.ok(repo.read("alpha"), "moved package still readable")
      repo.store(encode(import, "gamma", "1.0.0"))
      t.eq(repo.scan().gamma.root, disk, "new packages go straight to disk")
    end)
  end)

  t.it("warns while disks are full and offloads once one has room", function()
    with_storage("disks", function(import, repo, disk, computer)
      local disk_free = 0
      repo.env.free = function(root)
        return root == disk and disk_free or 1000000
      end
      repo.store(encode(import, "alpha", "1.0.0"))
      t.eq(repo.scan().alpha.root, computer, "kept on the computer when disks are full")
      local moved, problem = repo.check_storage()
      t.eq(moved, 0)
      t.ok(problem and problem:find("full"), "expected a disks-full warning")

      disk_free = 1000000 -- a floppy with room was added
      moved, problem = repo.check_storage()
      t.eq(moved, 1)
      t.eq(problem, nil)
      t.eq(repo.scan().alpha.root, disk)
      t.ok(not fs.exists(computer .. "/blockos-repo/alpha.pkg"), "computer copy removed")
    end)
  end)

  t.it("warns when disks are preferred but no disk is there", function()
    with_storage("disks", function(import, repo, disk, computer)
      fs.delete(disk)
      repo.store(encode(import, "alpha", "1.0.0"))
      t.eq(repo.scan().alpha.root, computer)
      local _, problem = repo.check_storage()
      t.ok(problem and problem:find("no floppy"), "expected a no-disk warning")
    end)
  end)

  t.it("an interrupted move leaves no duplicate behind", function()
    with_storage("disks", function(import, repo, disk, computer)
      repo.store(encode(import, "alpha", "1.0.0"))
      t.eq(repo.scan().alpha.root, disk)
      fs.makeDir(computer .. "/blockos-repo")
      fs.copy(disk .. "/blockos-repo/alpha.pkg", computer .. "/blockos-repo/alpha.pkg")
      fs.copy(disk .. "/blockos-repo/alpha.meta", computer .. "/blockos-repo/alpha.meta")
      t.eq(repo.offload(), 0)
      t.ok(not fs.exists(computer .. "/blockos-repo/alpha.pkg"), "duplicate removed")
      t.ok(repo.read("alpha"))
    end)
  end)

  t.it("disk labels list the packages and fit in 32 characters", function()
    local _, repo = new_repo()
    t.eq(repo.label_for({ "net", "core" }), "PKG-core, net")
    t.eq(repo.label_for({}), "PKG-empty")
    local many = repo.label_for({ "core", "net", "logistics-node", "mail-server", "domain" })
    t.ok(#many <= repo.LABEL_MAX, "label too long: " .. many)
    t.ok(many:find("%+%d+$"), "expected a +N count: " .. many)
    t.ok(#repo.label_for({ string.rep("x", 40) }) <= repo.LABEL_MAX)
  end)

  -- Two real-looking drives (peripheral names, labels) through diskstore's hooks.
  local MOUNTS = { drive_0 = "sandbox-pkgdisk1", drive_1 = "sandbox-pkgdisk2" }

  local function with_fake_drives(labels, body)
    local import = t.fresh_import()
    for _, mount in pairs(MOUNTS) do
      fs.makeDir("/" .. mount)
    end
    local diskstore = import("diskstore")
    diskstore.env.peripheral = t.fake_peripherals({
      drive_0 = { types = { "drive" }, methods = {} },
      drive_1 = { types = { "drive" }, methods = {} },
    })
    diskstore.env.disk = {
      hasData = function(name) return MOUNTS[name] ~= nil end,
      getMountPath = function(name) return MOUNTS[name] end,
      getLabel = function(name) return labels[name] end,
      setLabel = function(name, label) labels[name] = label end,
    }
    local repo = import("repo")
    import("config").set(repo.STORAGE_SETTING, "disks")
    local ok, err = pcall(body, import, repo)
    settings.unset(repo.STORAGE_SETTING)
    for _, mount in pairs(MOUNTS) do
      fs.delete("/" .. mount)
    end
    if not ok then
      error(err, 0)
    end
  end

  t.it("claims blank disks, labels them with their packages, leaves other disks alone", function()
    local labels = { drive_1 = "My floppy" }
    with_fake_drives(labels, function(import, repo)
      t.eq(#repo.disks(), 0, "a blank disk is not used before it is claimed")
      t.eq(repo.claim_disks(), 1)
      t.eq(labels.drive_0, "PKG-empty")
      t.eq(labels.drive_1, "My floppy", "a disk with a player's label is never claimed")
      local disks = repo.disks()
      t.eq(#disks, 1)
      t.eq(disks[1].drive, "drive_0")
      repo.store(encode(import, "beta", "1.0.0"))
      repo.store(encode(import, "alpha", "1.0.0"))
      t.eq(repo.scan().alpha.root, "/sandbox-pkgdisk1")
      t.eq(repo.label_disks(), 1)
      t.eq(labels.drive_0, "PKG-alpha, beta")
      t.eq(repo.label_disks(), 0, "unchanged labels are not written again")
      t.eq(repo.claim_disks(), 0, "claimed disks are not claimed again")
    end)
  end)

  t.it("keeps disks labelled by older versions and never claims a disk with files", function()
    local labels = { drive_0 = "pkgs: alpha" }
    with_fake_drives(labels, function(import, repo)
      local file = fs.open("/sandbox-pkgdisk2/notes.txt", "w")
      file.write("mine")
      file.close()
      t.eq(repo.claim_disks(), 0, "the old package disk and the disk with files stay")
      t.eq(labels.drive_1, nil)
      t.eq(#repo.disks(), 1)
      repo.store(encode(import, "alpha", "1.0.0"))
      t.eq(repo.scan().alpha.root, "/sandbox-pkgdisk1")
      repo.label_disks()
      t.eq(labels.drive_0, "PKG-alpha", "old labels get the new prefix")
      t.ok(fs.exists("/sandbox-pkgdisk2/notes.txt"))
    end)
  end)

  t.it("moves and removes packages", function()
    local import, repo = new_repo()
    repo.store(encode(import, "alpha", "1.0.0"))
    local other = repo.scan().alpha.root == t.sandbox .. "/drive1" and t.sandbox .. "/drive2"
      or t.sandbox .. "/drive1"
    t.ok(repo.move("alpha", other))
    t.eq(repo.scan().alpha.root, other)
    t.ok(repo.read("alpha"), "readable after the move")
    repo.set_rule("alpha", { "engineers" })
    t.ok(repo.remove("alpha"))
    t.eq(repo.scan().alpha, nil)
    t.eq(repo.rules().alpha, nil, "its access rule goes too")
    t.ok(not repo.remove("alpha"))
    t.ok(not repo.move("nothing", other))
  end)

  t.it("manage operations are open without a domain and need a domain admin in one", function()
    local import, repo = new_repo()
    repo.store(encode(import, "alpha", "1.0.0"))
    local handlers = repo.handlers()

    repo.env.is_joined = function() return false end
    t.ok(handlers.rule_set({}, { name = "alpha", groups = { "engineers" } }), "standalone: open")
    t.eq(repo.rules().alpha.groups[1], "engineers")

    repo.env.is_joined = function() return true end
    local _, err = handlers.rule_set({}, { name = "alpha" })
    t.eq(err, "login required")
    _, err = handlers.remove({ token = "guest" }, { name = "alpha" })
    t.eq(err, "permission denied")
    t.ok(handlers.rule_set({ token = "admin" }, { name = "alpha" }), "domain admin")
    t.eq(repo.rules().alpha, nil)
    t.ok(handlers.rule_set({ local_admin = true }, { name = "alpha", groups = { "x" } }),
      "the server's own local admin")
    t.ok(not handlers.storage_set({ token = "admin" }, { storage = "cloud" }))
  end)

  t.it("the overview names places, and moves go by place name", function()
    with_storage("computer", function(import, repo, disk)
      repo.env.is_joined = function() return false end
      repo.env.capacity = function() return 125000 end
      repo.store(encode(import, "alpha", "1.0.0"))
      local handlers = repo.handlers()
      local overview = handlers.overview({})
      t.eq(overview.places[1].capacity, 125000, "capacity for the disk meters")
      t.eq(overview.storage, "computer")
      t.eq(overview.packages[1].place, "computer")
      t.eq(#overview.places, 2)
      t.ok(overview.places[1].is_computer)
      t.eq(overview.places[1].packages[1], "alpha")

      local disk_place = fs.getName(disk)
      t.ok(handlers.move({}, { name = "alpha", place = disk_place }))
      t.eq(handlers.overview({}).packages[1].place, disk_place)
      t.ok(not handlers.move({}, { name = "alpha", place = "nowhere" }))

      t.ok(handlers.storage_set({}, { storage = "disks" }))
      t.eq(handlers.overview({}).storage, "disks")
      t.ok(handlers.remove({}, { name = "alpha" }))
      t.eq(#handlers.overview({}).packages, 0)
    end)
  end)

  t.it("with no server found, a domain never falls back to GitHub by itself", function()
    local import = t.fresh_import()
    local pkg_remote = import("pkg_remote")
    pkg_remote.find_server = function() return nil, "no package server found" end
    local domain = import("domain")

    domain.is_joined = function() return false end
    local source = pkg_remote.default_source()
    t.ok(source and source.describe():find("GitHub"), "standalone: GitHub")

    domain.is_joined = function() return true end
    local none, err = pkg_remote.default_source()
    t.eq(none, nil)
    t.ok(err:find("%-%-github"), "says how to ask for GitHub: " .. tostring(err))

    pkg_remote.find_server = function() return 42, "server" end
    source = pkg_remote.default_source()
    t.ok(source and source.describe():find("server"), "the server when there is one")
  end)

  t.it("pkg installs from the server over rpc", function()
    local import, repo, rpc = new_repo()
    local core_files = { ["blockos/boot.lua"] = "-- boot", ["blockos/kernel/x.lua"] = "return 1" }
    repo.store(encode(import, "core", "1.0.0", core_files))
    repo.store(encode(import, "tool", "1.0.0", nil, { optional = true }))
    local pkg = import("pkg")
    local source = import("pkg_remote").source(ME, "test server")

    rpc.set_transport(rpc.loopback_transport())
    parallel.waitForAny(
      function() rpc.serve("blockos.pkg", repo.handlers()) end,
      function()
        local index = assert(source.index())
        local names = assert(pkg.select(index, { "tool" }))
        local fetched, packages = pkg.fetch(source, nil, names)
        t.ok(fetched, packages)
        t.ok(pkg.apply(packages))
      end
    )
    t.ok(pkg.installed().tool, "tool not installed")
    t.eq(pkg.installed_version(), "1.0.0")
  end)
end

-- The loader (/startup.lua): finishing an install cut short, and waiting longer after
-- each crash in a row.
return function(t)
  local function loader()
    local path = fs.combine(t.repo, "packages/base/files/startup.lua")
    return assert(loadfile(path, "t", _ENV))("--test", t.sandbox)
  end

  local function mark(dir, text)
    t.write(fs.combine(t.sandbox, dir .. "/boot.lua"), text)
  end

  local function boot_of(dir)
    return t.read(fs.combine(t.sandbox, dir .. "/boot.lua"))
  end

  local function state(text)
    t.write(fs.combine(t.sandbox, "etc/blockos/swap"), text)
  end

  local function exists(path)
    return fs.exists(fs.combine(t.sandbox, path))
  end

  t.it("a swap cut short before anything moved is finished", function()
    mark("blockos", "old")
    mark("blockos.new", "new")
    state("swap")
    loader().finish_swap()
    t.eq(boot_of("blockos"), "new")
    t.ok(not exists("blockos.new"), "the staging tree is gone")
    t.ok(not exists("blockos.old"), "no old copy is kept")
    t.ok(not exists("etc/blockos/swap"), "the state is cleared")
  end)

  t.it("a swap cut short after the old tree moved away is finished", function()
    mark("blockos.old", "old")
    mark("blockos.new", "new")
    state("swap")
    loader().finish_swap()
    t.eq(boot_of("blockos"), "new")
    t.ok(not exists("blockos.old"))
  end)

  t.it("a swap cut short after the new tree moved in only tidies up", function()
    mark("blockos", "new")
    mark("blockos.old", "old")
    state("swap")
    loader().finish_swap()
    t.eq(boot_of("blockos"), "new")
    t.ok(not exists("blockos.old"))
    t.ok(not exists("etc/blockos/swap"))
  end)

  t.it("an install that never got to the swap is dropped", function()
    mark("blockos", "current")
    mark("blockos.new", "half")
    loader().finish_swap()
    t.eq(boot_of("blockos"), "current")
    t.ok(not exists("blockos.new"))
  end)

  t.it("crashes in a row wait longer each time, up to five minutes", function()
    local steps = loader()
    local now = 1000000
    t.eq(steps.record_crash(now), 5)
    t.eq(steps.record_crash(now + 1000), 10)
    t.eq(steps.record_crash(now + 2000), 20)
    for _ = 1, 10 do
      steps.record_crash(now + 3000)
    end
    t.eq(steps.record_crash(now + 4000), 300, "capped")
  end)

  t.it("a crash long after the last one starts counting again", function()
    local steps = loader()
    steps.record_crash(1000000)
    steps.record_crash(1001000)
    t.eq(steps.record_crash(1001000 + 11 * 60 * 1000), 5)
  end)
end

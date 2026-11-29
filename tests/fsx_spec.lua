-- Atomic file writes and recovery.
return function(t)
  t.it("fsx.write then fsx.read round-trips", function()
    local fsx = t.fresh_import()("fsx")
    local path = t.sandbox .. "/a/b.txt"
    fsx.write(path, "hello")
    t.eq(fsx.read(path), "hello")
    t.ok(not fs.exists(path .. ".tmp"), "temp file left behind")
  end)

  t.it("fsx.read recovers from a crash between delete and move", function()
    local fsx = t.fresh_import()("fsx")
    local path = t.sandbox .. "/state"
    t.write(path .. ".tmp", "new contents")
    t.eq(fsx.read(path), "new contents")
  end)

  t.it("fsx.read prefers the real file over a half-written temp file", function()
    local fsx = t.fresh_import()("fsx")
    local path = t.sandbox .. "/state"
    t.write(path, "complete")
    t.write(path .. ".tmp", "partial")
    t.eq(fsx.read(path), "complete")
  end)

  t.it("fsx.read_table returns nil for corrupt data", function()
    local fsx = t.fresh_import()("fsx")
    local path = t.sandbox .. "/table"
    t.write(path, "{ this is not lua")
    t.eq(fsx.read_table(path), nil)
  end)

  t.it("fsx.walk lists nested files", function()
    local fsx = t.fresh_import()("fsx")
    t.write(t.sandbox .. "/w/x.lua", "1")
    t.write(t.sandbox .. "/w/sub/y.lua", "22")
    local files = fsx.walk(t.sandbox .. "/w")
    t.eq(#files, 2)
    t.eq(files[1], "sub/y.lua")
    t.eq(files[2], "x.lua")
    t.eq(fsx.tree_size(t.sandbox .. "/w"), 3)
  end)

  t.it("interrupted writes are finished or cleaned up", function()
    local fsx = t.fresh_import()("fsx")
    local dir = t.sandbox .. "/etc"
    t.write(dir .. "/complete", "real")
    t.write(dir .. "/complete.tmp", "leftover")
    t.write(dir .. "/moved.tmp", "newest copy")
    t.eq(fsx.finish_interrupted_writes(dir), 2)
    t.eq(t.read(dir .. "/complete"), "real")
    t.ok(not fs.exists(dir .. "/complete.tmp"), "leftover temp file kept")
    t.eq(t.read(dir .. "/moved"), "newest copy")
  end)

  t.it("a transaction writes and deletes across folders all at once", function()
    local fsx = t.fresh_import()("fsx")
    local journal = t.sandbox .. "/tx.journal"
    t.write(t.sandbox .. "/disk1/box", "old")
    local transaction = fsx.transaction(journal)
    transaction.write(t.sandbox .. "/disk2/box", "new")
    transaction.write(t.sandbox .. "/disk2/box.meta", "meta")
    transaction.delete(t.sandbox .. "/disk1/box")
    t.eq(transaction.commit(), true)
    t.eq(t.read(t.sandbox .. "/disk2/box"), "new")
    t.eq(t.read(t.sandbox .. "/disk2/box.meta"), "meta")
    t.ok(not fs.exists(t.sandbox .. "/disk1/box"), "the old copy is gone")
    t.ok(not fs.exists(t.sandbox .. "/disk2/box" .. fsx.STAGED), "nothing staged is left")
    t.ok(not fs.exists(journal), "the journal is gone")
  end)

  t.it("a transaction cut off before its commit changes nothing", function()
    local fsx = t.fresh_import()("fsx")
    local journal = t.sandbox .. "/tx.journal"
    local old, new = t.sandbox .. "/disk1/box", t.sandbox .. "/disk2/box"
    t.write(old, "old")
    t.write(new .. fsx.STAGED, "half writ")
    fsx.write_table(journal, { state = "prepare", writes = { new }, deletes = { old } })
    t.ok(fsx.recover(journal))
    t.eq(t.read(old), "old")
    t.ok(not fs.exists(new) and not fs.exists(new .. fsx.STAGED), "the staged copy is removed")
    t.ok(not fs.exists(journal))
    t.ok(not fsx.recover(journal), "nothing left to settle")
  end)

  t.it("a transaction cut off after its commit is finished", function()
    local fsx = t.fresh_import()("fsx")
    local journal = t.sandbox .. "/tx.journal"
    local old, new = t.sandbox .. "/disk1/box", t.sandbox .. "/disk2/box"
    local other = t.sandbox .. "/disk2/other"
    t.write(old, "old")
    t.write(new .. fsx.STAGED, "new")
    t.write(other, "already moved") -- its staged copy was moved in before the crash
    fsx.write_table(journal, { state = "commit", writes = { other, new }, deletes = { old } })
    t.ok(fsx.recover(journal))
    t.eq(t.read(new), "new")
    t.eq(t.read(other), "already moved", "steps already done are not undone")
    t.ok(not fs.exists(old), "the old copy is deleted")
    t.ok(not fs.exists(journal))
  end)
end

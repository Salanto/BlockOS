-- The system log.
return function(t)
  t.it("lines name their level and source", function()
    local import = t.fresh_import()
    local log = import("log")
    log.for_source("thing").warn("%d left", 3)
    local text = t.read(import("paths").log())
    t.ok(text:find("%[WARN%] thing: 3 left"), text)
  end)

  t.it("the log is rotated once it grows past its size", function()
    local import = t.fresh_import()
    local log = import("log")
    settings.set("blockos.log.max_size", 200)
    local ok, err = pcall(function()
      for index = 1, 20 do
        log.write("INFO", "test", "line %d of the log, long enough to add up", index)
      end
    end)
    settings.unset("blockos.log.max_size")
    assert(ok, err)
    local path = import("paths").log()
    t.ok(fs.exists(path .. ".1"), "one old copy")
    t.ok(fs.getSize(path) <= 200 + 100, "the current log stays small")
  end)

  t.it("a bad format never raises", function()
    local log = t.fresh_import()("log")
    log.write("INFO", "test", "%d", "not a number")
  end)
end

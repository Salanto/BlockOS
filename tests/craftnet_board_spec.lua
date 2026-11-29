-- The CraftNet board (orders and machines on a monitor) and BAK- copies of the books.
return function(t)
  local function read_lines(screen)
    local lines = {}
    local _, height = screen.getSize()
    for y = 1, height do
      lines[#lines + 1] = screen.getLine(y)
    end
    return table.concat(lines, "\n")
  end

  local DATA = {
    orders = {
      { id = 40, item = "minecraft:piston", label = "Piston", count = 16, made = 4,
        state = "open" },
      { id = 52, item = "minecraft:glass", label = "Glass", count = 64, refill = true,
        state = "blocked", reason = "waiting for ingredients" },
      { id = 30, item = "minecraft:torch", label = "Torch", count = 8, made = 8, state = "done" },
    },
    capabilities = { craftable = 12, nodes = {
      { name = "craft-a", online = true, recipes = 3, units = {
        ["smelt-1"] = { slots = 8, busy = 6, kind = "@smelt", cell = true },
        ["@mixers"] = { slots = 3, busy = 0 } } },
      { name = "craft-b", online = false, recipes = 1, units = {
        bench = { slots = 1, busy = 0, block = "computercraft:turtle_advanced" } } },
    } },
  }

  t.it("the board lists open orders and every machine with busy/slots", function()
    local import = t.fresh_import()
    local screen = window.create(term.current(), 1, 1, 51, 19, false)
    local board = import("logistics_craftnet_board").new(screen)
    board.set_data(DATA)
    t.ok(board.frame())
    local text = read_lines(screen)
    t.ok(text:find("12 items can be made", 1, true), text)
    t.ok(text:find("#40 Piston 4/16", 1, true), "an order with its progress")
    t.ok(text:find("waiting for ingredients", 1, true), "and why one waits")
    t.ok(not text:find("Torch", 1, true), "done orders are not shown")
    t.ok(text:find("smelt-1", 1, true))
    t.ok(text:find("6/8", 1, true), "busy of slots")
    t.ok(text:find("0/1 off", 1, true), "an offline node's machines say so")
    t.ok(board.frame(), "frames keep drawing (busy machines move)")
    board.close()
  end)

  t.it("the board draws on a small monitor and without data", function()
    local import = t.fresh_import()
    local screen = window.create(term.current(), 1, 1, 18, 5, false)
    local board = import("logistics_craftnet_board").new(screen)
    t.ok(board.frame(), "no data yet")
    board.set_data(DATA)
    t.ok(board.frame(), "too small for tiles: orders only")
  end)

  t.it("BAK- copies: written to every folder, the newest restored when missing", function()
    local import = t.fresh_import()
    local fsx = import("fsx")
    local backup = import("craftnet_backup")
    local root = "/sandbox/backup-test"
    fs.delete(root)
    local book = root .. "/home/craftnet-book"
    fsx.write_table(book, { next_id = 7 })
    local folders = { root .. "/disk1/blockos-backup", root .. "/disk2/blockos-backup" }
    t.eq(backup.save({ ["craftnet-book"] = book }, folders), 2)
    t.eq(fsx.read_table(folders[2] .. "/craftnet-book").next_id, 7)
    fsx.write_table(folders[1] .. "/craftnet-book", { next_id = 9 })
    fsx.write_table(folders[1] .. "/written", { at = os.epoch("utc") + 1000 })
    fs.delete(book)
    local restored = backup.restore({ ["craftnet-book"] = book }, folders)
    t.eq(restored[1], "craftnet-book")
    t.eq(fsx.read_table(book).next_id, 9, "from the newest copy")
    fsx.write_table(book, { next_id = 11 })
    t.eq(#backup.restore({ ["craftnet-book"] = book }, folders), 0,
      "a file that is there is never replaced")
    t.eq(fsx.read_table(book).next_id, 11)
    fs.delete(root)
  end)
end

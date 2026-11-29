-- Machine pictures: every set from every machine-icons package, the lookups and frames.
return function(t)
  -- Every set in the repository, as if all machine-icons packages were installed.
  local function all_sets(import)
    local machine_icons = import("machine_icons")
    local sets, packages = {}, {}
    for _, name in ipairs(fs.list(fs.combine(t.repo, "packages"))) do
      if name == "machine-icons" or name:find("^machine%-icons%-") then
        packages[#packages + 1] = name
        local root = fs.combine(t.repo, "packages/" .. name .. "/files/blockos")
        for set_name, set in pairs(machine_icons.load_sets(root, import)) do
          sets[set_name] = set
        end
      end
    end
    return sets, packages
  end

  local function check_picture(pixels, rows, want, label, palette)
    t.eq(#rows, want, label .. " has " .. want .. " rows")
    for _, row in ipairs(rows) do
      t.eq(#row, want, label .. " rows are " .. want .. " dots")
      for i = 1, #row do
        local letter = row:sub(i, i)
        if letter ~= "." and not palette[letter] then
          t.ok(false, label .. " uses an unknown letter " .. letter)
        end
      end
    end
    -- A cell shows two colours at most: a third would come out broken in-game.
    t.ok(pixels.colours_per_cell(rows) <= 2, label .. " needs more than 2 colours a cell")
  end

  t.it("every set's pictures fit CC's cells, in both sizes", function()
    local import = t.fresh_import()
    local pixels = import("pixels")
    local machine_icons = import("machine_icons")
    local sets, packages = all_sets(import)
    t.ok(#packages >= 2, "the library and at least one mod's set")
    t.ok(sets.vanilla, "the vanilla set comes with the library")
    local palette = machine_icons.palette({ repainted = true })
    local count = 0
    for set_name, set in pairs(sets) do
      for kind, picture in pairs(set.kinds) do
        count = count + 1
        local label = set_name .. "/" .. kind
        t.ok(type(picture.title) == "string", label .. " has a title")
        for size, want in pairs(machine_icons.SIZES) do
          t.ok(picture[size], label .. " has a " .. size .. " picture")
          check_picture(pixels, picture[size].idle, want, label .. " " .. size .. " idle", palette)
          t.ok(#picture[size].busy >= 2, label .. " " .. size .. " moves")
          for i, frame in ipairs(picture[size].busy) do
            check_picture(pixels, frame, want, label .. " " .. size .. " frame " .. i, palette)
          end
        end
      end
    end
    t.ok(count >= 80, "about every machine of the pack: " .. count)
  end)

  t.it("finds pictures by name, cell kind and block", function()
    local import = t.fresh_import()
    local machine_icons = import("machine_icons")
    local sets = all_sets(import)
    local _, name = machine_icons.find(sets, "thermal/press")
    t.eq(name, "thermal/press")
    _, name = machine_icons.find(sets, "press")
    t.eq(name, "create/press", "a bare name prefers Create over the other mods")
    _, name = machine_icons.find(sets, "@smelt")
    t.eq(name, "vanilla/smelt", "a cell kind with its @")
    t.eq(machine_icons.find(sets, "nope"), nil)
    t.eq(machine_icons.find(sets, "nope/press"), nil)
    _, name = machine_icons.for_block(sets, "thermal:machine_pulverizer")
    t.eq(name, "thermal/pulverizer")
    _, name = machine_icons.for_block(sets, "exnihilosequentia:spruce_sieve")
    t.eq(name, "exnihilo/sieve", "any wood")
    _, name = machine_icons.for_block(sets, "botania:apothecary_forest")
    t.eq(name, "botania/apothecary")
    t.eq(machine_icons.for_block(sets, "minecraft:chest"), nil)
    _, name = machine_icons.pick(sets, { icon = "ie/crusher", kind = "crush" })
    t.eq(name, "ie/crusher", "the machine's own icon first")
    _, name = machine_icons.pick(sets, { kind = "@crush", block = "cyclic:crusher" })
    t.eq(name, "create/crush", "then its cell kind")
    _, name = machine_icons.pick(sets, { kind = "@grind", block = "cyclic:crusher" })
    t.eq(name, "cyclic/crusher", "then its block")
    _, name = machine_icons.pick(sets, { kind = "@grind" })
    t.eq(name, "vanilla/gear", "else the gear")
    local only_vanilla = { vanilla = sets.vanilla }
    _, name = machine_icons.pick(only_vanilla, { block = "thermal:machine_pulverizer" })
    t.eq(name, "vanilla/gear", "a set that is not installed is not needed")
  end)

  t.it("busy machines move, stalled ones stop, the rest stand still", function()
    local import = t.fresh_import()
    local machine_icons = import("machine_icons")
    local picture = {
      small = { idle = { "idle" }, busy = { { "a" }, { "b" }, { "c" } } },
    }
    t.eq(machine_icons.frame(picture, "small", "busy", 0)[1], "a")
    t.eq(machine_icons.frame(picture, "small", "busy", 1)[1], "b")
    t.eq(machine_icons.frame(picture, "small", "busy", 4)[1], "b", "round and round")
    t.eq(machine_icons.frame(picture, "small", "busy", 0, 2)[1], "c", "out of step")
    t.eq(machine_icons.frame(picture, "small", "stalled", 7)[1], "c", "stopped on the last")
    t.eq(machine_icons.frame(picture, "small", "idle", 7)[1], "idle")
    t.eq(machine_icons.frame(picture, "small", "offline", 7)[1], "idle")
    t.ok(not pcall(machine_icons.frame, picture, "huge", "idle"), "unknown size")
  end)

  t.it("the board shades only where the board repainted them", function()
    local import = t.fresh_import()
    local machine_icons = import("machine_icons")
    local theme = import("ui").theme()
    t.eq(machine_icons.palette().d, theme.map_grey, "stand-in")
    t.eq(machine_icons.palette({ repainted = true }).d, theme.map_magenta, "repainted slot")
    t.eq(machine_icons.palette({ dim = true }).o, theme.map_grey, "offline is grey")
    t.eq(machine_icons.palette({ dim = true }).k, theme.map_black)
    local calls = {}
    local screen = {
      isColour = function() return true end,
      setPaletteColour = function(slot, rgb) calls[#calls + 1] = { slot, rgb } end,
    }
    t.ok(machine_icons.repaint(screen))
    t.eq(#calls, 4)
    t.eq(calls[1][1], colours.magenta)
    t.eq(calls[1][2], 0x2E3338)
    screen.isColour = function() return false end
    t.ok(not machine_icons.repaint(screen), "not on a basic monitor")
    calls = {}
    machine_icons.restore(screen)
    t.eq(#calls, 4, "restore puts all four back")
  end)

  t.it("paints a picture onto a canvas", function()
    local import = t.fresh_import()
    local machine_icons = import("machine_icons")
    local pixels = import("pixels")
    local canvas = pixels.new(6, 4, colours.black)
    local sets = all_sets(import)
    local rows = machine_icons.frame(sets.vanilla.kinds.smelt, "large", "idle")
    local palette = machine_icons.palette()
    machine_icons.paint(canvas, 0, 0, rows, palette)
    t.eq(pixels.get(canvas, 5, 5), palette[rows[6]:sub(6, 6)], "a dot of the furnace")
  end)
end

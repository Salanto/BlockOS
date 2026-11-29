-- The desktop: the apps catalog, the window manager, taskbar, menus, icons and toasts,
-- and the session loop itself on an off-screen window.
return function(t)
  -- The colour a theme role has on this computer.
  local function ui_colour(import, role)
    return import("ui").theme()[role]
  end

  local function compare(a, b)
    if a == b then
      return 0
    end
    return a > b and 1 or -1
  end

  t.it("installed apps come from the packages, with the Terminal built in", function()
    local import = t.fresh_import()
    local app_catalog = import("app_catalog")
    local apps = app_catalog.installed_apps({
      ["mail-tools"] = { category = "Communication", apps = {
        { command = "mail", title = "Mail", description = "Read and send mail" } } },
      ["domain-tools"] = { category = "Admin", apps = {
        { command = "dsa", title = "Directory" },
        { command = "profile", title = "Profile", keep_open = true } } },
      ["old-package"] = { version = "1" }, -- installed before apps existed
      broken = { apps = { { command = 5 } } },
    })
    local titles = {}
    for _, app in ipairs(apps) do
      titles[#titles + 1] = app.title
    end
    t.eq(table.concat(titles, ","), "Terminal,Directory,Profile,Mail",
      "System first, then Admin, then Communication; broken entries skipped")
    t.eq(apps[1].command, nil, "the Terminal opens a plain shell")
    t.ok(apps[3].keep_open)
    t.eq(apps[4].package, "mail-tools")
  end)

  t.it("Get apps offers optional packages grouped, with their status", function()
    local import = t.fresh_import()
    local app_catalog = import("app_catalog")
    local rows = app_catalog.offered({
      core = { version = "2", kind = "base" },
      ["mail-protocol"] = { version = "2", optional = true, kind = "protocol" },
      ["mail-tools"] = { version = "2", optional = true, kind = "tools",
        category = "Communication" },
      ["logistics-tools"] = { version = "2", optional = true, kind = "tools",
        category = "Storage" },
      ["domain-controller"] = { version = "2", optional = true, exclusive = true,
        kind = "application", category = "Admin" },
      music = { version = "2", optional = true, kind = "tools", category = "Fun" },
    }, {
      ["mail-tools"] = { version = "1" },
      music = { version = "2" },
    }, compare)
    local shown = {}
    for _, row in ipairs(rows) do
      shown[#shown + 1] = row.is_header and ("[" .. row.title .. "]") or row.name
    end
    t.eq(table.concat(shown, ","),
      "[Storage],logistics-tools,[Communication],mail-tools,[Fun],music",
      "no base, protocol or exclusive packages; categories in their order")
    t.eq(rows[2].status, "new")
    t.eq(rows[4].status, "update")
    t.eq(rows[6].status, "installed")
    t.eq(table.concat(app_catalog.words("remote  list"), "|"), "remote|list")
  end)

  t.it("windows cascade, stay inside, and a click finds the front one", function()
    local import = t.fresh_import()
    local wm = import("wm")
    local state = wm.new(51, 18)
    local a = wm.add(state, { title = "A" })
    local b = wm.add(state, { title = "B" })
    t.ok(a.x + a.w - 1 <= 51 and a.y + a.h - 1 <= 18, "inside the area")
    t.ok(b.x > a.x and b.y > a.y, "cascaded")
    t.eq(wm.focused(state), b)

    local win, part = wm.hit(state, b.x + 1, b.y)
    t.eq(win, b)
    t.eq(part, "title")
    win, part = wm.hit(state, wm.button_x(b, "close") + 1, b.y)
    t.eq(win, b)
    t.eq(part, "close")
    win, part = wm.hit(state, b.x + b.w - 1, b.y + b.h - 1)
    t.eq(win, b)
    t.eq(part, "content", "the window's last cell belongs to the program")
    win, part = wm.hit(state, wm.resize_corner(b))
    t.eq(win, b)
    t.eq(part, "resize", "the shadow's corner resizes")
    t.ok(wm.button_x(b, "close") - (wm.button_x(b, "maximise") + wm.BUTTON_WIDTH)
      == wm.CLOSE_GAP, "a gap before the close button")
    win, part = wm.hit(state, a.x, a.y + 2) -- only A is there
    t.eq(win, a)
    t.eq(part, "content")
    t.eq(wm.hit(state, 51, 18), nil, "the desktop")

    wm.minimise(state, b)
    t.eq(wm.focused(state), a, "the next window comes forward")
    t.eq(wm.next_window(state), b)
    wm.raise(state, b)
    t.ok(not b.is_minimised)

    wm.toggle_maximise(state, a)
    t.ok(a.x == 1 and a.y == 1 and a.w == 51 and a.h == 18)
    wm.toggle_maximise(state, a)
    t.ok(a.w < 51, "back to its size")

    wm.move(state, a, 100, 100)
    t.ok(a.x + a.w - 1 <= 51 and a.y + a.h - 1 <= 18, "moving keeps it inside")
    wm.resize(state, a, 1, 1)
    t.eq(a.w, wm.MIN_WIDTH)
    t.eq(a.h, wm.MIN_HEIGHT)

    local small = wm.new(39, 12, true)
    local c = wm.add(small, { title = "C" })
    t.ok(c.is_maximised and c.w == 39 and c.h == 12, "small screens fill the area")
    wm.set_area(small, 30, 10)
    t.eq(c.w, 30)
    wm.remove(state, a)
    t.eq(#state.order, 1)
  end)

  t.it("the taskbar has Start, the windows and the tray", function()
    local import = t.fresh_import()
    local taskbar = import("taskbar")
    local items = taskbar.layout(51,
      { { title = "Terminal" }, { title = "Mail", is_minimised = true } },
      { problems = 1, messages = 2, clock = "14:05" })
    t.eq(items[1].target, "start")
    t.eq(items[2].target.title, "Terminal")
    t.eq(items[3].target.title, "Mail")
    t.ok(items[3].text:find("_Mail"), "a minimised window is marked, not only coloured")
    t.eq(items[#items - 1].target, "clock")
    t.eq(items[#items].target, "notices")
    t.ok(items[#items].text:find("!1") and items[#items].text:find("%*2"),
      "problems and messages have their own marks: " .. items[#items].text)
    t.ok(items[#items].is_problem)
    t.eq(taskbar.item_at(items, 2).target, "start")

    local many = {}
    for index = 1, 10 do
      many[index] = { title = "Window " .. index }
    end
    items = taskbar.layout(39, many, { problems = 0, messages = 0, clock = "14:05" })
    local found_more = false
    for _, item in ipairs(items) do
      found_more = found_more or item.target == "more"
    end
    t.ok(found_more, "windows that do not fit are behind +N")
    -- Just the time: easy to read (marks around it read as noise in CC's font).
    t.ok(taskbar.clock_text("game"):match("^%d+:%d%d$"), taskbar.clock_text("game"))
    t.ok(taskbar.clock_text("real"):match("^%d+:%d%d$"), taskbar.clock_text("real"))
  end)

  t.it("the Start menu groups apps and narrows them down as you type", function()
    local import = t.fresh_import()
    local menus = import("menus")
    local function noop() end
    local apps = {
      { title = "Terminal", category = "System", action = noop },
      { title = "Mail", description = "Read and send mail", category = "Communication",
        action = noop },
      { title = "Logistics", description = "Storage", category = "Storage", action = noop },
    }
    local footer = { { label = "Log out", action = noop } }
    local menu = menus.start(apps, footer, "ann", 51, 18)
    t.eq(menu.items[1].label, "System")
    t.ok(menu.items[1].is_header)
    t.eq(menu.items[menu.selected].label, "Terminal", "headers are skipped")
    menus.key(menu, keys.down)
    t.eq(menu.items[menu.selected].label, "Mail")

    menus.char(menu, "s")
    menus.char(menu, "e")
    menus.char(menu, "n")
    t.eq(menu.items[1].label, "Mail", "searches the descriptions too")
    t.eq(menus.key(menu, keys.enter).label, "Mail")
    for _ = 1, 3 do
      menus.key(menu, keys.backspace)
    end
    t.eq(menus.key(menu, keys.backspace), "close", "Backspace on an empty search closes")

    local popup = menus.popup({ { label = "A long menu entry", action = noop } }, 50, 18, 51, 18)
    t.ok(popup.x + popup.w - 1 <= 51 and popup.y + popup.h - 1 <= 18, "moved to fit")
    t.eq(menus.item_at(popup, popup.x, popup.y).label, "A long menu entry")
  end)

  t.it("desktop icons and toasts", function()
    local import = t.fresh_import()
    local icons = import("icons")
    local toasts = import("toasts")
    local desktop = import("desktop")
    local apps = { { title = "Terminal" }, { title = "Mail" }, { title = "Apps" } }
    local pinned = desktop.pinned_apps(apps, { "Mail", "Gone", "Terminal" })
    t.eq(#pinned, 2)
    t.eq(pinned[1].title, "Mail", "pinned order, missing apps skipped")
    local items = icons.layout(pinned, 51, 18)
    t.eq(icons.index_at(items, items[2].x + 4, items[2].y), 2)
    t.eq(icons.index_at(items, 50, 17), nil)

    local state = toasts.new()
    for index = 1, 5 do
      toasts.push(state, "notice " .. index, 0)
    end
    t.eq(#state.items, toasts.MAX)
    local boxes = toasts.layout(state, 51, 17)
    t.eq(boxes[1].item.text, "notice 5", "newest at the bottom")
    t.ok(toasts.dismiss_at(state, boxes, boxes[1].x + 1, boxes[1].y))
    t.eq(#state.items, toasts.MAX - 1)
    t.ok(toasts.expire(state, toasts.SECONDS + 1))
    t.eq(#state.items, 0)

    t.ok(toasts.duration(string.rep("x", 60)) > toasts.duration("short"),
      "longer text stays longer")
    toasts.push(state, "Disk full", 0, "warn")
    toasts.expire(state, 10000)
    t.eq(#state.items, 1, "a problem stays until dismissed")
    t.ok(toasts.clear(state))
  end)

  t.it("dots: two colours per cell from 2x3 dots, canvases and overlays", function()
    local import = t.fresh_import()
    local pixels = import("pixels")
    local char, fg, bg = pixels.cell({ 1, 1, 1, 1, 1, 1 })
    t.eq(char:byte(), 128, "one colour: an empty teletext cell")
    t.eq(fg, 1, "no second colour")
    t.eq(bg, 1)
    char, fg, bg = pixels.cell({ 2, 2, 1, 1, 1, 1 })
    t.eq(char:byte(), 128 + 1 + 2, "top row in the text colour")
    t.eq(fg, 2)
    t.eq(bg, 1)

    local canvas = pixels.new(4, 2, colours.blue)
    t.eq(canvas.pw, 8)
    t.eq(canvas.ph, 6)
    pixels.set(canvas, 0, 0, colours.white)
    pixels.set(canvas, 99, 99, colours.white) -- outside: ignored
    t.eq(pixels.get(canvas, 0, 0), colours.white)
    local rows = pixels.rows(canvas)
    t.eq(#rows, 2)
    t.eq(#rows[1][1], 4)
    t.eq(rows[1][1]:byte(1), 128 + 1, "the top-left dot")
    t.eq(rows[1][2]:sub(1, 1), colours.toBlit(colours.white))

    pixels.sprite(canvas, 2, 3, { "w.", ".w" }, { w = colours.red })
    t.eq(pixels.get(canvas, 2, 3), colours.red)
    t.eq(pixels.get(canvas, 3, 3), colours.blue, "a dot is see-through")
    t.eq(pixels.digits_width("12:34"), 3 * 4 + 1 + 4, "four digits, a colon, gaps")

    local overlay = pixels.new_overlay()
    pixels.overlay_set(canvas, overlay, 7, 5, colours.black)
    t.ok(overlay.rows[1] and not overlay.rows[0], "only the row it touches")
    t.eq(pixels.get(canvas, 7, 5), colours.blue, "an overlay leaves the canvas alone")
    local screen = window.create(term.current(), 1, 1, 4, 2, false)
    local previous = term.redirect(screen)
    pixels.draw(canvas, overlay)
    term.redirect(previous)
    local _, _, second_bg = screen.getLine(2)
    t.eq(second_bg:sub(4, 4), colours.toBlit(colours.black),
      "the bottom-right dot of the last cell is the overlay's")
  end)

  t.it("ui draws meters in half cells and the logo in dots, anywhere on screen", function()
    local import = t.fresh_import()
    local ui = import("ui")
    local screen = window.create(term.current(), 1, 1, 20, 6, false)
    local previous = term.redirect(screen)
    ui.meter(2, 1, 10, 0.25, "ok", "faint") -- 5 of 20 half cells
    ui.logo(3, 3)
    term.redirect(previous)
    local text, _, bg = screen.getLine(1)
    local fill = colours.toBlit(ui.theme().ok)
    local empty = colours.toBlit(ui.theme().faint)
    t.eq(bg:sub(2, 3), fill .. fill, "two full cells")
    t.eq(text:byte(4), 128 + 1 + 4 + 16, "then a half cell")
    t.eq(bg:sub(4, 4), empty)
    t.eq(bg:sub(5, 11), string.rep(empty, 7), "the rest empty")
    local logo_text = screen.getLine(3)
    t.ok(logo_text:byte(3) >= 128 and logo_text:byte(3) < 160, "the logo is teletext dots")
    t.eq(logo_text:sub(1, 2), "  ", "drawn at its own position")
  end)

  t.it("rows of full-screen tools can carry a meter in their free space", function()
    local import = t.fresh_import()
    local ui = import("ui")
    local screen = window.create(term.current(), 1, 1, 30, 8, false)
    local previous = term.redirect(screen)
    t.ok(ui.row_meter(1, 10, 30, 0.5), "drawn when there is room")
    t.ok(not ui.row_meter(2, 28, 30, 0.5), "nothing when the row is nearly full")
    term.redirect(previous)
    local _, _, bg = screen.getLine(1)
    local fill = colours.toBlit(ui.theme().ok)
    t.eq(bg:sub(30 - ui.ROW_METER_MAX, 30 - ui.ROW_METER_MAX), fill, "right-aligned, 12 wide")
    t.eq(bg:sub(30, 30), colours.toBlit(colours.black), "the last column stays free")

    -- tab_app hands each visible row and its free column to after_row.
    local seen = {}
    previous = term.redirect(screen)
    t.with_input(function()
      import("tab_app").run({
        title = "Test",
        tabs = { {
          title = "Rows",
          load = function() return { { name = "a" }, { name = "bbb" } } end,
          describe = function(row) return row.name end,
          after_row = function(row, _, free_x) seen[#seen + 1] = row.name .. "@" .. free_x end,
        } },
      })
    end, { { "char", "q" } })
    term.redirect(previous)
    t.eq(seen[1], "a@5", "the first row's free space starts after its text")
    t.eq(seen[2], "bbb@7")
  end)

  t.it("tab_app's search: / filters by every word, Enter keeps it, actions get the match",
    function()
      local import = t.fresh_import()
      local screen = window.create(term.current(), 1, 1, 40, 10, false)
      local previous = term.redirect(screen)
      local got, shown = {}, nil
      local rows = { { name = "Iron Ingot", id = "minecraft:iron_ingot" },
        { name = "Iron Nugget", id = "minecraft:iron_nugget" },
        { name = "Brass Ingot", id = "create:brass_ingot" } }
      t.with_input(function()
        import("tab_app").run({
          title = "Test",
          tabs = { {
            title = "Items",
            searchable = true,
            load = function() return rows end,
            describe = function(row) return row.name end,
            search_text = function(row) return row.name .. " " .. row.id end,
            keys = { g = function(row) got[#got + 1] = row.name end },
          } },
        })
      end, {
        { "char", "/" }, { "paste", "ingot create" }, { "key", keys.enter },
        { "char", "g" },
        { "key", keys.backspace }, -- clears the filter
        { "char", "/" }, { "char", "i" }, { "char", "r" },
        { "key", keys.enter }, { "key", keys.down }, { "char", "g" },
        { "char", "/" }, { "paste", "zzz" }, { "key", keys.enter },
        { "char", "g" }, -- nothing matches: no row, no action
        { "char", "q" },
      })
      term.redirect(previous)
      shown = screen.getLine(3)
      t.eq(got[1], "Brass Ingot", "found by its id too, every word must match")
      t.eq(got[2], "Iron Nugget", "the second iron row")
      t.eq(#got, 2, "no action on an empty result")
      t.ok(shown ~= nil)
    end)

  t.it("the Meadow wallpaper and the icon pictures paint in dots", function()
    local import = t.fresh_import()
    local pixels = import("pixels")
    local wallpaper = import("wallpaper")
    local icons = import("icons")
    t.ok(wallpaper.meadow(0, 0, 102, 54):find("sky"), "sky at the top")
    t.ok(wallpaper.meadow(60, 53, 102, 54):find("hill"), "the hill at the bottom")
    local canvas = pixels.new(51, 18, colours.black)
    wallpaper.paint(canvas, "meadow")
    t.ok(pixels.get(canvas, 0, 0) ~= colours.black, "painted")
    t.eq(#pixels.rows(canvas), 18)

    t.eq(icons.sprite_for({ title = "Mail" }), "mail")
    t.eq(icons.sprite_for({ title = "Something", category = "Storage" }), "storage")
    t.eq(icons.sprite_for({ title = "Mine", icon = "turtle" }), "turtle", "an app's own icon")
    t.eq(icons.sprite_for({ title = "Odd" }), "window")
    for name, sprite in pairs(icons.SPRITES) do
      t.eq(#sprite, 6, name .. " is 6 rows")
      for _, row in ipairs(sprite) do
        t.eq(#row, 6, name .. " rows are 6 dots")
      end
      -- A cell shows two colours at most: a third would come out broken in-game.
      t.ok(icons.colours_per_cell(sprite) <= 2, name .. " needs more than 2 colours a cell")
    end
    t.eq(icons.colours_per_cell({ "kg....", "k.....", "......", "......", "......", "......" }),
      3, "the check sees three colours in one cell")
    t.eq(icons.label_for({ title = "This computer", short_title = "Computer" }), "Computer")
    t.eq(icons.text_role_on(colours.blue), "icon_paper", "white text on the blue sky")
    local r, g, b = term.nativePaletteColour(colours.lime)
    t.eq(icons.text_role_on(colours.lime), "icon_ink", string.format(
      "black text on the bright hill (lime %s %s %s, L lime %.3f black %.3f white %.3f)",
      tostring(r), tostring(g), tostring(b), icons.luminance(colours.lime),
      icons.luminance(colours.black), icons.luminance(colours.white)))
    local items = icons.layout({ { title = "Terminal" } }, 51, 18)
    icons.paint(canvas, items)
    t.eq(pixels.get(canvas, (items[1].x + 2) * 2, (items[1].y - 1) * 3),
      ui_colour(import, "icon_ink"), "the terminal picture's top-left dot")
  end)

  t.it("window titles are numbered and the hint fits the device", function()
    local import = t.fresh_import()
    local desktop = import("desktop")
    local windows = { { title = "Terminal" }, { title = "Terminal 2" } }
    t.eq(desktop.unique_title("Terminal", windows), "Terminal 3")
    t.eq(desktop.unique_title("Mail", windows), "Mail")
    t.ok(desktop.hint_text(true, 60):find("Right%-click"))
    t.ok(not desktop.hint_text(false, 60):find("click"), "no mouse words without a mouse")
    local short = desktop.hint_text(false, 20)
    t.ok(#short <= 20 and short:sub(-1) ~= " ", "cut at a word: " .. short)
  end)

  t.it("full-screen tools know when they are inside a desktop window", function()
    local import = t.fresh_import()
    local desktop = import("desktop")
    t.ok(not desktop.owns(term.current()), "no desktop running: not a window")
  end)

  t.it("the desktop can be switched off per computer", function()
    local import = t.fresh_import()
    local desktop = import("desktop")
    t.ok(desktop.is_enabled(), "on by default")
    settings.set(desktop.ENABLED_SETTING, false)
    local is_enabled = desktop.is_enabled()
    settings.unset(desktop.ENABLED_SETTING)
    t.ok(not is_enabled)
  end)

  t.it("runs a session: a window, the taskbar, Start by mouse, Ctrl+W closes", function()
    local import = t.fresh_import()
    local desktop = import("desktop")
    desktop.runner_path = function()
      return "/" .. fs.combine(t.repo, "packages/desktop/files/blockos/lib/desktop_app.lua")
    end
    -- The launcher runs as a real app: its command on the path, the globals it uses.
    local path_before = shell.path()
    shell.setPath("/" .. fs.combine(t.repo, "packages/desktop/files/blockos/bin") .. ":"
      .. path_before)
    _G.blockos = { ui = import("ui"), pkg = import("pkg") }
    local screen = window.create(term.current(), 1, 1, 51, 19, false)
    local previous = term.redirect(screen)
    local lines = {}
    local function ctrl(key)
      os.queueEvent("key", keys.leftCtrl, false)
      os.queueEvent("key", key, false)
      os.queueEvent("key_up", keys.leftCtrl)
    end
    local function screen_text()
      local text = {}
      for y = 1, 19 do
        text[#text + 1] = screen.getLine(y)
      end
      return table.concat(text, "\n")
    end
    local ok, err = pcall(parallel.waitForAny,
      function() desktop.run(shell, {}) end,
      function()
        sleep(0.1)
        lines.empty = screen.getLine(19)
        ctrl(keys.enter) -- a new Terminal
        sleep(0.2)
        lines.terminal = screen.getLine(19)
        lines.title = screen.getLine(1)
        lines.before_click = screen_text()
        os.queueEvent("mouse_click", 1, 10, 6) -- into the Terminal's content
        os.queueEvent("mouse_up", 1, 10, 6)
        sleep(0.2)
        lines.after_click = screen_text()
        os.queueEvent("mouse_click", 1, 2, 19) -- the Start button
        sleep(0.2)
        lines.start = screen_text()
        os.queueEvent("mouse_click", 1, 2, 19) -- closes it again
        sleep(0.1)
        ctrl(keys.w)
        sleep(0.2)
        lines.closed = screen.getLine(19)
        desktop.open("nosuchapp", "Broken app") -- cannot start; a title with a space
        sleep(0.3)
        lines.broken = screen_text()
        os.queueEvent("key", keys.leftCtrl, false) -- Ctrl alone must not close it
        os.queueEvent("key_up", keys.leftCtrl)
        sleep(0.1)
        lines.still_broken = screen.getLine(19)
        ctrl(keys.n) -- notices and the clock, by keyboard
        sleep(0.2)
        lines.notices = screen_text()
        os.queueEvent("key", keys.backspace, false) -- close the notices
        sleep(0.1)
        desktop.open("apps", "All apps") -- a title with a space (once broke apps)
        sleep(0.5)
        lines.apps = screen_text()
      end)
    term.redirect(previous)
    shell.setPath(path_before)
    t.ok(ok, tostring(err))
    t.ok(lines.empty:find("Start"), "the taskbar: " .. lines.empty)
    t.ok(lines.terminal:find("Terminal"), "a Terminal window: " .. lines.terminal)
    -- A maximised window (a computer's screen) has square corners: a rounded one would
    -- leave a stray wallpaper dot in the close button.
    t.ok(lines.title:byte(1) < 128 and lines.title:byte(51) < 128,
      "no teletext dot in the title bar's corners: " .. lines.title)
    -- The shell's prompt ("> ") is on screen, also after clicking into the window (the
    -- front window used to go blank when the desktop redrew). Column 1 may show the
    -- label of a desktop icon behind a window that starts at column 2.
    t.ok(lines.before_click:find("\n.?>"), "the prompt shows:\n" .. lines.before_click)
    t.ok(lines.after_click:find("\n.?>"), "still there after a click:\n" .. lines.after_click)
    t.ok(lines.start:find("Search"), "the Start menu opened")
    t.ok(not lines.closed:find("Terminal"), "closed: " .. lines.closed)
    t.ok(lines.broken:find("Broken app stopped"), "a failing app keeps its window:\n"
      .. lines.broken)
    t.ok(lines.still_broken:find("Broken"), "Ctrl alone does not close it: " .. lines.still_broken)
    t.ok(lines.notices:find("Minecraft time"), "Ctrl+N lists the clock and notices:\n"
      .. lines.notices)
    -- The launcher fills the screen: title bar, then its tabs at once (no second
    -- "Apps" header), and it does not list itself.
    local apps_rows = {}
    for row in (lines.apps .. "\n"):gmatch("(.-)\n") do
      apps_rows[#apps_rows + 1] = row
    end
    t.ok(apps_rows[1]:find("All apps") and apps_rows[1]:find("x"), "the title bar:\n"
      .. lines.apps)
    t.ok(apps_rows[2]:find("1 Apps") and apps_rows[2]:find("2 Get apps"),
      "the tabs right under the title bar:\n" .. lines.apps)
    t.ok(not lines.apps:find("Open apps and get new"), "the launcher lists itself:\n"
      .. lines.apps)
    t.ok(lines.apps:find("Terminal"), "it lists the apps:\n" .. lines.apps)
  end)
end

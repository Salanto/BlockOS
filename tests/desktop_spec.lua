-- The desktop: the apps catalog (installed apps, what a source offers), the top bar's
-- layout and the session loop itself on an off-screen window.
return function(t)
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

  t.it("the top bar fits its tabs and counts the ones left over", function()
    local import = t.fresh_import()
    local desktop = import("desktop")
    local items = desktop.bar_layout(51, { "Home", "Terminal", "Mail" }, 9)
    t.eq(items[1].target, "apps")
    t.eq(items[2].target, 1)
    t.eq(items[4].target, 3)
    t.ok(items[4].x + #items[4].text - 1 <= 51 - 9, "tabs stay left of the clock")

    local many = {}
    for index = 1, 12 do
      many[index] = "App " .. index
    end
    local cut = desktop.bar_layout(39, many, 9)
    local last = cut[#cut]
    t.eq(last.target, "more")
    t.ok(last.x + #last.text - 1 <= 39 - 9, "the +N mark fits too")
    t.ok(desktop.clock_text("game"):match("^%d+:%d%d$"), desktop.clock_text("game"))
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

  t.it("runs a session: Home, a Terminal tab, switching back with Ctrl+H", function()
    local import = t.fresh_import()
    local desktop = import("desktop")
    local screen = window.create(term.current(), 1, 1, 51, 19, false)
    local previous = term.redirect(screen)
    local lines = {}
    local ok, err = pcall(parallel.waitForAny,
      function() desktop.run(shell, {}) end,
      function()
        sleep(0.1)
        lines.home = screen.getLine(1)
        os.queueEvent("char", "t") -- Home: t opens a Terminal
        sleep(0.2)
        lines.terminal = screen.getLine(1)
        t.ok(desktop.is_running())
        os.queueEvent("key", keys.leftCtrl, false)
        os.queueEvent("key", keys.h, false)
        os.queueEvent("key_up", keys.leftCtrl)
        sleep(0.2)
        lines.back = screen.getLine(3)
      end)
    term.redirect(previous)
    t.ok(ok, tostring(err))
    t.ok(lines.home:find("Apps") and lines.home:find("Home"), lines.home)
    t.ok(lines.terminal:find("Terminal"), "a Terminal tab: " .. lines.terminal)
    t.ok(lines.back:find("Hello"), "Home again: " .. lines.back)
  end)
end

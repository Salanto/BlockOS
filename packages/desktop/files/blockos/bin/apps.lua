-- apps: everything you can open on this computer, and the apps you can get.
--
--   apps          the launcher (full screen): Apps (open one with Enter or a click) and
--                 Get apps (what the package server offers: install, update, remove)
--   apps get      straight to Get apps (the Start menu's entry)
--
-- On the desktop an app opens in a new window; without it, it runs here and the launcher
-- comes back afterwards. Installing and removing use the pkg command (administrators;
-- the computer restarts to load the change).
local ui = blockos.ui
local pkg = blockos.pkg
local app_catalog = import("app_catalog")

local TITLE_WIDTH = 16
local NAME_WIDTH = 18
local STATUS_MARKS = { installed = "*", update = "^", new = " " }
local STATUS_WORDS = { installed = "installed", update = "update available", new = "not installed" }

local function on_desktop()
  local found, desktop = pcall(import, "desktop")
  return found and desktop.is_running() and desktop or nil
end

-- Run a command-line step on a clear screen, then wait for a key so its last lines can
-- be read before the launcher draws again.
local function on_clear_screen(fn)
  ui.clear()
  local ok, err = pcall(fn)
  if not ok then
    ui.print(tostring(err), "error")
  end
  ui.print("")
  ui.print("Press any key", "dim")
  os.pullEvent("key")
end

local function open_app(app, view)
  local desktop = on_desktop()
  if desktop then
    desktop.open(app.command, app.title, app.keep_open)
    view.set_message("Opened " .. app.title .. " in a new window.", "ok")
    return
  end
  -- No desktop: run it here, then come back to the launcher.
  ui.clear()
  if app.command then
    shell.run(app.command)
  else
    ui.print("Type 'exit' to go back to the apps.", "dim")
    shell.run("/rom/programs/shell.lua")
  end
  if app.keep_open then
    ui.print("")
    ui.print("Press any key", "dim")
    os.pullEvent("key")
  end
end

------------------------------------------------------------------------------
-- Apps (installed)
------------------------------------------------------------------------------

local function apps_tab()
  return {
    title = "Apps",
    searchable = true,
    load = function()
      -- Everything but this launcher itself.
      local apps = {}
      for _, app in ipairs(app_catalog.installed_apps(pkg.installed())) do
        if app.command ~= "apps" then
          apps[#apps + 1] = app
        end
      end
      return apps
    end,
    describe = function(app)
      return ui.pad(app.title, TITLE_WIDTH) .. " " .. (app.description or "")
    end,
    hints = { { "Enter", "Open" } },
    keys = {
      enter = function(app, view) open_app(app, view) end,
    },
  }
end

------------------------------------------------------------------------------
-- Get apps (what the package source offers)
------------------------------------------------------------------------------

-- The source pkg would install from without flags (in a domain: its package server
-- only), or GitHub when asked for with g.
local function find_source(from_github)
  if from_github then
    return pkg.github_source()
  end
  local found, pkg_remote = pcall(import, "pkg_remote")
  if not found then
    return pkg.github_source()
  end
  return pkg_remote.default_source()
end

local function describe_offer(row)
  if row.is_header then
    return ui.GLYPHS.rule .. " " .. row.title
  end
  return STATUS_MARKS[row.status] .. " " .. ui.pad(row.name, NAME_WIDTH) .. " "
    .. (row.description or "")
end

local function offer_role(row)
  if row.is_header then
    return "title"
  end
  return row.status == "update" and "warn" or (row.status == "installed" and "ok" or nil)
end

local function show_details(row, index)
  on_clear_screen(function()
    ui.title(row.name)
    if row.description then
      ui.print(row.description)
    end
    print()
    ui.field("Status", STATUS_WORDS[row.status], nil, 12)
    ui.field("Version", row.version .. (row.installed_version
      and row.installed_version ~= row.version and (" (you have " .. row.installed_version .. ")")
      or ""), nil, 12)
    if #row.apps > 0 then
      local titles = {}
      for _, app in ipairs(row.apps) do
        titles[#titles + 1] = app.title
      end
      ui.field("Apps", table.concat(titles, ", "), nil, 12)
    end
    local pulled = pkg.pulled_in(index, { row.name })
    if #pulled > 0 then
      print()
      ui.print("Also installs:", "dim")
      for _, entry in ipairs(pulled) do
        ui.print("  " .. entry.name .. (entry.is_service and " (runs a service on this computer)"
          or ""), entry.is_service and "warn" or "dim")
      end
    end
  end)
end

-- Install, update or remove through the pkg command (it restarts the computer).
local function run_pkg(question, ...)
  if not ui.confirm(question) then
    return
  end
  local words = { ... }
  on_clear_screen(function()
    shell.run("pkg", table.unpack(words))
  end)
end

local function get_apps_tab(state)
  local function action_on(row)
    return row and not row.is_header
  end
  return {
    title = "Get apps",
    searchable = true,
    load = function()
      local index, err = state.index()
      if not index then
        return nil, err
      end
      return app_catalog.offered(index.packages, pkg.installed(), pkg.compare_versions)
    end,
    describe = describe_offer,
    role = offer_role,
    hints = { { "Enter", "Details" }, { "i", "Install" }, { "u", "Update" }, { "d", "Remove" },
      { "g", "GitHub" } },
    rowless = { g = true },
    keys = {
      enter = function(row)
        if action_on(row) then
          show_details(row, state.index())
        end
      end,
      -- GitHub only on request: g switches to the latest release and back.
      g = function(_, view)
        state.use_github(not state.from_github)
        view.set_message(state.from_github and "Showing the latest GitHub release (g: back)."
          or "Showing the package server.", "dim")
      end,
      i = function(row, view)
        if not action_on(row) then
          return
        end
        if row.status ~= "new" then
          view.set_message(row.name .. " is already installed.", "dim")
          return
        end
        run_pkg("Install " .. row.name .. "? The computer restarts afterwards.", "install",
          row.name, state.flag())
      end,
      u = function(row, view)
        if not action_on(row) then
          return
        end
        if row.status ~= "update" then
          view.set_message(row.name .. " has no update.", "dim")
          return
        end
        run_pkg("Update BlockOS and its packages? The computer restarts afterwards.", "update",
          state.flag())
      end,
      d = function(row, view)
        if not action_on(row) then
          return
        end
        if row.status == "new" then
          view.set_message(row.name .. " is not installed.", "dim")
          return
        end
        run_pkg("Remove " .. row.name .. "? The computer restarts afterwards.", "remove",
          row.name)
      end,
    },
  }
end

-- The source's index, fetched once per run of the launcher (it changes rarely).
local state = { from_github = false }
local cached, cached_error = nil, nil
function state.index()
  if not cached and not cached_error then
    local source, source_error = find_source(state.from_github)
    if source then
      cached, cached_error = source.index()
      state.describe = source.describe()
    else
      cached_error = source_error
      state.describe = nil
    end
  end
  return cached, cached_error
end

--- Switch between the default source and GitHub (fetched again).
function state.use_github(from_github)
  state.from_github = from_github
  cached, cached_error = nil, nil
end

--- The pkg flag for the source shown (nil: pkg's own default, the same one).
function state.flag()
  return state.from_github and "--github" or nil
end

local starts_on_get = ({ ... })[1] == "get"
import("tab_app").run({
  title = "Apps",
  right = function() return state.describe end,
  tabs = { apps_tab(), get_apps_tab(state) },
  on_start = function(view)
    if starts_on_get then
      view.tab = 2
    end
  end,
})

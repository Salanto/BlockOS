--- The package server manager: one full-screen tool (like dsa) for the packages a
-- package server serves and the disks they are on, from the server itself or any other
-- computer (pkgserver_client). Keyboard first (the mouse also works): 1-2 switch tabs,
-- letters act on the selected row. Anyone may look; in a domain changes need a domain
-- admin (the server checks).
-- @module pkgserver_manager

local ui = import("ui")

local pkgserver_manager = {}

-- Columns of the packages tab (the last one takes what is left).
local NAME_WIDTH = 18
local VERSION_WIDTH = 8
local PLACE_WIDTH = 9
local WHERE_WIDTH = 20

-- The domain package, when this computer is in a domain.
local function joined_domain()
  local found, domain = pcall(import, "domain")
  if found and domain.is_joined() then
    return domain
  end
  return nil
end

-- Run a command-line step on a clear screen, then wait for a key so its last lines can
-- be read before the manager draws again.
local function on_clear_screen(fn)
  ui.clear()
  local ok, result, err = pcall(fn)
  if not ok then
    err, result = result, nil
  end
  ui.print("")
  ui.print("Press any key", "dim")
  os.pullEvent("key")
  return result, err
end

local function kilobytes(bytes)
  return string.format("%.0fKB", bytes / 1024)
end

------------------------------------------------------------------------------
-- Packages tab
------------------------------------------------------------------------------

local function describe_package(row)
  return ui.pad(row.name, NAME_WIDTH) .. " " .. ui.pad(row.version, VERSION_WIDTH) .. " "
    .. ui.pad(row.place, PLACE_WIDTH) .. " "
    .. (row.groups and table.concat(row.groups, ",") or "public")
end

-- Pick groups: ticked from the domain's groups when joined, else typed.
local function pick_groups(row)
  local current = {}
  for _, group in ipairs(row.groups or {}) do
    current[group] = true
  end
  local domain = joined_domain()
  local groups = domain and domain.call("list_groups")
  if not groups then
    local answers = ui.form("Limit " .. row.name, {
      { label = "Groups (spaces between): ", default = table.concat(row.groups or {}, " ") },
    })
    if not answers then
      return nil
    end
    local typed = {}
    for group in answers[1]:gmatch("%S+") do
      typed[#typed + 1] = group
    end
    return typed
  end
  local items = {}
  for _, group in ipairs(groups) do
    items[#items + 1] = { label = group.name, is_checked = current[group.name] == true }
  end
  local checked = ui.checklist({ title = "Who may install " .. row.name,
    text = "Tick the groups that may see and install it. None ticked: public.",
    items = items })
  if not checked then
    return nil
  end
  local picked = {}
  for index, item in ipairs(items) do
    if checked[index] then
      picked[#picked + 1] = item.label
    end
  end
  return picked
end

local function choose_import()
  local choice = ui.menu({
    title = "Import packages",
    items = { "Latest release (GitHub)", "A release tag (GitHub)",
      "Package disk in the server's drive", "Cancel" },
  })
  if choice == 1 then
    return { from = "latest" }
  elseif choice == 2 then
    local answers = ui.form("Import a release", { { label = "Tag: ", default = "v" } })
    return answers and { from = "tag", tag = answers[1] } or nil
  elseif choice == 3 then
    return { from = "disk" }
  end
  return nil
end

local function packages_tab(state)
  local call = state.call
  local function change(app, op, args, success)
    local result, err = call(op, args)
    if result then
      app.set_message(success, "ok")
    else
      app.set_message(tostring(err), "warn")
    end
    return result
  end
  return {
    title = "Packages",
    searchable = true,
    load = function()
      local overview, err = state.load()
      return overview and overview.packages, err
    end,
    describe = describe_package,
    role = function(row) return row.groups and "warn" or nil end,
    hints = { { "i", "Import" }, { "a", "Allow" }, { "p", "Public" }, { "m", "Move" },
      { "d", "Remove" } },
    rowless = { i = true },
    keys = {
      i = function(_, app)
        local args = choose_import()
        if not args then
          return
        end
        local result, err = on_clear_screen(function()
          ui.title("Importing on " .. state.describe .. " (this can take a minute)")
          local imported, import_error = call("import", args)
          for _, line in ipairs(imported and imported.log or {}) do
            ui.print(line)
          end
          return imported, import_error
        end)
        if not result then
          app.set_message(tostring(err), "warn")
        elseif result.failed > 0 then
          app.set_message("Stored " .. result.stored .. ", " .. result.failed .. " failed.", "warn")
        else
          app.set_message("Stored " .. result.stored .. " package(s).", "ok")
        end
      end,
      a = function(row, app)
        local groups = pick_groups(row)
        if groups then
          change(app, "rule_set", { name = row.name, groups = groups }, #groups == 0
            and (row.name .. " is public.")
            or (row.name .. " is limited to " .. table.concat(groups, ", ") .. "."))
        end
      end,
      p = function(row, app)
        change(app, "rule_set", { name = row.name }, row.name .. " is public.")
      end,
      m = function(row, app)
        local overview = state.load()
        local places = overview and overview.places or {}
        local items = {}
        for index, place in ipairs(places) do
          items[index] = place.name .. "  " .. kilobytes(place.free) .. " free"
        end
        items[#items + 1] = "Cancel"
        local place = places[ui.menu({ title = "Move " .. row.name .. " to", items = items })]
        if not place or place.name == row.place then
          return
        end
        local text = "Moved " .. row.name .. " to " .. place.name .. "."
        if place.is_computer and overview.storage == "disks" then
          text = text .. " Disks are preferred: it goes back to a disk with room."
        end
        change(app, "move", { name = row.name, place = place.name }, text)
      end,
      d = function(row, app)
        if ui.confirm("Remove " .. row.name .. " from " .. state.describe .. "?") then
          change(app, "remove", { name = row.name }, "Removed " .. row.name .. ".")
        end
      end,
    },
  }
end

------------------------------------------------------------------------------
-- Disks tab
------------------------------------------------------------------------------

-- The packages themselves are listed by v; the row has a meter of how full it is.
local function describe_place(place)
  local where = place.name .. (place.drive and (" (" .. place.drive .. ")") or "")
  local count = #place.packages
  return ui.pad(where, WHERE_WIDTH) .. " " .. ui.pad(kilobytes(place.free) .. " free", 10)
    .. " " .. count .. (count == 1 and " pkg" or " pkgs")
end

local function place_meter(place, y, free_x, width)
  if place.capacity and place.capacity > 0 then
    ui.row_meter(y, free_x, width, 1 - place.free / place.capacity)
  end
end

local function view_place(place)
  on_clear_screen(function()
    ui.title(place.name .. (place.drive and (" in " .. place.drive) or ""))
    if place.label then
      ui.field("Label", place.label)
    end
    ui.field("Free", kilobytes(place.free))
    ui.print("")
    if #place.packages == 0 then
      ui.print("No packages here.", "dim")
    else
      ui.print(table.concat(place.packages, ", "))
    end
  end)
end

local function disks_tab(state)
  local call = state.call
  return {
    title = "Disks",
    searchable = true,
    load = function()
      local overview, err = state.load()
      return overview and overview.places, err
    end,
    describe = describe_place,
    after_row = place_meter,
    role = function(place)
      if place.is_computer then
        return "dim"
      end
      return place.free < 4096 and "warn" or nil
    end,
    hints = { { "v", "View" }, { "s", "Store first" }, { "l", "Label" } },
    rowless = { s = true, l = true },
    keys = {
      v = function(place)
        view_place(place)
      end,
      s = function(_, app)
        local overview = state.load()
        local wanted = overview and overview.storage == "disks" and "computer" or "disks"
        local ok, err = call("storage_set", { storage = wanted })
        if not ok then
          app.set_message(tostring(err), "warn")
          return
        end
        local after = state.load()
        if after and after.problem then
          app.set_message(after.problem, "warn")
        else
          app.set_message(wanted == "disks" and "Disks first now." or "The computer first now.",
            "ok")
        end
      end,
      l = function(_, app)
        local result, err = call("label")
        app.set_message(result and ("Relabelled " .. result.changed .. " disk(s).")
          or tostring(err), result and "ok" or "warn")
      end,
    },
  }
end

--- Run the manager until q.
-- @tparam table connection From pkgserver_client.connect.
function pkgserver_manager.run(connection)
  local state = { call = connection.call, describe = connection.describe }
  local last = nil
  function state.load()
    local overview, err = connection.call("overview")
    if overview then
      last = overview
    end
    return overview, err
  end
  local first, err = state.load()
  import("tab_app").run({
    title = function() return "Package server " .. ui.GLYPHS.dot .. " " .. connection.describe end,
    right = function()
      return last and (last.storage == "disks" and "disks first" or "computer first") or nil
    end,
    tabs = { packages_tab(state), disks_tab(state) },
    message = first and first.problem or err,
    message_role = (first and first.problem) and "warn" or (err and "error") or nil,
  })
end

return pkgserver_manager

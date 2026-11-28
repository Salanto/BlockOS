--- The package server manager: one full-screen tool (like dsa) for the packages this
-- computer serves and the disks they are on. Keyboard first (the mouse also works):
-- 1-2 switch tabs, letters act on the selected row. Anyone may look; changes need an
-- administrator.
-- @module pkgserver_manager

local ui = import("ui")
local pkg = import("pkg")
local repo = import("repo")
local config = import("config")

local pkgserver_manager = {}

-- Columns of the packages tab (the last one takes what is left).
local NAME_WIDTH = 18
local VERSION_WIDTH = 8
local PLACE_WIDTH = 9

local function is_admin()
  return blockos.user and blockos.user.is_admin
end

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

-- A short name for a place: "disk2", or "computer" for the computer's own disk.
local function place_name(root)
  if root == repo.computer_root() then
    return "computer"
  end
  return fs.getName(root)
end

-- Run a change only for administrators; the result goes to the message line.
local function admin_action(app, fn)
  if not is_admin() then
    app.set_message("Only administrators can change the package server.", "warn")
    return
  end
  local text, role = fn()
  repo.check_storage() -- labels and the warning follow every change
  if text then
    app.set_message(text, role or "ok")
  end
end

------------------------------------------------------------------------------
-- Packages tab
------------------------------------------------------------------------------

local function load_packages()
  local rules = repo.rules()
  local rows = {}
  for name, meta in pairs(repo.scan()) do
    local rule = rules[name]
    rows[#rows + 1] = {
      name = name,
      version = meta.version or "?",
      root = meta.root,
      groups = rule and rule.groups or nil,
    }
  end
  table.sort(rows, function(a, b) return a.name < b.name end)
  return rows
end

local function describe_package(row)
  return ui.pad(row.name, NAME_WIDTH) .. " " .. ui.pad(row.version, VERSION_WIDTH) .. " "
    .. ui.pad(place_name(row.root), PLACE_WIDTH) .. " "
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

local function import_packages()
  local choice = ui.menu({
    title = "Import packages",
    items = { "Latest release (GitHub)", "A release tag (GitHub)",
      "Package disk in a drive", "Cancel" },
  })
  local source
  if choice == 1 then
    source = pkg.github_source()
  elseif choice == 2 then
    local answers = ui.form("Import a release", { { label = "Tag: ", default = "v" } })
    if not answers then
      return nil
    end
    source = pkg.github_source(answers[1])
  elseif choice == 3 then
    local dir = repo.find_package_disk()
    if not dir then
      return "No package disk found in an attached drive.", "warn"
    end
    source = pkg.disk_source(dir)
  else
    return nil
  end
  local stored, failed = on_clear_screen(function()
    ui.title("Importing from " .. source.describe())
    return repo.import(source, ui.print)
  end)
  if not stored then
    return tostring(failed), "error"
  end
  if failed > 0 then
    return "Stored " .. stored .. " package(s), " .. failed .. " failed.", "warn"
  end
  return "Stored " .. stored .. " package(s)."
end

local function move_package(row)
  local roots = repo.roots()
  local items = {}
  for index, root in ipairs(roots) do
    items[index] = place_name(root) .. "  " .. kilobytes(repo.free(root)) .. " free"
  end
  items[#items + 1] = "Cancel"
  local choice = ui.menu({ title = "Move " .. row.name .. " to", items = items })
  local root = roots[choice]
  if not root or root == row.root then
    return nil
  end
  local ok, err = repo.move(row.name, root)
  if not ok then
    return err, "warn"
  end
  if root == repo.computer_root() and repo.prefers_disks() then
    return "Moved " .. row.name .. "; disks are preferred, so it goes back to a disk with room.",
      "warn"
  end
  return "Moved " .. row.name .. " to " .. place_name(root) .. "."
end

local function packages_tab()
  return {
    title = "Packages",
    load = load_packages,
    describe = describe_package,
    role = function(row) return row.groups and "warn" or nil end,
    hints = { { "i", "Import" }, { "a", "Allow" }, { "p", "Public" }, { "m", "Move" },
      { "d", "Remove" } },
    rowless = { i = true },
    keys = {
      i = function(_, app)
        admin_action(app, import_packages)
      end,
      a = function(row, app)
        admin_action(app, function()
          local groups = pick_groups(row)
          if not groups then
            return nil
          end
          repo.set_rule(row.name, groups)
          if #groups == 0 then
            return row.name .. " is public."
          end
          return row.name .. " is limited to " .. table.concat(groups, ", ") .. "."
        end)
      end,
      p = function(row, app)
        admin_action(app, function()
          repo.set_rule(row.name, nil)
          return row.name .. " is public."
        end)
      end,
      m = function(row, app)
        admin_action(app, function() return move_package(row) end)
      end,
      d = function(row, app)
        admin_action(app, function()
          if not ui.confirm("Remove " .. row.name .. " from this server?") then
            return nil
          end
          local ok, err = repo.remove(row.name)
          return ok and ("Removed " .. row.name .. ".") or err, ok and "ok" or "warn"
        end)
      end,
    },
  }
end

------------------------------------------------------------------------------
-- Disks tab
------------------------------------------------------------------------------

local function load_disks()
  local by_root = repo.packages_by_root()
  local drives = {}
  for _, found in ipairs(repo.disks()) do
    drives[found.root] = found.drive
  end
  local disk_api = import("diskstore").env.disk
  local rows = {}
  for _, root in ipairs(repo.roots()) do
    local drive = drives[root]
    rows[#rows + 1] = {
      root = root,
      drive = drive,
      label = drive and disk_api.getLabel(drive) or nil,
      free = repo.free(root),
      names = by_root[root] or {},
    }
  end
  return rows
end

local function describe_disk(row)
  local where = place_name(row.root) .. (row.drive and (" (" .. row.drive .. ")") or "")
  return ui.pad(where, 20) .. " " .. ui.pad(kilobytes(row.free), 7) .. " " .. #row.names
    .. ": " .. table.concat(row.names, ", ")
end

local function view_disk(row)
  on_clear_screen(function()
    ui.title(place_name(row.root) .. (row.drive and (" in " .. row.drive) or ""))
    if row.label then
      ui.field("Label", row.label)
    end
    ui.field("Mounted at", row.root)
    ui.field("Free", kilobytes(row.free))
    ui.print("")
    if #row.names == 0 then
      ui.print("No packages here.", "dim")
    else
      ui.print(table.concat(row.names, ", "))
    end
  end)
end

local function toggle_storage()
  local wanted = repo.prefers_disks() and "computer" or "disks"
  config.set(repo.STORAGE_SETTING, wanted)
  local moved, problem = repo.check_storage()
  if problem then
    return problem, "warn"
  end
  local text = wanted == "disks" and "Disks first now." or "The computer first now."
  if moved > 0 then
    text = text .. " Moved " .. moved .. " package(s) to disks."
  end
  return text
end

local function disks_tab()
  return {
    title = "Disks",
    load = load_disks,
    describe = describe_disk,
    role = function(row)
      if row.root == repo.computer_root() then
        return "dim"
      end
      return row.free < 4096 and "warn" or nil
    end,
    hints = { { "v", "View" }, { "s", "Store first" }, { "l", "Label" } },
    rowless = { s = true, l = true },
    keys = {
      v = function(row)
        view_disk(row)
      end,
      s = function(_, app)
        admin_action(app, toggle_storage)
      end,
      l = function(_, app)
        admin_action(app, function()
          return "Relabelled " .. repo.label_disks() .. " disk(s)."
        end)
      end,
    },
  }
end

--- Run the manager until q.
function pkgserver_manager.run()
  local problem = repo.storage_problem()
  import("tab_app").run({
    title = "Package server",
    right = function() return repo.prefers_disks() and "disks first" or "computer first" end,
    tabs = { packages_tab(), disks_tab() },
    message = problem,
    message_role = problem and "warn" or nil,
  })
end

return pkgserver_manager

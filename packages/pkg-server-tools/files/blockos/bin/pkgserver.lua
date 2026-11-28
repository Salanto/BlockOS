-- pkgserver: manage the packages this computer serves.
--
--   pkgserver                             the manager (full screen, like dsa)
--   pkgserver status                      drives, free space and packages
--   pkgserver disks                       each disk and the packages on it
--   pkgserver import --disk | --tag <tag> | --latest
--   pkgserver allow <name> <group...>     restrict a package to groups
--   pkgserver public <name>               make a package public again
--   pkgserver remove <name>               stop serving a package
--   pkgserver storage [computer|disks]    where packages go first (disks: moved off
--                                         the computer whenever a disk has room)
local args = { ... }
local ui = blockos.ui
local pkg = blockos.pkg
local config = import("config")
local repo = import("repo")

local function print_usage()
  print("Usage: pkgserver (the manager) | status | disks")
  print("       pkgserver import --disk | --tag <tag> | --latest")
  print("       pkgserver allow <name> <group...> | public <name>")
  print("       pkgserver remove <name>")
  print("       pkgserver storage [computer|disks]")
end

-- Move what can go to disks now, relabel the disks and say what is left to fix.
local function check_storage()
  local moved, problem = repo.check_storage()
  if moved > 0 then
    ui.print("Moved " .. moved .. " package(s) from the computer to disks.", "ok")
  end
  if problem then
    ui.print(problem, "warn")
  end
end

local function show_storage()
  if repo.prefers_disks() then
    print("Packages go to disks first, the computer only when every disk is full.")
  else
    print("Packages go to the computer first, disks when it is full.")
  end
end

local function set_storage(choice)
  if not repo.STORAGE_CHOICES[choice] then
    print_usage()
    return
  end
  config.set(repo.STORAGE_SETTING, choice)
  show_storage()
  check_storage()
end

local function is_admin()
  if blockos.user and blockos.user.is_admin then
    return true
  end
  ui.print("Only administrators can change the package server.", "error")
  return false
end

-- Groups in `names` that no longer exist in the domain; nil if not checkable.
local function find_unknown_groups(names)
  local found, domain = pcall(import, "domain")
  if not found then
    return nil
  end
  return domain.find_unknown(names)
end

-- A rule naming only deleted groups hides the package from everyone but
-- domain admins, so point such groups out.
local function warn_unknown_groups(rules)
  for name, rule in pairs(rules) do
    local unknown = find_unknown_groups(rule.groups)
    if unknown and #unknown > 0 then
      ui.print(name .. ": group(s) no longer in the domain: " .. table.concat(unknown, ", "),
        "warn")
    end
  end
end

local function allow(name, groups)
  local unknown = find_unknown_groups(groups)
  if unknown and #unknown > 0 then
    ui.print("No such group in the domain: " .. table.concat(unknown, ", "), "error")
    return
  end
  repo.set_rule(name, groups)
  ui.print(name .. " is now limited to: " .. table.concat(groups, ", "), "ok")
end

-- "disk2 (drive_3)", "/var (computer)"
local function describe_place(root, drives)
  if root == repo.computer_root() then
    return root .. " (computer)"
  end
  return drives[root] and (root .. " (" .. drives[root] .. ")") or root
end

local function drive_names()
  local drives = {}
  for _, found in ipairs(repo.disks()) do
    drives[found.root] = found.drive
  end
  return drives
end

local function show_status()
  local drives = drive_names()
  local by_root = repo.packages_by_root()
  local rows = {}
  for _, root in ipairs(repo.roots()) do
    rows[#rows + 1] = {
      root = describe_place(root, drives),
      free = string.format("%.0fKB", repo.free(root) / 1024),
      count = #(by_root[root] or {}),
    }
  end
  show_storage()
  ui.title("Drives")
  ui.table({ { title = "DRIVE", key = "root" }, { title = "FREE", key = "free" },
    { title = "PACKAGES", key = "count" } }, rows)

  local rules = repo.rules()
  local packages = {}
  for name, meta in pairs(repo.scan()) do
    local rule = rules[name]
    packages[#packages + 1] = {
      name = name,
      version = meta.version,
      drive = meta.root == repo.computer_root() and "computer" or fs.getName(meta.root),
      access = rule and table.concat(rule.groups, ", ") or "public",
    }
  end
  table.sort(packages, function(a, b) return a.name < b.name end)
  print()
  ui.title("Packages")
  ui.table({
    { title = "PACKAGE", key = "name" },
    { title = "VERSION", key = "version" },
    { title = "DRIVE", key = "drive" },
    { title = "ACCESS", key = "access" },
  }, packages, function(row) return row.access == "public" and "text" or "warn" end)
  warn_unknown_groups(rules)
  local problem = repo.storage_problem()
  if problem then
    ui.print(problem, "warn")
  end
end

-- Each place with its label and the packages on it.
local function show_disks()
  local drives = drive_names()
  local by_root = repo.packages_by_root()
  local disk_api = import("diskstore").env.disk
  for _, root in ipairs(repo.roots()) do
    ui.title(describe_place(root, drives))
    local label = drives[root] and disk_api.getLabel(drives[root])
    if label then
      ui.field("Label", label)
    end
    ui.field("Free", string.format("%.0fKB", repo.free(root) / 1024))
    local names = by_root[root] or {}
    ui.print(#names > 0 and table.concat(names, ", ") or "No packages.",
      #names > 0 and "text" or "dim")
    print()
  end
end

local function import_packages(flag, tag)
  local source
  if flag == "--disk" then
    local dir = repo.find_package_disk()
    if not dir then
      ui.print("No package disk found in an attached drive.", "error")
      return
    end
    source = pkg.disk_source(dir)
  elseif flag == "--tag" and tag then
    source = pkg.github_source(tag)
  elseif flag == "--latest" then
    source = pkg.github_source()
  else
    print_usage()
    return
  end
  local stored, err = repo.import(source, ui.print)
  if not stored then
    ui.print(err, "error")
    return
  end
  check_storage()
end

local function remove_package(name)
  local ok, err = repo.remove(name)
  if not ok then
    ui.print(err, "error")
    return
  end
  ui.print("Removed " .. name .. ".", "ok")
  check_storage()
end

local command = args[1]
if command == nil then
  import("pkgserver_manager").run()
elseif command == "status" then
  show_status()
elseif command == "disks" then
  show_disks()
elseif command == "storage" and args[2] == nil then
  show_storage()
elseif not is_admin() then
  return
elseif command == "import" then
  import_packages(args[2], args[3])
elseif command == "allow" and args[3] then
  allow(args[2], { table.unpack(args, 3) })
elseif command == "public" and args[2] then
  repo.set_rule(args[2], nil)
  ui.print(args[2] .. " is now public.", "ok")
elseif command == "remove" and args[2] then
  remove_package(args[2])
elseif command == "storage" then
  set_storage(args[2])
else
  print_usage()
end

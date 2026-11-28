-- pkgserver: manage a package server, from the server itself or any other computer.
--
--   pkgserver                             the manager (full screen, like dsa)
--   pkgserver status                      places, free space and packages
--   pkgserver disks                       each disk and the packages on it
--   pkgserver import --disk | --tag <tag> | --latest
--   pkgserver allow <name> <group...>     restrict a package to groups
--   pkgserver public <name>               make a package public again
--   pkgserver remove <name>               stop serving a package
--   pkgserver storage [computer|disks]    where packages go first (disks: moved off
--                                         the computer whenever a disk has room)
--   --server <name>                       manage that server (default: this computer
--                                         when it is one, else the one pkg uses)
-- In a domain the server only takes changes from domain admins.
local ui = blockos.ui

local function print_usage()
  print("Usage: pkgserver [--server <name>]  (the manager)")
  print("       pkgserver status | disks")
  print("       pkgserver import --disk | --tag <tag> | --latest")
  print("       pkgserver allow <name> <group...> | public <name>")
  print("       pkgserver remove <name>")
  print("       pkgserver storage [computer|disks]")
end

-- Split off --server <name> / --server=<name>.
local function parse(words)
  local args, server = {}, nil
  local index = 1
  while index <= #words do
    local word = words[index]
    local inline = word:match("^%-%-server=(.+)$")
    if inline then
      server = inline
    elseif word == "--server" then
      index = index + 1
      server = words[index]
    else
      args[#args + 1] = word
    end
    index = index + 1
  end
  return args, server
end

local args, server_name = parse({ ... })
local connection, connect_error = import("pkgserver_client").connect(server_name)
if not connection then
  ui.print(connect_error, "error")
  return
end
local call = connection.call

local function kilobytes(bytes)
  return string.format("%.0fKB", bytes / 1024)
end

-- Show the storage warning, if there is one now.
local function show_problem()
  local overview = call("overview")
  if overview and overview.problem then
    ui.print(overview.problem, "warn")
  end
end

-- Run a change and report it; failures raise, so scripts notice.
local function change(op, op_args, success)
  local result, err = call(op, op_args)
  if not result then
    error(tostring(err), 0)
  end
  ui.print(success, "ok")
  show_problem()
  return result
end

local function describe_storage(storage)
  if storage == "disks" then
    return "Packages go to disks first, the computer only when every disk is full."
  end
  return "Packages go to the computer first, disks when it is full."
end

local function load_overview()
  local overview, err = call("overview")
  if not overview then
    error(tostring(err), 0)
  end
  return overview
end

-- Groups in `names` that no longer exist in the domain; nil if not checkable.
local function find_unknown_groups(names)
  local found, domain = pcall(import, "domain")
  if not found then
    return nil
  end
  return domain.find_unknown(names)
end

local function show_status()
  local overview = load_overview()
  ui.print("Package server: " .. connection.describe, "dim")
  print(describe_storage(overview.storage))
  local rows = {}
  for _, place in ipairs(overview.places) do
    rows[#rows + 1] = {
      place = place.name .. (place.drive and (" (" .. place.drive .. ")") or ""),
      free = kilobytes(place.free),
      count = #place.packages,
    }
  end
  ui.title("Places")
  ui.table({ { title = "PLACE", key = "place" }, { title = "FREE", key = "free" },
    { title = "PACKAGES", key = "count" } }, rows)
  print()
  ui.title("Packages")
  ui.table({
    { title = "PACKAGE", key = "name" },
    { title = "VERSION", key = "version" },
    { title = "PLACE", key = "place" },
    { title = "ACCESS", key = function(row)
      return row.groups and table.concat(row.groups, ", ") or "public"
    end },
  }, overview.packages, function(row) return row.groups and "warn" or "text" end)
  for _, row in ipairs(overview.packages) do
    local unknown = row.groups and find_unknown_groups(row.groups)
    if unknown and #unknown > 0 then
      ui.print(row.name .. ": group(s) no longer in the domain: " .. table.concat(unknown, ", "),
        "warn")
    end
  end
  if overview.problem then
    ui.print(overview.problem, "warn")
  end
end

local function show_disks()
  local overview = load_overview()
  for _, place in ipairs(overview.places) do
    ui.title(place.name .. (place.drive and (" (" .. place.drive .. ")") or ""))
    if place.label then
      ui.field("Label", place.label)
    end
    ui.field("Free", kilobytes(place.free))
    local names = place.packages
    ui.print(#names > 0 and table.concat(names, ", ") or "No packages.",
      #names > 0 and "text" or "dim")
    print()
  end
end

local function import_packages(flag, tag)
  local import_args
  if flag == "--disk" then
    import_args = { from = "disk" }
  elseif flag == "--tag" and tag then
    import_args = { from = "tag", tag = tag }
  elseif flag == "--latest" then
    import_args = { from = "latest" }
  else
    print_usage()
    return
  end
  ui.print("Importing on " .. connection.describe .. "...", "dim")
  local result, err = call("import", import_args)
  if not result then
    error(tostring(err), 0)
  end
  for _, line in ipairs(result.log or {}) do
    ui.print(line)
  end
  ui.print("Stored " .. result.stored .. " package(s)"
    .. (result.failed > 0 and (", " .. result.failed .. " failed.") or "."),
    result.failed > 0 and "warn" or "ok")
  show_problem()
end

local function allow(name, groups)
  local unknown = find_unknown_groups(groups)
  if unknown and #unknown > 0 then
    error("No such group in the domain: " .. table.concat(unknown, ", "), 0)
  end
  change("rule_set", { name = name, groups = groups },
    name .. " is now limited to: " .. table.concat(groups, ", "))
end

local command = args[1]
if command == nil then
  import("pkgserver_manager").run(connection)
elseif command == "status" then
  show_status()
elseif command == "disks" then
  show_disks()
elseif command == "storage" and args[2] == nil then
  print(describe_storage(load_overview().storage))
elseif command == "storage" and (args[2] == "computer" or args[2] == "disks") then
  change("storage_set", { storage = args[2] }, describe_storage(args[2]))
elseif command == "import" then
  import_packages(args[2], args[3])
elseif command == "allow" and args[3] then
  allow(args[2], { table.unpack(args, 3) })
elseif command == "public" and args[2] then
  change("rule_set", { name = args[2] }, args[2] .. " is now public.")
elseif command == "remove" and args[2] then
  change("remove", { name = args[2] }, "Removed " .. args[2] .. ".")
else
  print_usage()
end

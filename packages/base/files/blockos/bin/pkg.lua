-- pkg: packages on this computer and in the server's store.
--
--   pkg                      installed packages, and updates waiting in the store
--   pkg available            every package in the store
--   pkg update               bring this computer in line with its roles now
--   pkg install <name...>    install packages here too (admins)
--   pkg import               the server downloads the latest release (admins)
--
-- What a computer runs normally comes from its roles (domain role ...); pkg install is
-- for trying something on one computer.

local args = { ... }
local installer = import("installer")
local updater = import("updater")

local function fail(message)
  printError(tostring(message))
end

local function is_admin()
  return blockos.user and blockos.user.is_admin
end

local function show_installed()
  local index = updater.env.call("index", {})
  local installed = installer.installed()
  local names = {}
  for name in pairs(installed) do
    names[#names + 1] = name
  end
  table.sort(names)
  for _, name in ipairs(names) do
    local version = installed[name].manifest.version
    local available = index and index.packages[name]
    local note = (available and available.version ~= version)
      and ("  (" .. available.version .. " waiting: pkg update)") or ""
    print(string.format("%-24s %s%s", name, version, note))
  end
  if not index then
    print("(the server's store could not be reached)")
  end
end

local function show_available()
  local index, err = updater.env.call("index", {})
  if not index then
    return fail(err)
  end
  print("Store: release " .. tostring(index.version))
  local names = {}
  for name in pairs(index.packages) do
    names[#names + 1] = name
  end
  table.sort(names)
  for _, name in ipairs(names) do
    local entry = index.packages[name]
    print(string.format("%-24s %s", name, entry.description or ""))
  end
end

local command = args[1]
if command == nil then
  show_installed()
elseif command == "available" then
  show_available()
elseif command == "update" then
  local changes, err = updater.run()
  if not changes then
    return fail(err)
  end
  if #changes == 0 then
    print("Everything is up to date.")
    return
  end
  for _, change in ipairs(changes) do
    print("Installed " .. change.name .. " " .. tostring(change.to))
  end
  print("Restart the computer (or log out) to run the new version.")
  blockos.restart_after_logout = true
elseif command == "install" and args[2] then
  if not is_admin() then
    return fail("only admins may install packages by hand (computer roles install the rest)")
  end
  local changes, err = updater.run({ table.unpack(args, 2) })
  if not changes then
    return fail(err)
  end
  print("Installed: " .. (#changes > 0 and #changes .. " package(s)" or "nothing new") .. ".")
  if #changes > 0 then
    blockos.restart_after_logout = true
    print("They start after you log out.")
  end
elseif command == "import" then
  local result, err = updater.env.call("import", {})
  if not result then
    return fail(err)
  end
  print("Store now at release " .. tostring(result.version) .. "; updated: "
    .. (#result.updated > 0 and table.concat(result.updated, ", ") or "nothing") .. ".")
else
  print("Usage: pkg [available | update | install <name...> | import]")
end

-- BlockOS install. Every computer starts with:
--
--   wget run https://github.com/Salanto/BlockOS/releases/latest/download/install.lua
--
-- It asks one question:
--   server  download the latest release from GitHub, keep every package in the store
--           (var/blockos-repo) for the other computers, install base + server
--   join    find the domain's server over rednet and install base from it (nothing but
--           this script comes from the web)
-- Then it reboots into the login screen, where the server is set up or the computer
-- joins. Running it again over an installed computer repairs it (reinstalls the base).
--
-- The install itself is the base package's own installer, loaded from the downloaded
-- package, so this script holds no install logic. It does repeat two protocol names
-- and the message envelope (see wire.lua): it runs before any BlockOS module exists.
--
-- Options (for tests and scripts): --server | --join, --from <dir> (read a release from
-- a folder instead of GitHub), --prefix <dir> (install below it), --no-reboot.

local RELEASE_URL = "https://github.com/Salanto/BlockOS/releases/latest/download/"
local DOMAIN_PROTOCOL = "blockos.domain"
local PKG_PROTOCOL = "blockos.pkg"

local options = { prefix = "" }
do
  local args, index = { ... }, 1
  while index <= #args do
    local word = args[index]
    if word == "--server" or word == "--join" then
      options.mode = word:sub(3)
    elseif word == "--from" or word == "--prefix" then
      options[word:sub(3)] = args[index + 1]
      index = index + 1
    elseif word == "--no-reboot" then
      options.no_reboot = true
    end
    index = index + 1
  end
end

local function fail(message)
  error(message, 0)
end

-- Adler-32, as pkg.sum: tells a whole download from a broken one.
local function sum(data)
  local a, b = 1, 0
  for index = 1, #data do
    a = (a + data:byte(index)) % 65521
    b = (b + a) % 65521
  end
  return b * 65536 + a
end

------------------------------------------------------------------------------
-- Getting packages: from a release (GitHub or a folder), or from the server
------------------------------------------------------------------------------

local function release_get(name)
  if options.from then
    local handle = fs.open(fs.combine(options.from, name), "rb")
    if not handle then
      return nil, "no " .. name .. " in " .. options.from
    end
    local data = handle.readAll()
    handle.close()
    return data
  end
  local response, err = http.get(RELEASE_URL .. name, nil, true)
  if not response then
    return nil, tostring(err)
  end
  local data = response.readAll()
  response.close()
  return data
end

-- One request to the server (the wire envelope by hand; see the header).
local function server_call(server_id, op, call_args)
  local id = "install-" .. os.getComputerID() .. "-" .. math.random(0, 999999)
  for _ = 1, 3 do
    rednet.send(server_id, { v = 1, kind = "request", id = id, op = op, args = call_args },
      PKG_PROTOCOL)
    local timer = os.startTimer(5)
    while true do
      local event, a, b, c = os.pullEvent()
      if event == "timer" and a == timer then
        break
      end
      if event == "rednet_message" and c == PKG_PROTOCOL and type(b) == "table"
        and b.kind == "response" and b.reply_to == id then
        if not b.ok then
          return nil, tostring(b.error)
        end
        return b.result
      end
    end
  end
  return nil, "the server did not answer"
end

local function open_modems()
  local any = false
  for _, name in ipairs(peripheral.getNames()) do
    if peripheral.hasType(name, "modem") then
      rednet.open(name)
      any = true
    end
  end
  return any
end

local function find_server()
  for _ = 1, 2 do -- a lookup can go unanswered
    local id = rednet.lookup(DOMAIN_PROTOCOL)
    if type(id) == "table" then
      id = id[1]
    end
    if id then
      return id
    end
  end
  return nil
end

------------------------------------------------------------------------------
-- Installing with the base package's own installer
------------------------------------------------------------------------------

local function decode(raw, expected_sum, name)
  if expected_sum and sum(raw) ~= expected_sum then
    fail(name .. " did not download whole; try again")
  end
  local bundle = textutils.unserialise(raw)
  if type(bundle) ~= "table" or type(bundle.files) ~= "table" then
    fail(name .. " is not a package")
  end
  return bundle
end

-- import() over the base package's files, in memory.
local function import_from(base)
  local loaded = {}
  local function import(module_name)
    if loaded[module_name] == nil then
      local source = base.files["blockos/lib/" .. module_name .. ".lua"]
      if not source then
        fail("the base package has no module " .. module_name)
      end
      local env = setmetatable({ import = import }, { __index = _G })
      loaded[module_name] = assert(load(source, "=" .. module_name, "t", env))()
      if module_name == "paths" then
        loaded[module_name].prefix = options.prefix
      end
    end
    return loaded[module_name]
  end
  return import
end

local function install(bundles)
  local import = import_from(bundles[1])
  local result, err = import("installer").apply(bundles)
  if not result then
    fail("the install failed: " .. tostring(err))
  end
  return import
end

------------------------------------------------------------------------------
-- The two ways
------------------------------------------------------------------------------

local function as_server()
  print("Downloading the latest release...")
  local index_raw, err = release_get("index.lua")
  if not index_raw then
    fail("could not download the release index: " .. tostring(err))
  end
  local index = textutils.unserialise(index_raw)
  if type(index) ~= "table" or type(index.packages) ~= "table" then
    fail("the release index is broken")
  end
  local raws = {}
  for name, entry in pairs(index.packages) do
    local raw, get_error = release_get(name .. ".pkg")
    if not raw then
      fail(name .. ": " .. tostring(get_error))
    end
    decode(raw, entry.sum, name)
    raws[name] = raw
  end
  if not (raws.base and raws.server) then
    fail("the release has no base or server package")
  end
  local import = install({ decode(raws.base), decode(raws.server) })
  -- Every package goes into the store (see pkg_store), for the other computers.
  local fsx = import("fsx")
  local store_dir = import("paths").top("var/blockos-repo")
  for name, raw in pairs(raws) do
    fsx.write(fs.combine(store_dir, name .. ".pkg"), raw)
  end
  fsx.write_table(fs.combine(store_dir, "index.lua"), index)
  print("Installed BlockOS " .. tostring(index.version) .. " as the server.")
end

local function as_client()
  if not open_modems() then
    fail("this computer needs a modem (wireless or ender) to reach the server")
  end
  print("Looking for the BlockOS server...")
  local server_id = find_server()
  if not server_id then
    fail("no BlockOS server answered; set the server up first, and check modem range")
  end
  local index, err = server_call(server_id, "index", {})
  if not index then
    fail("the server did not send its package list: " .. tostring(err))
  end
  local entry = index.packages and index.packages.base
  if not entry then
    fail("the server has no base package; an admin runs 'pkg import' there")
  end
  local raw
  raw, err = server_call(server_id, "fetch", { name = "base" })
  if not raw then
    fail("could not get the base package: " .. tostring(err))
  end
  install({ decode(raw, entry.sum, "base") })
  print("Installed BlockOS " .. tostring(entry.version) .. " from server #" .. server_id .. ".")
end

local mode = options.mode
if not mode then
  print("BlockOS install")
  print("s  this computer becomes the BlockOS server")
  print("j  join the domain (the server is set up already)")
  write("> ")
  local answer = read()
  mode = (answer == "s" and "server") or (answer == "j" and "join") or nil
  if not mode then
    fail("nothing installed")
  end
end
if mode == "server" then
  as_server()
else
  as_client()
end
if not options.no_reboot then
  print("Restarting...")
  sleep(1)
  os.reboot()
end

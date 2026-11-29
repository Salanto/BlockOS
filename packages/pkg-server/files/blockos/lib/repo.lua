--- Package storage for the package server: the computer first, then disk drives.
--
-- Packages go to the computer's own disk while it has room and spill over to the
-- floppies in attached disk drives (directly or on a wired modem network) when it is
-- full, one disk after the other. The disks are the server's own: it claims every
-- blank floppy (no label, no files) and labels its disks "PKG-<packages>"; disks with
-- anything else on them are never used (diskstore.owned, diskstore.claim). Each package is
-- stored as <root>/blockos-repo/<name>.pkg with a small <name>.meta next to it, so
-- listing packages never has to read whole packages. A drive that disappears just
-- makes its packages unavailable.
--
-- With `blockos.pkg_server.storage` set to "disks" the order turns around: disks first,
-- the computer only when every disk is full. Packages that had to stay on the computer
-- move to a disk as soon as one has room (repo.check_storage), and until then a
-- warning notice says so.
--
-- Access rules (/etc/blockos/pkg-server): { [name] = { groups = { ... } } }.
-- Packages without a rule are public.
-- @module repo

local config = import("config")
local fsx = import("fsx")
local notices = import("notices")
local paths = import("paths")
local pkg = import("pkg")
local rpc = import("rpc")

local repo = {}

local REPO_DIR = "blockos-repo"
local ADMINS = rpc.DOMAIN_ADMINS

--- Room asked for beyond a package and its metadata (writes are atomic: old and new
-- copy exist briefly).
local SPARE_BYTES = 1024

--- Setting: where packages go first ("computer" or "disks").
repo.STORAGE_SETTING = "blockos.pkg_server.storage"
repo.STORAGE_CHOICES = { computer = true, disks = true }
--- Notice key for storage warnings.
repo.NOTICE_KEY = "pkg_server"

config.define(repo.STORAGE_SETTING, {
  description = "Where the package server keeps packages first: computer (disks when it "
    .. "is full) or disks (the computer only when every disk is full).",
  default = "computer",
  type = "string",
})

--- Hardware and domain access (tests replace these).
repo.env = {
  free = nil, -- optional function(root) -> bytes (tests fake full disks)
  capacity = nil, -- optional function(root) -> bytes
  is_joined = function()
    local found, domain = pcall(import, "domain")
    return found and domain.is_joined()
  end,
}

local root_override = nil -- { disks = { ... }, computer = path|nil } (tests)
local scan_cache, scan_at, scan_roots = nil, nil, nil -- the last scan (see repo.scan)

--- Use these directories instead of the mounted drives (tests).
-- @tparam {string...}|nil disks Stand-ins for disk drives; nil uses the real ones.
-- @tparam[opt] string computer Stand-in for the computer's own disk.
function repo.set_roots(disks, computer)
  root_override = disks and { disks = disks, computer = computer } or nil
  scan_cache = nil
end

--- Are disks preferred over the computer?
-- @treturn boolean
function repo.prefers_disks()
  return config.get_system(repo.STORAGE_SETTING) == "disks"
end

--- The computer's own place (the folder above its blockos-repo).
-- @treturn string|nil
function repo.computer_root()
  if root_override then
    return root_override.computer
  end
  return "/" .. fs.combine(paths.top("var"), "")
end

--- The disks in attached drives right now, sorted.
-- @treturn {table...} { root = "/disk2", drive = peripheral name (nil for test stand-ins) }
function repo.disks()
  local disks = {}
  if root_override then
    for _, root in ipairs(root_override.disks) do
      if fs.exists(root) then
        disks[#disks + 1] = { root = root }
      end
    end
    return disks
  end
  for _, found in ipairs(import("diskstore").owned(repo.owner())) do
    disks[#disks + 1] = { root = found.path, drive = found.drive }
  end
  return disks
end

--- The package server's claim on disks (diskstore.owned/claim): its labels, and its
-- folder for disks it used before labels were exclusive.
-- @treturn table { prefixes, folder }
function repo.owner()
  return { prefixes = { repo.LABEL_PREFIX, repo.OLD_LABEL_PREFIX }, folder = REPO_DIR }
end

--- Claim every blank disk (no label, no files) for packages: it gets the package
-- folder and the label "PKG-empty". Disks with anything else on them stay alone.
-- @treturn number Disks claimed.
function repo.claim_disks()
  if root_override then
    return 0
  end
  return import("diskstore").claim(repo.owner(), function()
    return repo.label_for({})
  end)
end

--- The mount paths of repo.disks().
-- @treturn {string...}
function repo.disk_roots()
  local roots = {}
  for index, found in ipairs(repo.disks()) do
    roots[index] = found.root
  end
  return roots
end

--- Directories packages are stored under, in the order they are filled: this
-- computer, then every disk (or the other way round when disks are preferred).
-- @treturn {string...}
function repo.roots()
  local roots = repo.disk_roots()
  local computer = repo.computer_root()
  if not computer then
    return roots
  end
  if repo.prefers_disks() then
    roots[#roots + 1] = computer
  else
    table.insert(roots, 1, computer)
  end
  return roots
end

--- Free bytes at a place (the nearest folder that exists).
-- @tparam string root
-- @treturn number
function repo.free(root)
  if repo.env.free then
    return repo.env.free(root)
  end
  local existing = fs.combine(root, "")
  while existing ~= "" and not fs.exists(existing) do
    existing = fs.getDir(existing)
  end
  return fs.getFreeSpace(existing == "" and "/" or existing)
end

--- How big the drive under a place is, when CC can tell.
-- @tparam string root
-- @treturn number|nil bytes
function repo.capacity(root)
  if repo.env.capacity then
    return repo.env.capacity(root)
  end
  local existing = fs.combine(root, "")
  while existing ~= "" and not fs.exists(existing) do
    existing = fs.getDir(existing)
  end
  local ok, capacity = pcall(fs.getCapacity, existing == "" and "/" or existing)
  return ok and capacity or nil
end

local function repo_dir(root)
  return fs.combine(root, REPO_DIR)
end

-- Where a transaction that moves packages keeps its journal (fsx.transaction).
local function journal_path()
  return paths.top("var/blockos-repo.journal")
end

--- How long a scan of the drives is reused (packages change only through store, which
-- forgets it; a floppy taken out or put in is noticed at once).
repo.SCAN_SECONDS = 30

local function copy_scan(found)
  local copy = {}
  for name, meta in pairs(found) do
    local entry = {}
    for key, value in pairs(meta) do
      entry[key] = value
    end
    copy[name] = entry
  end
  return copy
end

-- The drives present right now, as one text (to notice a floppy taken out or put in).
local function roots_now()
  local present = {}
  for _, root in ipairs(repo.roots()) do
    if fs.exists(root) then
      present[#present + 1] = root
    end
  end
  return table.concat(present, "|")
end

--- All stored packages.
-- @treturn table { [name] = { root, version, size, sum, depends, optional, exclusive } }
function repo.scan()
  local roots = roots_now()
  if scan_cache and roots == scan_roots and os.clock() - scan_at < repo.SCAN_SECONDS then
    return copy_scan(scan_cache)
  end
  fsx.recover(journal_path()) -- a move a crash cut off is finished (or undone) first
  scan_roots = roots
  local found = {}
  for _, root in ipairs(repo.roots()) do
    local dir = repo_dir(root)
    if fs.exists(dir) then
      for _, file in ipairs(fs.list(dir)) do
        local name = file:match("^(.-)%.meta$")
        local meta = name and fsx.read_table(fs.combine(dir, file))
        if meta and not found[name] then
          meta.root = root
          found[name] = meta
        end
      end
    end
  end
  scan_cache, scan_at = found, os.clock()
  return copy_scan(found)
end

-- The .meta goes first: a package is listed by its .meta, so a crash in between
-- leaves an unlisted .pkg, never a listed package that cannot be read.
local function remove_copy(root, name)
  for _, extension in ipairs({ ".meta", ".pkg" }) do
    local path = fs.combine(repo_dir(root), name .. extension)
    if fs.exists(path) then
      fs.delete(path)
    end
  end
end

local function remove_everywhere(name)
  for _, root in ipairs(repo.roots()) do
    remove_copy(root, name)
  end
end

-- Put a package's two files at `root` and remove every other copy, as one transaction:
-- a crash leaves the old copy or the new one, never half of each or none.
local function place_copy(name, root, raw, meta_text)
  local transaction = fsx.transaction(journal_path())
  local dir = repo_dir(root)
  transaction.write(fs.combine(dir, name .. ".pkg"), raw)
  transaction.write(fs.combine(dir, name .. ".meta"), meta_text)
  for _, other in ipairs(repo.roots()) do
    if other ~= root then
      transaction.delete(fs.combine(repo_dir(other), name .. ".meta"))
      transaction.delete(fs.combine(repo_dir(other), name .. ".pkg"))
    end
  end
  scan_cache = nil
  return transaction.commit()
end

-- The first place (in fill order) with room for a package, other than `skip`.
local function first_root_with_room(needed, skip)
  for _, root in ipairs(repo.roots()) do
    if root ~= skip and repo.free(root) >= needed then
      return root
    end
  end
  return nil
end

--- Store a package (replacing any older copy): on this computer while it has room,
-- else on the first disk that has.
-- @tparam string raw The .pkg file contents.
-- @treturn[1] table Its metadata.
-- @treturn[2] nil
-- @treturn[2] string error message
function repo.store(raw)
  local bundle, err = pkg.decode(raw)
  if not bundle then
    return nil, err
  end
  local manifest = bundle.manifest
  local meta = {
    name = manifest.name,
    version = manifest.version,
    depends = manifest.depends,
    optional = manifest.optional,
    exclusive = manifest.exclusive,
    kind = manifest.kind,
    description = manifest.description,
    category = manifest.category,
    apps = manifest.apps,
    size = #raw,
    sum = pkg.checksum(raw),
  }
  local meta_text = textutils.serialise(meta)
  -- The old copy stays until the new one is complete (see place_copy), so the room
  -- needed is the whole new package.
  local root = first_root_with_room(#raw + #meta_text + SPARE_BYTES)
  if not root then
    return nil, "no room for " .. manifest.name .. ": add a disk drive with a floppy"
  end
  local placed, place_error = place_copy(manifest.name, root, raw, meta_text)
  if not placed then
    return nil, place_error
  end
  return meta
end

--- @tparam string name
-- @treturn string|nil The package's bytes.
function repo.read(name)
  local meta = repo.scan()[name]
  if not meta then
    return nil
  end
  return fsx.read_raw(fs.combine(repo_dir(meta.root), name .. ".pkg"))
end

--- Stop serving a package and delete it from every drive.
-- @tparam string name
-- @treturn[1] true
-- @treturn[2] nil
-- @treturn[2] string error message
function repo.remove(name)
  if not repo.scan()[name] then
    return nil, "no package named " .. name .. " on this server"
  end
  remove_everywhere(name)
  scan_cache = nil
  if repo.rules()[name] then
    repo.set_rule(name, nil)
  end
  return true
end

--- Move a package to another place (a disk or the computer).
-- @tparam string name
-- @tparam string root One of repo.roots().
-- @treturn[1] true
-- @treturn[2] nil
-- @treturn[2] string error message
function repo.move(name, root)
  local meta = repo.scan()[name]
  if not meta then
    return nil, "no package named " .. name .. " on this server"
  end
  if meta.root == root then
    return true
  end
  local from = repo_dir(meta.root)
  local raw = fsx.read_raw(fs.combine(from, name .. ".pkg"))
  local meta_text = fsx.read_raw(fs.combine(from, name .. ".meta"))
  if not raw or not meta_text then
    return nil, "cannot read " .. name
  end
  if repo.free(root) < #raw + #meta_text + SPARE_BYTES then
    return nil, "not enough room on " .. root
  end
  return place_copy(name, root, raw, meta_text)
end

--- Store every package of a source (an install disk or a GitHub release).
-- @tparam table source A pkg source (pkg.disk_source, pkg.github_source).
-- @tparam[opt] function progress function(message, role)
-- @treturn[1] number Packages stored.
-- @treturn[1] number Packages that failed (each reported through progress).
-- @treturn[2] nil
-- @treturn[2] string error message
function repo.import(source, progress)
  progress = progress or function() end
  local index, err = source.index()
  if not index then
    return nil, err
  end
  local names = {}
  for name in pairs(index.packages) do
    names[#names + 1] = name
  end
  table.sort(names)
  local fetched, packages = pkg.fetch(source, function(message) progress(message, "dim") end,
    names)
  if not fetched then
    return nil, packages
  end
  local stored, failed = 0, 0
  for _, bundle in ipairs(packages) do
    local meta, store_error = repo.store(bundle.raw)
    if meta then
      stored = stored + 1
      progress("Stored " .. meta.name .. " " .. meta.version, "ok")
    else
      failed = failed + 1
      progress(bundle.manifest.name .. ": " .. store_error, "error")
    end
  end
  return stored, failed
end

--- The first drive with a BlockOS package disk (index.lua at the top) in it.
-- @treturn string|nil Its mount path.
function repo.find_package_disk()
  for _, side in ipairs(peripheral.getNames()) do
    if peripheral.hasType(side, "drive") and disk.hasData(side) then
      local mount = "/" .. disk.getMountPath(side)
      if fs.exists(fs.combine(mount, "index.lua")) then
        return mount
      end
    end
  end
  return nil
end

------------------------------------------------------------------------------
-- Preferring disks: moving packages off the computer
------------------------------------------------------------------------------

-- Copy one package from the computer to the first disk with room, then remove it from
-- the computer (copy first: an interrupted move leaves two copies, never none).
local function move_to_disk(computer, name)
  local dir = repo_dir(computer)
  local raw = fsx.read_raw(fs.combine(dir, name .. ".pkg"))
  local meta_text = fsx.read_raw(fs.combine(dir, name .. ".meta"))
  if not raw or not meta_text then
    return false
  end
  local target = first_root_with_room(#raw + #meta_text + SPARE_BYTES, computer)
  if not target then
    return false
  end
  return place_copy(name, target, raw, meta_text) == true
end

--- With disks preferred, move the packages kept on the computer to disks with room.
-- @treturn number Packages moved.
-- @treturn number Packages still on the computer (no disk had room).
function repo.offload()
  local computer = repo.computer_root()
  if not computer or not repo.prefers_disks() or not fs.exists(repo_dir(computer)) then
    return 0, 0
  end
  local found = repo.scan() -- disks come first, so a disk copy wins over the computer's
  local moved, left = 0, 0
  for _, file in ipairs(fs.list(repo_dir(computer))) do
    local name = file:match("^(.-)%.meta$")
    if name and found[name] and found[name].root ~= computer then
      remove_copy(computer, name) -- left over from an interrupted move
    elseif name and move_to_disk(computer, name) then
      moved = moved + 1
    elseif name then
      left = left + 1
    end
  end
  scan_cache = nil
  return moved, left
end

--- What is wrong with where packages are kept, if anything (disks preferred only).
-- @treturn string|nil
function repo.storage_problem()
  if not repo.prefers_disks() then
    return nil
  end
  local computer = repo.computer_root()
  local on_computer = 0
  for _, meta in pairs(repo.scan()) do
    if meta.root == computer then
      on_computer = on_computer + 1
    end
  end
  if #repo.disk_roots() == 0 then
    return "Package server: no floppy in a disk drive, packages are kept on the computer"
  end
  if on_computer > 0 then
    return "Package server: disks are full, " .. on_computer
      .. " package(s) kept on the computer (add an empty floppy)"
  end
  return nil
end

------------------------------------------------------------------------------
-- Disk labels: what a floppy holds, readable on the item in-game
------------------------------------------------------------------------------

--- Labels this server writes start with this; the disks are its own (repo.owner).
repo.LABEL_PREFIX = "PKG-"
--- The prefix older versions wrote: such disks are still the package server's.
repo.OLD_LABEL_PREFIX = "pkgs: "
--- CC:Tweaked keeps at most 32 characters of a disk label.
repo.LABEL_MAX = 32

--- A disk label listing packages, shortened to fit ("PKG-core, net +3").
-- @tparam {string...} names Package names (sorted here).
-- @treturn string
function repo.label_for(names)
  local sorted = { table.unpack(names) }
  table.sort(sorted)
  if #sorted == 0 then
    return repo.LABEL_PREFIX .. "empty"
  end
  for shown = #sorted, 1, -1 do
    local text = repo.LABEL_PREFIX .. table.concat(sorted, ", ", 1, shown)
    if shown < #sorted then
      text = text .. " +" .. (#sorted - shown)
    end
    if #text <= repo.LABEL_MAX then
      return text
    end
  end
  return repo.LABEL_PREFIX .. #sorted .. " packages"
end

--- Packages per place.
-- @treturn table { [root] = { names... } } (sorted)
function repo.packages_by_root()
  local by_root = {}
  for name, meta in pairs(repo.scan()) do
    by_root[meta.root] = by_root[meta.root] or {}
    table.insert(by_root[meta.root], name)
  end
  for _, names in pairs(by_root) do
    table.sort(names)
  end
  return by_root
end

local function is_own_label(label)
  if label == nil or label == "" then
    return true
  end
  return label:sub(1, #repo.LABEL_PREFIX) == repo.LABEL_PREFIX
    or label:sub(1, #repo.OLD_LABEL_PREFIX) == repo.OLD_LABEL_PREFIX
end

--- Label every package disk with what it holds ("PKG-core, net"); older "pkgs: "
-- labels are renamed. A disk a player labelled that already held packages keeps its
-- label.
-- @treturn number Labels changed.
function repo.label_disks()
  local disk_api = import("diskstore").env.disk
  local by_root = repo.packages_by_root()
  local changed = 0
  for _, found in ipairs(repo.disks()) do
    local label = found.drive and disk_api.getLabel(found.drive)
    local is_used = by_root[found.root] or fs.exists(repo_dir(found.root))
    if found.drive and is_used and is_own_label(label) then
      local wanted = repo.label_for(by_root[found.root] or {})
      if wanted ~= label then
        disk_api.setLabel(found.drive, wanted)
        changed = changed + 1
      end
    end
  end
  return changed
end

--- Claim blank disks, move what can go to disks, label the disks and update the
-- warning notice.
-- @treturn number Packages moved.
-- @treturn string|nil The problem left, if any.
function repo.check_storage()
  repo.claim_disks()
  local moved = repo.offload()
  repo.label_disks()
  local problem = repo.storage_problem()
  notices.set(repo.NOTICE_KEY, problem, problem and "warn" or nil)
  return moved, problem
end

------------------------------------------------------------------------------
-- Access rules
------------------------------------------------------------------------------

local function rules_path()
  return paths.top("etc/blockos/pkg-server")
end

local rules_cache = nil

--- @treturn table { [name] = { groups = {...} } } (read once, kept until changed here)
function repo.rules()
  if not rules_cache then
    rules_cache = fsx.read_table(rules_path()) or {}
  end
  return rules_cache
end

--- Restrict a package to groups, or make it public again (groups = nil).
-- @tparam string name
-- @tparam {string...}|nil groups
function repo.set_rule(name, groups)
  local rules = repo.rules()
  if groups and #groups > 0 then
    rules[name] = { groups = groups }
  else
    rules[name] = nil
  end
  fsx.write_table(rules_path(), rules)
  rules_cache = rules
end

local function in_any_group(user_groups, wanted)
  for _, group in ipairs(user_groups or {}) do
    for _, allowed in ipairs(wanted) do
      if group == allowed then
        return true
      end
    end
  end
  return false
end

------------------------------------------------------------------------------
-- Request handlers (protocol "blockos.pkg")
------------------------------------------------------------------------------

--- Argument schemas (see wire.validate).
repo.ARGS = {
  fetch = { name = { type = "string", max = 32 } },
  publish = { raw = "string" },
}

--- @treturn table { [op] = function(request_ctx, args) }
function repo.handlers()
  local handlers = {}

  -- Restricted packages are only listed for users in an allowed group.
  function handlers.index(ctx)
    local rules = repo.rules()
    local user = ctx.token and rpc.require_user(ctx)
    local packages = {}
    for name, meta in pairs(repo.scan()) do
      local rule = rules[name]
      if not rule or (user and in_any_group(user.groups, rule.groups)) then
        meta.root = nil
        packages[name] = meta
      end
    end
    local core = packages.core
    return { version = core and core.version or "?", packages = packages }
  end

  handlers.fetch = rpc.with_args(repo.ARGS.fetch, function(ctx, args)
    local name = args.name
    local rule = repo.rules()[name]
    if rule then
      local user, err = rpc.require_user(ctx, rule.groups)
      if not user then
        return nil, err
      end
    end
    local raw = repo.read(name)
    if not raw then
      return nil, "no package named " .. name .. " on this server"
    end
    return raw
  end)

  handlers.publish = rpc.with_args(repo.ARGS.publish, function(ctx, args)
    local user, err = rpc.require_user(ctx, { ADMINS })
    if not user then
      return nil, err
    end
    local meta, store_error = repo.store(args.raw)
    if not meta then
      return nil, store_error
    end
    repo.check_storage() -- warn at once if it had to go on the computer
    return { name = meta.name, version = meta.version }
  end)

  repo.add_manage_handlers(handlers)
  return handlers
end

------------------------------------------------------------------------------
-- Managing the server from anywhere (pkg-server-tools)
------------------------------------------------------------------------------

--- May this request change the server? In a domain: domain admins and the server's own
-- local admin; without a domain everyone may (friends only).
-- @tparam table ctx Request context ({ token?, local_admin? }).
-- @treturn[1] true
-- @treturn[2] nil
-- @treturn[2] string error message
function repo.require_admin(ctx)
  if ctx.local_admin or not repo.env.is_joined() then
    return true
  end
  local user, err = rpc.require_user(ctx, { ADMINS })
  if not user then
    return nil, err
  end
  return true
end

--- A place's short name: "computer", or the disk's mount name ("disk2").
-- @tparam string root
-- @treturn string
function repo.place_name(root)
  if root == repo.computer_root() then
    return "computer"
  end
  return fs.getName(root)
end

local function root_of_place(place)
  for _, root in ipairs(repo.roots()) do
    if repo.place_name(root) == place then
      return root
    end
  end
  return nil
end

--- Everything the manager shows: where packages go first, each place with its drive,
-- label, free space and packages, and each package with its place and access.
-- @treturn table { storage, problem?, places = { { name, drive?, label?, free, capacity?,
--   is_computer, packages } }, packages = { { name, version, place, groups? } } }
function repo.overview()
  local by_root = repo.packages_by_root()
  local drives = {}
  for _, found in ipairs(repo.disks()) do
    drives[found.root] = found.drive
  end
  local disk_api = import("diskstore").env.disk
  local places = {}
  for _, root in ipairs(repo.roots()) do
    local drive = drives[root]
    places[#places + 1] = {
      name = repo.place_name(root),
      drive = drive,
      label = drive and disk_api.getLabel(drive) or nil,
      free = repo.free(root),
      capacity = repo.capacity(root),
      is_computer = root == repo.computer_root(),
      packages = by_root[root] or {},
    }
  end
  local rules = repo.rules()
  local packages = {}
  for name, meta in pairs(repo.scan()) do
    packages[#packages + 1] = {
      name = name,
      version = meta.version or "?",
      place = repo.place_name(meta.root),
      groups = rules[name] and rules[name].groups or nil,
    }
  end
  table.sort(packages, function(a, b) return a.name < b.name end)
  return {
    storage = repo.prefers_disks() and "disks" or "computer",
    problem = repo.storage_problem(),
    places = places,
    packages = packages,
  }
end

local function import_source(args)
  if args.from == "latest" then
    return pkg.github_source()
  elseif args.from == "tag" and args.tag then
    return pkg.github_source(args.tag)
  elseif args.from == "disk" then
    local dir = repo.find_package_disk()
    if not dir then
      return nil, "no package disk in a drive of the package server"
    end
    return pkg.disk_source(dir)
  end
  return nil, "import from latest, tag (with a tag) or disk"
end

-- The changes, each run after repo.require_admin; labels and the warning follow.
local function manage_operations()
  local ARGS = import("pkg_remote").MANAGE_ARGS
  return {
    rule_set = { ARGS.rule_set, function(args)
      local groups = args.groups
      for _, group in ipairs(groups or {}) do
        if type(group) ~= "string" then
          return nil, "groups must be names"
        end
      end
      repo.set_rule(args.name, groups)
      return true
    end },
    remove = { ARGS.remove, function(args) return repo.remove(args.name) end },
    move = { ARGS.move, function(args)
      local root = root_of_place(args.place)
      if not root then
        return nil, "no place named " .. args.place
      end
      return repo.move(args.name, root)
    end },
    storage_set = { ARGS.storage_set, function(args)
      if not repo.STORAGE_CHOICES[args.storage] then
        return nil, "storage is computer or disks"
      end
      config.set(repo.STORAGE_SETTING, args.storage)
      return true
    end },
    label = { nil, function() return { changed = repo.label_disks() } end },
    import = { ARGS.import, function(args)
      local source, err = import_source(args)
      if not source then
        return nil, err
      end
      local log = {}
      local stored, failed = repo.import(source, function(message, role)
        if role ~= "dim" then
          log[#log + 1] = message
        end
      end)
      if not stored then
        return nil, failed
      end
      return { stored = stored, failed = failed, log = log }
    end },
  }
end

--- Add the management operations to a handler table (see pkg_remote.MANAGE_ARGS).
-- @tparam table handlers
function repo.add_manage_handlers(handlers)
  function handlers.overview()
    return repo.overview()
  end
  for op, operation in pairs(manage_operations()) do
    local schema, apply = operation[1], operation[2]
    local function guarded(ctx, args)
      local ok, err = repo.require_admin(ctx)
      if not ok then
        return nil, err
      end
      local result, apply_error = apply(args or {})
      repo.check_storage()
      if result == nil then
        return nil, apply_error
      end
      return result
    end
    handlers[op] = schema and rpc.with_args(schema, guarded) or guarded
  end
end

return repo

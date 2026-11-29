--- Data kept on disk drives (floppies), spilling from one disk to the next.
--
-- A store keeps named entries (a table each, e.g. one mailbox per user) in a folder
-- on every place it may use: the computer itself (optional) and each disk in an
-- attached drive, directly or through wired modems. A new or grown entry goes to the
-- place it is already on if it still fits, else to the first place with room, and the
-- old copy is removed. A full disk simply means the next one is used.
-- @module diskstore

local fsx = import("fsx")

local diskstore = {}

--- Room kept free on every place (writes are atomic: old and new copy exist briefly).
diskstore.MARGIN = 2048

--- Hardware access (tests replace these).
diskstore.env = {
  peripheral = peripheral,
  disk = disk,
  free = nil, -- optional function(path) -> bytes (tests fake full disks)
}

--- Every drive with a usable disk in it, sorted by mount path (a stable order to fill).
-- BlockOS install and package disks (index.lua at the top) are never used: they are
-- taken out again after installing.
-- @treturn {table...} { path = "/disk2", drive = peripheral name }
function diskstore.drives()
  local drives = {}
  local api, disk_api = diskstore.env.peripheral, diskstore.env.disk
  for _, name in ipairs(api.getNames()) do
    if api.hasType(name, "drive") and disk_api.hasData(name) then
      local path = disk_api.getMountPath(name)
      if path and not fs.exists(fs.combine(path, "index.lua")) then
        drives[#drives + 1] = { path = "/" .. path, drive = name }
      end
    end
  end
  table.sort(drives, function(a, b) return a.path < b.path end)
  return drives
end

------------------------------------------------------------------------------
-- Owned disks: a server keeps its disks for itself, named by a label prefix
------------------------------------------------------------------------------

local function label_of(found)
  local label = found.drive and diskstore.env.disk.getLabel(found.drive)
  if label == "" then
    return nil
  end
  return label
end

local function starts_with_any(label, prefixes)
  for _, prefix in ipairs(prefixes) do
    if label:sub(1, #prefix) == prefix then
      return true
    end
  end
  return false
end

--- Is the disk blank: no label and no files at all?
-- @tparam table found An entry of diskstore.drives().
-- @treturn boolean
function diskstore.is_blank(found)
  return label_of(found) == nil and #fs.list(found.path) == 0
end

--- The disks an owner may use: those with its label, and those already holding its
-- folder (data is never stranded, whatever the disk is called).
-- @tparam table owner { prefixes = { "MAIL-", ... }, folder = "blockos-mail" }
-- @treturn {table...} Entries of diskstore.drives().
function diskstore.owned(owner)
  local owned = {}
  for _, found in ipairs(diskstore.drives()) do
    local label = label_of(found)
    local has_folder = owner.folder and fs.isDir(fs.combine(found.path, owner.folder))
    if has_folder or (label and starts_with_any(label, owner.prefixes)) then
      owned[#owned + 1] = found
    end
  end
  return owned
end

--- The lowest "<prefix><n>" no attached disk is called yet ("MAIL-1", "MAIL-2", ...).
-- @tparam string prefix
-- @treturn string
function diskstore.next_label(prefix)
  local used = {}
  for _, found in ipairs(diskstore.drives()) do
    local label = label_of(found)
    if label and label:sub(1, #prefix) == prefix then
      used[label] = true
    end
  end
  local number = 1
  while used[prefix .. number] do
    number = number + 1
  end
  return prefix .. number
end

--- Claim disks for an owner, so nothing else uses them and players can see what is
-- on them: every blank disk gets the owner's folder and a label, and an unlabelled
-- disk already holding the folder gets a label. Disks with files or a label of their
-- own are never touched.
-- @tparam table owner { prefixes, folder } (see diskstore.owned); the first prefix
--   names new disks
-- @tparam[opt] function label_for function(found) -> label (default
--   diskstore.next_label of the first prefix)
-- @treturn number Disks claimed.
function diskstore.claim(owner, label_for)
  label_for = label_for or function()
    return diskstore.next_label(owner.prefixes[1])
  end
  local claimed = 0
  for _, found in ipairs(diskstore.drives()) do
    local is_blank = diskstore.is_blank(found)
    local holds_folder = owner.folder and fs.isDir(fs.combine(found.path, owner.folder))
    if found.drive and (is_blank or (holds_folder and label_of(found) == nil)) then
      if owner.folder then
        fs.makeDir(fs.combine(found.path, owner.folder))
      end
      diskstore.env.disk.setLabel(found.drive, label_for(found))
      claimed = claimed + 1
    end
  end
  return claimed
end

local function disk_paths(owner)
  local paths = {}
  local found_drives = owner and diskstore.owned(owner) or diskstore.drives()
  for index, found in ipairs(found_drives) do
    paths[index] = found.path
  end
  return paths
end

local function entry_path(place, key)
  return fs.combine(place, key)
end

-- Free bytes where a path is (or would be): the nearest folder that exists.
local function free_at(path)
  if diskstore.env.free then
    return diskstore.env.free(path)
  end
  local existing = fs.combine(path, "")
  while existing ~= "" and not fs.exists(existing) do
    existing = fs.getDir(existing)
  end
  return fs.getFreeSpace(existing == "" and "/" or existing)
end

--- Is there a floppy disk in an attached drive that a store could use?
-- @treturn boolean
function diskstore.has_disk()
  return #disk_paths() > 0
end

--- Open a store.
-- @tparam string folder Folder name on each place, e.g. "blockos-mail".
-- @tparam[opt] table options
--   computer       nil: disks only; "first": the computer before the disks (it spills
--                  to disks when full); "last": disks first, the computer after
--   computer_path  where on the computer (default "/var/<folder>")
--   journal        where a move between disks keeps its journal (default
--                  "/var/<folder>.journal" on the computer; see fsx.transaction)
--   prefixes       label prefixes, e.g. { "MAIL-" }: the store uses only its own disks
--                  (diskstore.owned) and store.claim takes blank ones
-- @treturn table store
function diskstore.open(folder, options)
  options = options or {}
  local store = {}
  local owner = options.prefixes and { prefixes = options.prefixes, folder = folder } or nil
  -- A move between disks is a transaction; one a crash cut off is settled now.
  local journal = options.journal or import("paths").top("var/" .. folder .. ".journal")
  fsx.recover(journal)

  --- Claim every blank disk for this store (only with options.prefixes).
  -- @treturn number Disks claimed.
  function store.claim()
    if not owner then
      return 0
    end
    return diskstore.claim(owner)
  end

  --- Every place the store may use right now, in the order they are filled.
  function store.places()
    local places = {}
    for _, path in ipairs(disk_paths(owner)) do
      places[#places + 1] = fs.combine(path, folder)
    end
    local computer = options.computer_path or fs.combine("/var", folder)
    if options.computer == "first" then
      table.insert(places, 1, computer)
    elseif options.computer == "last" then
      places[#places + 1] = computer
    end
    for index, place in ipairs(places) do
      places[index] = "/" .. fs.combine(place, "")
    end
    return places
  end

  --- Is there anywhere to keep data at all?
  function store.has_place()
    return #store.places() > 0
  end

  -- Where an entry is now, if anywhere.
  local function find(key)
    for _, place in ipairs(store.places()) do
      if fs.exists(entry_path(place, key)) then
        return place
      end
    end
    return nil
  end

  --- Read an entry.
  -- @tparam string key
  -- @treturn table|nil
  function store.read(key)
    local place = find(key)
    return place and fsx.read_table(entry_path(place, key)) or nil
  end

  local function fits(place, size, old_size)
    return free_at(place) + old_size >= size + diskstore.MARGIN
  end

  --- Write an entry where it fits (its current place first).
  -- @tparam string key
  -- @tparam table value
  -- @treturn[1] string The place it went to.
  -- @treturn[2] nil
  -- @treturn[2] string error message
  function store.write(key, value)
    local text = textutils.serialise(value, { compact = true })
    local current = find(key)
    local old_size = current and fs.getSize(entry_path(current, key)) or 0
    local candidates = {}
    if current then
      candidates[1] = current
    end
    for _, place in ipairs(store.places()) do
      if place ~= current then
        candidates[#candidates + 1] = place
      end
    end
    if #candidates == 0 then
      return nil, "no disk: put a floppy disk into an attached disk drive"
    end
    for _, place in ipairs(candidates) do
      local is_current = place == current
      if fits(place, #text, is_current and old_size or 0) then
        local ok
        if current and not is_current then
          -- Moving to another disk: the new copy and removing the old one happen
          -- together, so a crash never leaves two copies (the older one would win).
          local transaction = fsx.transaction(journal)
          transaction.write(entry_path(place, key), text)
          transaction.delete(entry_path(current, key))
          local done, committed = pcall(transaction.commit)
          ok = done and committed
        else
          ok = pcall(fsx.write, entry_path(place, key), text)
        end
        if ok then
          return place
        end
      end
    end
    return nil, "every disk is full: add another disk drive with a floppy"
  end

  --- Remove an entry.
  function store.delete(key)
    local place = find(key)
    if place then
      fs.delete(entry_path(place, key))
    end
    return true
  end

  --- Free bytes over every place, and how many places there are.
  -- @treturn number free
  -- @treturn number places
  function store.free()
    local free, places = 0, store.places()
    for _, place in ipairs(places) do
      local ok, bytes = pcall(free_at, place)
      free = free + (ok and bytes or 0)
    end
    return free, #places
  end

  return store
end

return diskstore

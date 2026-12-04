--- Installing, upgrading and removing packages, all or nothing.
--
-- An install builds the complete new tree in /blockos.new (new packages from their
-- files, kept packages copied from /blockos), checks that every Lua file compiles and
-- that it fits on the disk, then swaps:
--
--   write etc/blockos/swap = "swap"  ->  /blockos -> /blockos.old  ->
--   /blockos.new -> /blockos  ->  write startup.lua if it changed  ->
--   delete /blockos.old and the state
--
-- The loader (startup.lua) finishes these steps when the computer stops half-way; it
-- holds its own copy of the logic, because it must work when /blockos is broken. No
-- old copy is kept after an install: a bad version is fixed by installing another.
-- Installed packages are listed in /blockos/packages.db, inside the tree, so the list
-- always matches the files.
-- @module installer

local fsx = import("fsx")
local paths = import("paths")

local installer = {}

--- CC counts every file as at least this many bytes on disk.
installer.MINIMUM_FILE_BYTES = 500
--- Kept free after an install, so logs and settings still fit.
installer.SPARE_BYTES = 16 * 1024

local function staging()
  return paths.top("blockos.new")
end

local function old_tree()
  return paths.top("blockos.old")
end

local function swap_state()
  return paths.state("swap")
end

local function db_path(root)
  return fs.combine(root, "packages.db")
end

--- The installed packages.
-- @treturn table [name] = { manifest, files = { path... } }
function installer.installed()
  return fsx.read_table(db_path(paths.root())) or {}
end

-- The tree-relative path of a package file ("blockos/lib/x.lua" -> "lib/x.lua"), or
-- nil for a file outside the tree (startup.lua).
local function in_tree(path)
  return path:match("^blockos/(.+)$")
end

-- The final package set: what is installed, plus the new bundles, minus removals.
-- Each entry is { manifest, files = { [path] = content | false } }: false means "copy
-- it from the current tree".
local function plan(bundles, remove)
  local current = installer.installed()
  local final = {}
  for name, entry in pairs(current) do
    if not remove[name] then
      local files = {}
      for _, path in ipairs(entry.files) do
        files[path] = false
      end
      final[name] = { manifest = entry.manifest, files = files }
    end
  end
  for _, bundle in ipairs(bundles) do
    final[bundle.manifest.name] = { manifest = bundle.manifest, files = bundle.files }
  end
  return final
end

local function check_depends(final)
  for name, entry in pairs(final) do
    for dependency in pairs(entry.manifest.depends or {}) do
      if not final[dependency] then
        return nil, name .. " needs " .. dependency
      end
    end
  end
  return true
end

-- Content of every file of the final set ([path] = content), read from the current
-- tree where the plan says so.
local function gather(final)
  local contents, owners = {}, {}
  for name, entry in pairs(final) do
    for path, content in pairs(entry.files) do
      if owners[path] and owners[path] ~= name then
        return nil, path .. " is in both " .. owners[path] .. " and " .. name
      end
      owners[path] = name
      if content == false then
        local inside = in_tree(path)
        content = inside and fsx.read_raw(fs.combine(paths.root(), inside))
          or fsx.read_raw(paths.top(path))
        if not content then
          return nil, path .. " of " .. name .. " is missing from the installed tree"
        end
      end
      contents[path] = content
    end
  end
  return contents
end

local function check_compiles(contents)
  for path, content in pairs(contents) do
    if path:match("%.lua$") then
      local _, err = load(content, "=" .. path, "t", {})
      if err then
        return nil, "does not compile: " .. err
      end
    end
  end
  return true
end

local function disk_bytes(contents)
  local total = 0
  for _, content in pairs(contents) do
    total = total + math.max(#content, installer.MINIMUM_FILE_BYTES)
  end
  return total
end

local function check_space(contents)
  local needed = disk_bytes(contents) + installer.SPARE_BYTES
  local root_dir = fs.getDir(paths.root())
  local free = fs.getFreeSpace(root_dir == "" and "/" or root_dir)
  if needed > free then
    return nil, string.format("not enough disk space: %d KB needed, %d KB free",
      math.ceil(needed / 1024), math.floor(free / 1024))
  end
  return true
end

local function write_staging(final, contents)
  local dir = staging()
  if fs.exists(dir) then
    fs.delete(dir)
  end
  local db = {}
  for name, entry in pairs(final) do
    local list = {}
    for path in pairs(entry.files) do
      list[#list + 1] = path
      local inside = in_tree(path)
      if inside then
        fsx.write_raw(fs.combine(dir, inside), contents[path])
      end
    end
    table.sort(list)
    db[name] = { manifest = entry.manifest, files = list }
  end
  fsx.write_table(db_path(dir), db)
end

-- The swap itself (the loader finishes it if it is cut short).
local function swap(contents)
  local root, old = paths.root(), old_tree()
  fsx.write(swap_state(), "swap")
  if fs.exists(old) then
    fs.delete(old)
  end
  if fs.exists(root) then
    fs.move(root, old)
  end
  fs.move(staging(), root)
  for path, content in pairs(contents) do
    if not in_tree(path) and fsx.read_raw(paths.top(path)) ~= content then
      fsx.write(paths.top(path), content)
    end
  end
  if fs.exists(old) then
    fs.delete(old)
  end
  fsx.delete(swap_state())
end

--- Install or upgrade packages and remove others, all or nothing.
-- @tparam {table...} bundles Decoded packages (pkg.decode / pkg.read_dir).
-- @tparam[opt] table options { remove = { name... } }
-- @treturn[1] table { installed = { name... }, removed = { name... } }
-- @treturn[2] nil
-- @treturn[2] string error message (nothing was changed)
function installer.apply(bundles, options)
  options = options or {}
  local remove = {}
  for _, name in ipairs(options.remove or {}) do
    if name == "base" then
      return nil, "the base package cannot be removed"
    end
    remove[name] = true
  end
  local final = plan(bundles, remove)
  local ok, err = check_depends(final)
  if not ok then
    return nil, err
  end
  local contents
  contents, err = gather(final)
  if not contents then
    return nil, err
  end
  ok, err = check_compiles(contents)
  if not ok then
    return nil, err
  end
  ok, err = check_space(contents)
  if not ok then
    return nil, err
  end
  write_staging(final, contents)
  swap(contents)
  local installed, removed = {}, {}
  for _, bundle in ipairs(bundles) do
    installed[#installed + 1] = bundle.manifest.name
  end
  for name in pairs(remove) do
    removed[#removed + 1] = name
  end
  table.sort(installed)
  table.sort(removed)
  return { installed = installed, removed = removed }
end

return installer

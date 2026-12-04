--- The package format.
--
-- A package is `textutils.serialise({ manifest, files })`, where files maps a path below
-- the computer's root to its contents:
--
--   manifest  { name, version, description, depends = { [name] = true }, roles?, apps? }
--   files     { ["blockos/lib/fsx.lua"] = "...", ["startup.lua"] = "..." }
--
-- Files go below `blockos/`; the base package also ships `startup.lua` (the loader).
-- Nothing else on a computer is ever written by an install.
-- @module pkg

local pkg = {}

--- Where releases are downloaded from: the plain release download links (never
-- api.github.com, whose limits are shared by everyone on a server's IP).
pkg.RELEASE_URL = "https://github.com/Salanto/BlockOS/releases/latest/download/"

--- The package server's protocol (served by the server package, see pkg_store).
pkg.PROTOCOL = "blockos.pkg"
pkg.OPS = {
  index = {},
  fetch = { name = { type = "string", max = 32 } },
  publish = { raw = "string" },
  import = {},
}

--- Package names: lower case, digits and dashes.
pkg.NAME_PATTERN = "^[a-z][a-z0-9%-]*$"

--- Paths a package may ship outside blockos/.
pkg.OUTSIDE_FILES = { ["startup.lua"] = true }

--- Is a path one a package may write?
-- @tparam string path
-- @treturn boolean
function pkg.is_allowed_path(path)
  if pkg.OUTSIDE_FILES[path] then
    return true
  end
  local inside = path:match("^blockos/(.+)$")
  return inside ~= nil and not inside:find("%.%.") and inside ~= "packages.db"
end

--- Check a decoded package.
-- @tparam table bundle { manifest, files }
-- @treturn[1] true
-- @treturn[2] nil
-- @treturn[2] string error message
function pkg.check(bundle)
  if type(bundle) ~= "table" or type(bundle.manifest) ~= "table"
    or type(bundle.files) ~= "table" then
    return nil, "not a package"
  end
  local manifest = bundle.manifest
  if type(manifest.name) ~= "string" or not manifest.name:match(pkg.NAME_PATTERN) then
    return nil, "bad package name: " .. tostring(manifest.name)
  end
  if type(manifest.version) ~= "string" then
    return nil, manifest.name .. " has no version"
  end
  if manifest.depends ~= nil and type(manifest.depends) ~= "table" then
    return nil, manifest.name .. ": depends must be a table"
  end
  for path, content in pairs(bundle.files) do
    if type(path) ~= "string" or type(content) ~= "string" then
      return nil, manifest.name .. ": files must map paths to text"
    end
    if not pkg.is_allowed_path(path) then
      return nil, manifest.name .. " may not write " .. path
    end
  end
  return true
end

--- Encode a package.
-- @tparam table bundle { manifest, files }
-- @treturn string
function pkg.encode(bundle)
  return textutils.serialise({ manifest = bundle.manifest, files = bundle.files },
    { compact = true })
end

--- Decode and check a package.
-- @tparam string raw
-- @treturn[1] table bundle
-- @treturn[2] nil
-- @treturn[2] string error message
function pkg.decode(raw)
  local bundle = type(raw) == "string" and textutils.unserialise(raw) or nil
  local ok, err = pkg.check(bundle)
  if not ok then
    return nil, err
  end
  return bundle
end

--- A short checksum (Adler-32) to tell a whole download from a broken one. Not for
-- security (see the threat model).
-- @tparam string data
-- @treturn number
function pkg.sum(data)
  local a, b = 1, 0
  for index = 1, #data do
    a = (a + data:byte(index)) % 65521
    b = (b + a) % 65521
    if index % 65536 == 0 then
      -- Long strings: give CC a chance to breathe.
      os.queueEvent("pkg_sum")
      os.pullEvent("pkg_sum")
    end
  end
  return b * 65536 + a
end

--- Read a package from a source folder (`packages/<name>` in the repository, or a
-- folder on a disk): its `package.lua` manifest and everything below `files/`.
-- @tparam string dir
-- @treturn[1] table bundle
-- @treturn[2] nil
-- @treturn[2] string error message
function pkg.read_dir(dir)
  local manifest_path = fs.combine(dir, "package.lua")
  local chunk, load_error = loadfile(manifest_path, "t", {})
  if not chunk then
    return nil, tostring(load_error)
  end
  local files = {}
  local function visit(path, relative)
    for _, name in ipairs(fs.list(path)) do
      local full = fs.combine(path, name)
      local rel = relative and (relative .. "/" .. name) or name
      if fs.isDir(full) then
        visit(full, rel)
      else
        local handle = fs.open(full, "rb")
        files[rel] = handle.readAll() or ""
        handle.close()
      end
    end
  end
  local files_dir = fs.combine(dir, "files")
  if fs.isDir(files_dir) then
    visit(files_dir, nil)
  end
  local bundle = { manifest = chunk(), files = files }
  local ok, err = pkg.check(bundle)
  if not ok then
    return nil, err
  end
  return bundle
end

return pkg

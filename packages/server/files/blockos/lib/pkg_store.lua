--- The server's package store: every package the domain may install, kept as .pkg files
-- with an index, on the server's disk. Computers install and update only from here; the
-- server alone downloads from GitHub (import).
--
-- index.lua: { version = release tag, packages = { [name] = { version, description,
-- depends, size, sum } } }, the same shape as a release's index.
-- @module pkg_store

local fsx = import("fsx")
local paths = import("paths")
local pkg = import("pkg")

local pkg_store = {}

--- Where packages are kept.
function pkg_store.dir()
  return paths.top("var/blockos-repo")
end

--- How the store downloads (tests replace it): function(url) -> body | nil, err.
pkg_store.env = {
  get = function(url)
    local response, err = http.get(url, nil, true)
    if not response then
      return nil, tostring(err)
    end
    local body = response.readAll()
    response.close()
    return body
  end,
}

local function index_path()
  return fs.combine(pkg_store.dir(), "index.lua")
end

--- The store's index.
-- @treturn table
function pkg_store.index()
  return fsx.read_table(index_path()) or { packages = {} }
end

--- A package's raw bytes.
-- @tparam string name
-- @treturn[1] string
-- @treturn[2] nil
-- @treturn[2] string error message
function pkg_store.get(name)
  if type(name) ~= "string" or not name:match(pkg.NAME_PATTERN) then
    return nil, "bad package name"
  end
  local raw = fsx.read(fs.combine(pkg_store.dir(), name .. ".pkg"))
  if not raw then
    return nil, "no package called " .. name
  end
  return raw
end

--- Add or replace a package.
-- @tparam string raw An encoded package.
-- @tparam[opt] string release The release tag it came with.
-- @treturn[1] table Its index entry.
-- @treturn[2] nil
-- @treturn[2] string error message
function pkg_store.put(raw, release)
  local bundle, err = pkg.decode(raw)
  if not bundle then
    return nil, err
  end
  local manifest = bundle.manifest
  fsx.write(fs.combine(pkg_store.dir(), manifest.name .. ".pkg"), raw)
  local index = pkg_store.index()
  local entry = {
    version = manifest.version,
    description = manifest.description,
    depends = manifest.depends,
    size = #raw,
    sum = pkg.sum(raw),
  }
  index.packages[manifest.name] = entry
  index.version = release or index.version
  fsx.write_table(index_path(), index)
  return entry
end

--- Download the latest release into the store: its index, then every package that
-- changed. A package whose download does not match the index is refused.
-- @tparam[opt] string base_url Default pkg.RELEASE_URL.
-- @treturn[1] table { version, updated = { name... } }
-- @treturn[2] nil
-- @treturn[2] string error message
function pkg_store.import(base_url)
  base_url = base_url or pkg.RELEASE_URL
  local body, err = pkg_store.env.get(base_url .. "index.lua")
  if not body then
    return nil, "could not download the release index: " .. tostring(err)
  end
  local release = textutils.unserialise(body)
  if type(release) ~= "table" or type(release.packages) ~= "table" then
    return nil, "the release index is broken"
  end
  local current = pkg_store.index().packages
  local updated = {}
  local names = {}
  for name in pairs(release.packages) do
    names[#names + 1] = name
  end
  table.sort(names)
  for _, name in ipairs(names) do
    local wanted = release.packages[name]
    local have = current[name]
    if not have or have.sum ~= wanted.sum then
      local raw, get_error = pkg_store.env.get(base_url .. name .. ".pkg")
      if not raw then
        return nil, name .. ": " .. tostring(get_error)
      end
      if pkg.sum(raw) ~= wanted.sum then
        return nil, name .. " did not download whole (its sum differs from the index)"
      end
      local _, put_error = pkg_store.put(raw, release.version)
      if put_error then
        return nil, name .. ": " .. put_error
      end
      updated[#updated + 1] = name
    end
  end
  local index = pkg_store.index()
  index.version = release.version
  fsx.write_table(index_path(), index)
  return { version = release.version, updated = updated }
end

--- Handlers for blockos.pkg. Reading is open to every computer (the install script
-- runs before a computer has joined); changing the store needs an admin.
-- @tparam function require_admin function(ctx) -> true | nil, err
-- @treturn table handlers
function pkg_store.handlers(require_admin)
  local rpc = import("rpc")
  local function admin_only(fn)
    return function(ctx, args)
      local ok, err = require_admin(ctx)
      if not ok then
        return nil, err
      end
      return fn(args)
    end
  end
  return {
    index = rpc.handler(pkg.OPS.index, function() return pkg_store.index() end),
    fetch = rpc.handler(pkg.OPS.fetch, function(_, args) return pkg_store.get(args.name) end),
    publish = rpc.handler(pkg.OPS.publish, admin_only(function(args)
      return pkg_store.put(args.raw)
    end)),
    import = rpc.handler(pkg.OPS.import, admin_only(function() return pkg_store.import() end)),
  }
end

return pkg_store

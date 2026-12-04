--- Keeping a computer's packages as its roles say, from the server's package store
-- (never from the web).
--
-- Roles only add: a package a role lists is installed, and every installed package whose
-- version differs from the store's is updated. Nothing is removed by itself.
-- @module updater

local domain = import("domain")
local installer = import("installer")
local pkg = import("pkg")
local rpc = import("rpc")

local updater = {}

--- How the updater reaches the server's store (tests replace it).
updater.env = {
  call = function(op, args)
    local membership = domain.membership()
    if not membership then
      return nil, "this computer is not in a domain"
    end
    return rpc.call(membership.server_id, pkg.PROTOCOL, op, args, { timeout = 10 })
  end,
}

--- What would change: packages to install or update.
-- @tparam table index The store's index.
-- @tparam {string...} wanted Packages the roles list (base is always kept current).
-- @treturn {table...} { { name, from?, to } }, sorted by name
-- @treturn {string...} Wanted packages the store does not have.
function updater.plan(index, wanted)
  local installed = installer.installed()
  local names = { base = true }
  for _, name in ipairs(wanted) do
    names[name] = true
  end
  for name in pairs(installed) do
    names[name] = true
  end
  local changes, missing = {}, {}
  for name in pairs(names) do
    local available = index.packages[name]
    local have = installed[name] and installed[name].manifest.version
    if not available then
      if not installed[name] then
        missing[#missing + 1] = name
      end
    elseif have ~= available.version then
      changes[#changes + 1] = { name = name, from = have, to = available.version }
    end
  end
  table.sort(changes, function(a, b) return a.name < b.name end)
  table.sort(missing)
  return changes, missing
end

-- Add what a package needs that is neither installed nor planned.
local function with_dependencies(index, changes)
  local installed = installer.installed()
  local planned = {}
  for _, change in ipairs(changes) do
    planned[change.name] = true
  end
  local index_position = 1
  while index_position <= #changes do
    local entry = index.packages[changes[index_position].name]
    for dependency in pairs(entry and entry.depends or {}) do
      if not planned[dependency] and not installed[dependency] and index.packages[dependency] then
        planned[dependency] = true
        changes[#changes + 1] = { name = dependency, to = index.packages[dependency].version }
      end
    end
    index_position = index_position + 1
  end
  return changes
end

--- Fetch and install packages from the store, all in one install.
-- @tparam table index The store's index.
-- @tparam {table...} changes From updater.plan.
-- @treturn[1] true
-- @treturn[2] nil
-- @treturn[2] string error message
function updater.install(index, changes)
  local bundles = {}
  for _, change in ipairs(with_dependencies(index, changes)) do
    local raw, err = updater.env.call("fetch", { name = change.name })
    if not raw then
      return nil, change.name .. ": " .. tostring(err)
    end
    if pkg.sum(raw) ~= index.packages[change.name].sum then
      return nil, change.name .. " did not arrive whole"
    end
    local bundle, decode_error = pkg.decode(raw)
    if not bundle then
      return nil, change.name .. ": " .. tostring(decode_error)
    end
    bundles[#bundles + 1] = bundle
  end
  if #bundles == 0 then
    return true
  end
  local result, err = installer.apply(bundles)
  if not result then
    return nil, err
  end
  return true
end

--- Bring this computer in line with its roles.
-- @tparam[opt] {string...} extra Packages to install besides the roles' (pkg install).
-- @treturn[1] {table...} What changed ({ name, from?, to }), empty when nothing did.
-- @treturn[2] nil
-- @treturn[2] string error message
function updater.run(extra)
  local config, err = domain.config()
  if not config then
    return nil, "could not get this computer's roles: " .. tostring(err)
  end
  local index
  index, err = updater.env.call("index", {})
  if not index then
    return nil, "could not get the package list: " .. tostring(err)
  end
  local wanted = {}
  for _, name in ipairs(config.packages) do
    wanted[#wanted + 1] = name
  end
  for _, name in ipairs(extra or {}) do
    wanted[#wanted + 1] = name
  end
  local changes, missing = updater.plan(index, wanted)
  if #missing > 0 then
    return nil, "the server has no package " .. table.concat(missing, ", ")
  end
  local ok, install_error = updater.install(index, changes)
  if not ok then
    return nil, install_error
  end
  return changes
end

--- Ask the server to create the groups the installed packages declare (manifest
-- `groups`); groups that exist are left as they are.
-- @treturn[1] true
-- @treturn[2] nil
-- @treturn[2] string error message
function updater.ensure_groups()
  local groups = {}
  for _, entry in pairs(installer.installed()) do
    for _, group in ipairs(entry.manifest.groups or {}) do
      groups[#groups + 1] = group
    end
  end
  if #groups == 0 then
    return true
  end
  return domain.ensure_groups(groups)
end

return updater

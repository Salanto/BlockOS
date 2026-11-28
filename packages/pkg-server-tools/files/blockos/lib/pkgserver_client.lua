--- A connection to a package server for pkgserver and its manager: the server's handlers
-- called directly on the package server itself, rpc from any other computer. Both
-- answer the operations of pkg_remote.MANAGE_ARGS plus overview.
-- @module pkgserver_client

local pkg_remote = import("pkg_remote")
local rpc = import("rpc")

local pkgserver_client = {}

-- Changes are never retried (a lost answer must not remove or move twice); an import
-- downloads every package, so it gets minutes instead of seconds.
local CHANGE_TIMEOUT = 10
local IMPORT_TIMEOUT = 300

local function is_local_admin()
  local user = blockos and blockos.user
  return user ~= nil and user.source == "local" and user.is_admin == true
end

-- The handlers of the package server running on this computer, if it is one.
local function local_handlers()
  local found, repo = pcall(import, "repo")
  if not found then
    return nil
  end
  return repo.handlers()
end

local function local_connection(handlers)
  local connection = { is_local = true, describe = "this computer" }
  function connection.call(op, args)
    local handler = handlers[op]
    if not handler then
      return nil, "unknown operation: " .. op
    end
    local ctx = {
      sender = os.getComputerID(),
      token = blockos.user and blockos.user.token,
      local_admin = is_local_admin(),
    }
    local ok, result, err = pcall(handler, ctx, args or {})
    if not ok then
      return nil, tostring(result)
    end
    if result == nil then
      return nil, err
    end
    return result
  end
  return connection
end

local function remote_connection(id, label)
  local connection = { is_local = false, describe = label }
  function connection.call(op, args)
    local options = { relogin = true }
    if op == "import" then
      options.timeout, options.retries = IMPORT_TIMEOUT, 0
    elseif op ~= "overview" then
      options.timeout, options.retries = CHANGE_TIMEOUT, 0
    end
    return rpc.call(id, pkg_remote.PROTOCOL, op, args, options)
  end
  return connection
end

--- Connect to a package server: this computer when it is one and no name is given,
-- else the named server or the one pkg would use.
-- @tparam[opt] string name A package server's hostname.
-- @treturn[1] table connection { is_local, describe, call(op, args) }
-- @treturn[2] nil
-- @treturn[2] string error message
function pkgserver_client.connect(name)
  if not name then
    local handlers = local_handlers()
    if handlers then
      return local_connection(handlers)
    end
  end
  local id, label = pkg_remote.find_server(name)
  if not id then
    return nil, label
  end
  if id == os.getComputerID() then
    local handlers = local_handlers()
    if handlers then
      return local_connection(handlers)
    end
  end
  return remote_connection(id, label)
end

return pkgserver_client

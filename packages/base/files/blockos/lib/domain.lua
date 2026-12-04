--- The domain client: how a computer joins the server's domain, logs users in, checks
-- tokens, finds names and services, and reports its status. Also the one place the
-- `blockos.domain` protocol is declared, for the server (server_handlers) and every
-- client.
--
-- A joined computer keeps etc/blockos/domain: { domain, server_id, hostname,
-- computer_token }. Everything here asks the server directly; only finding the server
-- uses rednet.lookup (a broadcast), once, and again when it stops answering.
-- @module domain

local fsx = import("fsx")
local paths = import("paths")
local rpc = import("rpc")

local domain = {}

domain.PROTOCOL = "blockos.domain"

local NAME = { type = "string", max = 24 }
local SECRET = { type = "string", max = 128 }

--- Argument schemas of every operation (the server checks them; clients may too).
domain.OPS = {
  join = { user = NAME, password = SECRET, hostname = NAME,
    roles = { type = "table", optional = true } },
  role_list = {},
  leave = {},
  login = { user = NAME, password = SECRET },
  validate = { token = { type = "string", max = 64 } },
  logout = {},
  resolve = { name = NAME },
  service_register = { type = NAME },
  service_find = { type = NAME },
  status = {
    version = { type = "string", optional = true, max = 32 },
    services = { type = "table", optional = true },
    problems = { type = "table", optional = true },
  },
  groups_ensure = { groups = "table" },
  user_add = { name = NAME, password = SECRET },
  user_del = { name = NAME },
  passwd = { name = { type = "string", optional = true, max = 24 }, password = SECRET },
  group_member = { group = NAME, user = NAME, is_member = "boolean" },
  list = {},
  role_set = {
    name = NAME,
    packages = "table",
    description = { type = "string", optional = true, max = 80 },
  },
  role_del = { name = NAME },
  assign = { hostname = NAME, roles = "table" },
  config = {},
}

--- What the client does over the network (tests replace these).
domain.env = {
  call = rpc.call,
  lookup = function(name) return rednet.lookup(domain.PROTOCOL, name) end,
}

local function state_path()
  return paths.state("domain")
end

--- This computer's membership, or nil when it is not joined.
-- @treturn table|nil { domain, server_id, hostname, computer_token }
function domain.membership()
  return fsx.read_table(state_path())
end

--- @treturn boolean
function domain.is_joined()
  return domain.membership() ~= nil
end

--- Find a server: by domain name, or any server answering. A lookup is a broadcast
-- that can go unanswered (a computer that just started, a chunk still loading), so it
-- is tried twice.
-- @tparam[opt] string name
-- @treturn number|nil computer ID
function domain.find_server(name)
  for _ = 1, 2 do
    local id = domain.env.lookup(name)
    if type(id) == "table" then
      id = id[1]
    end
    if id then
      return id
    end
  end
  return nil
end

-- Call the server. When a joined computer's server does not answer, it may have moved
-- to another computer: look it up once by the domain's name and try again there.
local function call(op, args, options)
  local membership = domain.membership()
  if not membership then
    return nil, "this computer is not in a domain"
  end
  local result, err = domain.env.call(membership.server_id, domain.PROTOCOL, op, args, options)
  if result or not tostring(err):find("no answer", 1, true) then
    return result, err
  end
  local moved = domain.find_server(membership.domain)
  if not moved or moved == membership.server_id then
    return nil, err
  end
  membership.server_id = moved
  fsx.write_table(state_path(), membership)
  return domain.env.call(moved, domain.PROTOCOL, op, args, options)
end

--- The roles a computer can have, asked of a server before joining (anyone may).
-- @tparam number server_id
-- @treturn[1] {table...} { { name, description, packages, is_builtin? } }
function domain.role_list(server_id)
  return domain.env.call(server_id, domain.PROTOCOL, "role_list", {})
end

--- Join the domain served by `server_id` (any user's login).
-- @tparam number server_id
-- @tparam string hostname This computer's name in the domain.
-- @tparam string user
-- @tparam string password
-- @tparam[opt] {string...} roles What this computer is for (it installs what they list).
-- @treturn[1] table membership
-- @treturn[2] nil
-- @treturn[2] string error message
function domain.join(server_id, hostname, user, password, roles)
  local result, err = domain.env.call(server_id, domain.PROTOCOL, "join",
    { user = user, password = password, hostname = hostname, roles = roles })
  if not result then
    return nil, err
  end
  local membership = {
    domain = result.domain,
    server_id = server_id,
    hostname = result.hostname,
    computer_token = result.computer_token,
  }
  fsx.write_table(state_path(), membership)
  os.setComputerLabel(result.hostname)
  return membership
end

--- Leave the domain (the server forgets this computer).
function domain.leave()
  if domain.is_joined() then
    call("leave", {}, { retries = 0 })
  end
  fsx.delete(state_path())
  return true
end

--- Log a user in: the password goes to the server once and comes back as a token.
-- @treturn[1] table { token, user, groups, expires }
function domain.login(user, password)
  return call("login", { user = user, password = password })
end

--- Who is behind a token, asked of the server now (services do this on every request).
-- @treturn[1] table { name, groups, is_admin }
function domain.validate(token)
  return call("validate", { token = token })
end

--- A computer's ID by its name.
function domain.resolve(name)
  return call("resolve", { name = name })
end

--- Tell the server this computer offers a service.
function domain.register_service(service_type)
  return call("service_register", { type = service_type })
end

--- The computers offering a service: { { hostname, id } }.
function domain.find_service(service_type)
  return call("service_find", { type = service_type })
end

--- Send this computer's status (version, services, problems).
function domain.report(status)
  return call("status", status, { retries = 0 })
end

--- Ask the server to create a feature's groups (those that do not exist yet).
-- @tparam {table...} groups { { name, everyone?, description? } }
function domain.ensure_groups(groups)
  return call("groups_ensure", { groups = groups })
end

--- What this computer's roles say it should have installed.
-- @treturn[1] table { roles, packages }
function domain.config()
  return call("config", {})
end

--- Call any domain operation as this computer (admin tools).
-- @tparam string op
-- @tparam[opt] table args
function domain.call(op, args)
  return call(op, args or {})
end

--- The credentials rpc sends with every call: the logged-in user's session and this
-- computer's token.
rpc.credentials = function()
  local user = blockos and blockos.user
  local membership = domain.membership()
  return user and user.token, membership and membership.computer_token
end

return domain

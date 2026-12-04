--- The server's handlers for `blockos.domain` (schemas in domain.OPS).
--
-- Who may call what:
--   anyone           join (with any user's password, may pick roles), login, role_list
--   joined computer  validate, resolve, service_find/register, status, groups_ensure,
--                    config, leave (its computer token)
--   logged-in user   logout, passwd (own), list
--   admins           user_add, user_del, passwd (anyone's), group_member, role_set,
--                    role_del, assign
-- @module server_handlers

local alerts = import("alerts")
local alerts_hub = import("alerts_hub")
local domain = import("domain")
local rpc = import("rpc")

local server_handlers = {}

--- Build the handlers.
-- @tparam table dir From directory.new.
-- @tparam function save function() called after every change.
-- @treturn table handlers
function server_handlers.new(dir, save)
  local handlers = {}

  local function computer(ctx)
    local found = dir.computer_of(ctx.computer_token)
    if not found then
      return nil, "this computer is not in the domain"
    end
    return found
  end

  local function user(ctx)
    return dir.validate(ctx.token)
  end

  local function admin(ctx)
    local found, err = user(ctx)
    if not found then
      return nil, err
    end
    if not found.is_admin then
      return nil, "only admins may do that"
    end
    return found
  end

  -- An operation: check the caller with `guard`, run `fn`, save when it changed data.
  local function op(name, guard, fn, changes)
    handlers[name] = rpc.handler(domain.OPS[name], function(ctx, args)
      local who = true
      if guard then
        local err
        who, err = guard(ctx)
        if not who then
          return nil, err
        end
      end
      local result, fn_err = fn(args, who, ctx)
      if result and changes then
        save()
      end
      return result, fn_err
    end)
  end

  op("join", nil, function(args, _, ctx)
    if not dir.check_password(args.user, args.password) then
      return nil, "wrong user name or password"
    end
    for _, role in ipairs(args.roles or {}) do
      if not dir.role(role) then
        return nil, "no role " .. tostring(role)
      end
    end
    local joined, err = dir.join(ctx.sender, args.hostname)
    if joined and args.roles then
      dir.assign(args.hostname, args.roles)
    end
    return joined, err
  end, true)

  op("role_list", nil, function()
    return dir.roles()
  end)

  op("leave", computer, function(_, found)
    return dir.leave(found.hostname)
  end, true)

  op("login", nil, function(args)
    return dir.login(args.user, args.password)
  end, true)

  op("validate", computer, function(args)
    return dir.validate(args.token)
  end)

  op("logout", user, function(_, _, ctx)
    return dir.logout(ctx.token)
  end, true)

  op("resolve", computer, function(args)
    local id = dir.resolve(args.name)
    if not id then
      return nil, "no computer called " .. args.name
    end
    return id
  end)

  op("service_register", computer, function(args, found)
    return dir.service_register(args.type, found.hostname)
  end, true)

  op("service_find", computer, function(args)
    return dir.service_find(args.type)
  end)

  -- A computer's problems become alerts here (the server is their broker): new ones
  -- are raised, gone ones resolved.
  op("status", computer, function(args, found)
    args.at = os.epoch("utc")
    local previous = dir.status[found.hostname]
    for _, alert in ipairs(alerts_hub.problem_alerts(found.hostname,
      previous and previous.problems, args.problems)) do
      alerts.raise(alert)
    end
    dir.status[found.hostname] = args
    return true
  end)

  op("groups_ensure", computer, function(args)
    return dir.groups_ensure(args.groups)
  end, true)

  op("user_add", admin, function(args)
    return dir.user_add(args.name, args.password)
  end, true)

  op("user_del", admin, function(args)
    return dir.user_del(args.name)
  end, true)

  op("passwd", user, function(args, who)
    local name = args.name or who.name
    if name ~= who.name and not who.is_admin then
      return nil, "only admins may change another user's password"
    end
    return dir.passwd(name, args.password)
  end, true)

  op("group_member", admin, function(args)
    return dir.group_member(args.group, args.user, args.is_member)
  end, true)

  op("role_set", admin, function(args)
    return dir.role_set(args.name, args.packages, args.description)
  end, true)

  op("role_del", admin, function(args)
    return dir.role_del(args.name)
  end, true)

  op("assign", admin, function(args)
    return dir.assign(args.hostname, args.roles)
  end, true)

  op("config", computer, function(_, found)
    return dir.config_of(found.hostname)
  end)

  op("list", user, function()
    local result = { domain = dir.data.domain, users = {}, groups = {}, computers = {},
      roles = dir.roles() }
    for name in pairs(dir.data.users) do
      result.users[#result.users + 1] = { name = name, groups = dir.groups_of(name) }
    end
    for name, group in pairs(dir.data.groups) do
      local members = {}
      for member in pairs(group.members) do
        members[#members + 1] = member
      end
      table.sort(members)
      result.groups[#result.groups + 1] = { name = name, members = members,
        everyone = group.everyone, description = group.description }
    end
    for name, found in pairs(dir.data.computers) do
      result.computers[#result.computers + 1] = { hostname = name, id = found.id,
        status = dir.status[name], roles = found.roles or {} }
    end
    for _, list in pairs({ result.users, result.groups }) do
      table.sort(list, function(a, b) return a.name < b.name end)
    end
    table.sort(result.computers, function(a, b) return a.hostname < b.hostname end)
    return result
  end)

  return handlers
end

return server_handlers

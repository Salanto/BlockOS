--- The server's directory: users, groups, computers, names and service records, plus
-- login sessions. Plain data with the rules on top; the server service saves it.
--
-- Groups: `admins` may do everything; `users` holds every user (it is never listed,
-- membership is implied). Features declare their own groups in their manifest and the
-- server creates them (groups_ensure); a group with `everyone` set includes every user.
--
-- Passwords are kept as a salted hash. It is not cryptography and does not need to be:
-- the threat model is accidents among friends (see CLAUDE.md).
-- @module directory

local directory = {}

--- The roles BlockOS comes with (tests replace them).
directory.builtin_roles = import("builtin_roles")

directory.ADMINS = "admins"
directory.USERS = "users"
--- Real seconds a login lasts.
directory.SESSION_SECONDS = 24 * 60 * 60
directory.NAME_PATTERN = "^[a-z0-9][a-z0-9%-]*$"
directory.MAX_NAME = 24

--- Real time in seconds (tests replace it).
directory.env = {
  now = function() return os.epoch("utc") / 1000 end,
}

-- A simple salted hash (several rounds of a 32-bit multiply-add), safe in doubles.
local function hash(salt, password)
  local text = salt .. ":" .. password
  local value = 5381
  for _ = 1, 64 do
    for index = 1, #text do
      value = (value * 33 + text:byte(index)) % 4294967296
    end
    text = tostring(value) .. text
  end
  return string.format("%08x", value)
end

local function random_text(length)
  local chars = {}
  for index = 1, length do
    chars[index] = string.format("%x", math.random(0, 15))
  end
  return table.concat(chars)
end

--- Is this a valid user, group or computer name?
-- @tparam string name
-- @treturn boolean
function directory.is_name(name)
  return type(name) == "string" and #name <= directory.MAX_NAME
    and name:match(directory.NAME_PATTERN) ~= nil
end

--- Create a directory over saved data.
-- @tparam[opt] table data What `dir.data` held when it was saved.
-- @tparam[opt] table sessions What `dir.sessions` held.
-- @treturn table dir
function directory.new(data, sessions)
  local dir = {
    data = data or {},
    sessions = sessions or {},
    status = {}, -- [hostname] = last status report (memory only)
  }
  local d = dir.data
  d.users = d.users or {}
  d.groups = d.groups or {}
  d.computers = d.computers or {}
  d.services = d.services or {}
  d.roles = d.roles or {}
  d.groups[directory.ADMINS] = d.groups[directory.ADMINS]
    or { members = {}, description = "May do everything" }

  ---------------------------------------------------------------------------
  -- The domain
  ---------------------------------------------------------------------------

  --- Set up a new domain with its first admin (once, on the server).
  -- @tparam string domain e.g. "home"
  -- @tparam string admin
  -- @tparam string password
  function dir.create(domain, admin, password)
    if d.domain then
      return nil, "this server already runs the domain " .. d.domain
    end
    if not directory.is_name(domain) then
      return nil, "domain names are lower case letters, digits and dashes"
    end
    d.domain = domain
    local ok, err = dir.user_add(admin, password)
    if not ok then
      d.domain = nil
      return nil, err
    end
    d.groups[directory.ADMINS].members[admin] = true
    return true
  end

  ---------------------------------------------------------------------------
  -- Users and groups
  ---------------------------------------------------------------------------

  function dir.user_add(name, password)
    if not directory.is_name(name) then
      return nil, "user names are lower case letters, digits and dashes"
    end
    if d.users[name] then
      return nil, "there is already a user " .. name
    end
    if type(password) ~= "string" or #password < 1 then
      return nil, "a password is needed"
    end
    local salt = random_text(8)
    d.users[name] = { salt = salt, hash = hash(salt, password) }
    return true
  end

  function dir.user_del(name)
    if not d.users[name] then
      return nil, "no user " .. tostring(name)
    end
    d.users[name] = nil
    for _, group in pairs(d.groups) do
      group.members[name] = nil
    end
    for token, session in pairs(dir.sessions) do
      if session.user == name then
        dir.sessions[token] = nil
      end
    end
    return true
  end

  function dir.passwd(name, password)
    local user = d.users[name]
    if not user then
      return nil, "no user " .. tostring(name)
    end
    if type(password) ~= "string" or #password < 1 then
      return nil, "a password is needed"
    end
    user.salt = random_text(8)
    user.hash = hash(user.salt, password)
    return true
  end

  --- Is this the user's password?
  function dir.check_password(name, password)
    local user = d.users[name]
    return user ~= nil and type(password) == "string" and hash(user.salt, password) == user.hash
  end

  --- The groups a user is in (users always; everyone-groups too).
  -- @treturn {string...}
  function dir.groups_of(name)
    local list = { directory.USERS }
    for group_name, group in pairs(d.groups) do
      if group.members[name] or group.everyone then
        list[#list + 1] = group_name
      end
    end
    table.sort(list)
    return list
  end

  function dir.is_admin(name)
    return d.groups[directory.ADMINS].members[name] == true
  end

  function dir.group_member(group_name, user_name, is_member)
    local group = d.groups[group_name]
    if not group then
      return nil, "no group " .. tostring(group_name)
    end
    if not d.users[user_name] then
      return nil, "no user " .. tostring(user_name)
    end
    group.members[user_name] = is_member and true or nil
    return true
  end

  --- Create the groups a feature declares, keeping any that exist as they are.
  -- @tparam {table...} groups { { name, everyone?, description? } }
  -- @treturn {string...} The groups created now.
  function dir.groups_ensure(groups)
    local created = {}
    for _, group in ipairs(groups) do
      if directory.is_name(group.name) and not d.groups[group.name] then
        d.groups[group.name] = { members = {}, everyone = group.everyone == true or nil,
          description = group.description }
        created[#created + 1] = group.name
      end
    end
    return created
  end

  ---------------------------------------------------------------------------
  -- Sessions
  ---------------------------------------------------------------------------

  --- Log a user in.
  -- @treturn[1] table { token, user, groups, expires }
  -- @treturn[2] nil
  -- @treturn[2] string error message
  function dir.login(name, password)
    if not dir.check_password(name, password) then
      return nil, "wrong user name or password"
    end
    local token = random_text(32)
    local expires = directory.env.now() + directory.SESSION_SECONDS
    dir.sessions[token] = { user = name, expires = expires }
    return { token = token, user = name, groups = dir.groups_of(name), expires = expires }
  end

  --- Who is behind a session token, now.
  -- @treturn[1] table { name, groups, is_admin }
  -- @treturn[2] nil
  -- @treturn[2] string error message
  function dir.validate(token)
    local session = type(token) == "string" and dir.sessions[token]
    if not session or session.expires < directory.env.now() or not d.users[session.user] then
      if session then
        dir.sessions[token] = nil
      end
      return nil, "login required"
    end
    return { name = session.user, groups = dir.groups_of(session.user),
      is_admin = dir.is_admin(session.user) }
  end

  function dir.logout(token)
    dir.sessions[token] = nil
    return true
  end

  ---------------------------------------------------------------------------
  -- Computers and names
  ---------------------------------------------------------------------------

  --- Join a computer (any user's login). A computer joining again under its name, or
  -- under a new name, keeps one entry.
  -- @tparam number id Its computer ID.
  -- @tparam string hostname
  -- @treturn[1] table { domain, hostname, computer_token }
  function dir.join(id, hostname)
    if not directory.is_name(hostname) then
      return nil, "computer names are lower case letters, digits and dashes"
    end
    local taken = d.computers[hostname]
    if taken and taken.id ~= id then
      return nil, "the name " .. hostname .. " belongs to computer #" .. taken.id
    end
    for name, computer in pairs(d.computers) do
      if computer.id == id and name ~= hostname then
        d.computers[name] = nil -- renamed
      end
    end
    local token = random_text(32)
    d.computers[hostname] = { id = id, token = token }
    return { domain = d.domain, hostname = hostname, computer_token = token }
  end

  --- The computer behind a computer token.
  -- @treturn[1] table { hostname, id }
  -- @treturn[2] nil
  function dir.computer_of(token)
    if type(token) ~= "string" then
      return nil
    end
    for hostname, computer in pairs(d.computers) do
      if computer.token == token then
        return { hostname = hostname, id = computer.id }
      end
    end
    return nil
  end

  function dir.leave(hostname)
    d.computers[hostname] = nil
    for _, hosts in pairs(d.services) do
      hosts[hostname] = nil
    end
    dir.status[hostname] = nil
    return true
  end

  --- A computer's ID by its name.
  function dir.resolve(hostname)
    local computer = d.computers[hostname]
    return computer and computer.id or nil
  end

  --- A computer offers a service (e.g. "storage-room").
  function dir.service_register(service_type, hostname)
    if not directory.is_name(service_type) then
      return nil, "bad service type"
    end
    d.services[service_type] = d.services[service_type] or {}
    d.services[service_type][hostname] = true
    return true
  end

  --- The computers offering a service, by name.
  -- @treturn {table...} { { hostname, id } }
  function dir.service_find(service_type)
    local list = {}
    for hostname in pairs(d.services[service_type] or {}) do
      local id = dir.resolve(hostname)
      if id then
        list[#list + 1] = { hostname = hostname, id = id }
      end
    end
    table.sort(list, function(a, b) return a.hostname < b.hostname end)
    return list
  end

  ---------------------------------------------------------------------------
  -- Computer roles: what a computer is for, and so what it installs. Built-in roles
  -- (builtin_roles) come with BlockOS; admins may add their own next to them.
  ---------------------------------------------------------------------------

  local function builtin(name)
    for _, role in ipairs(directory.builtin_roles) do
      if role.name == name then
        return role
      end
    end
    return nil
  end

  --- A role by name: built-in or the admins' own.
  -- @treturn table|nil { name, packages, description, is_builtin? }
  function dir.role(name)
    local found = builtin(name)
    if found then
      return { name = found.name, packages = found.packages, description = found.description,
        is_builtin = true }
    end
    local own = d.roles[name]
    return own and { name = name, packages = own.packages, description = own.description }
  end

  --- Every role, built-in ones first.
  -- @treturn {table...}
  function dir.roles()
    local list = {}
    for _, role in ipairs(directory.builtin_roles) do
      list[#list + 1] = dir.role(role.name)
    end
    local own = {}
    for name in pairs(d.roles) do
      if not builtin(name) then
        own[#own + 1] = name
      end
    end
    table.sort(own)
    for _, name in ipairs(own) do
      list[#list + 1] = dir.role(name)
    end
    return list
  end

  --- Create or change one of the admins' own roles.
  -- @tparam string name e.g. "storage-room"
  -- @tparam {string...} packages
  -- @tparam[opt] string description
  function dir.role_set(name, packages, description)
    if not directory.is_name(name) then
      return nil, "role names are lower case letters, digits and dashes"
    end
    if builtin(name) then
      return nil, name .. " comes with BlockOS and cannot be changed"
    end
    local list = {}
    for _, package_name in ipairs(packages) do
      if not directory.is_name(package_name) then
        return nil, "bad package name: " .. tostring(package_name)
      end
      list[#list + 1] = package_name
    end
    table.sort(list)
    d.roles[name] = { packages = list, description = description }
    return true
  end

  function dir.role_del(name)
    if builtin(name) then
      return nil, name .. " comes with BlockOS and cannot be removed"
    end
    if not d.roles[name] then
      return nil, "no role " .. tostring(name)
    end
    d.roles[name] = nil
    for _, computer in pairs(d.computers) do
      for index = #(computer.roles or {}), 1, -1 do
        if computer.roles[index] == name then
          table.remove(computer.roles, index)
        end
      end
    end
    return true
  end

  --- Give a computer its roles (replaces what it had; empty clears them).
  function dir.assign(hostname, roles)
    local computer = d.computers[hostname]
    if not computer then
      return nil, "no computer called " .. tostring(hostname)
    end
    for _, role in ipairs(roles) do
      if not dir.role(role) then
        return nil, "no role " .. tostring(role)
      end
    end
    computer.roles = roles
    return true
  end

  --- What a computer should have installed: every package its roles list.
  -- @treturn table { roles = { name... }, packages = { name... } }
  function dir.config_of(hostname)
    local computer = d.computers[hostname] or {}
    local seen, packages = {}, {}
    for _, role in ipairs(computer.roles or {}) do
      for _, package_name in ipairs((dir.role(role) or {}).packages or {}) do
        if not seen[package_name] then
          seen[package_name] = true
          packages[#packages + 1] = package_name
        end
      end
    end
    table.sort(packages)
    return { roles = computer.roles or {}, packages = packages }
  end

  return dir
end

return directory

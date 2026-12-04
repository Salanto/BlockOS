-- domain: this computer's domain, and managing users.
--
--   domain                          this computer, its domain and the user logged in
--   domain users | computers        list them (with their groups / last status)
--   domain user add <name>          add a user (admins; asks for the password)
--   domain user remove <name>       remove a user (admins)
--   domain passwd [<name>]          change your password (admins: anyone's)
--   domain group <group> add|remove <user>   change a group (admins)
--   domain roles                    computer roles and the packages they install
--   domain role set <role> <package...>      an own role besides the built-in ones (admins)
--   domain role remove <role>       remove an own role (admins)
--   domain assign <computer> [<role>...]      give a computer its roles (admins)
--   domain leave                    take this computer out of the domain

local args = { ... }
local domain = import("domain")

local function fail(message)
  printError(tostring(message))
end

local function ask_password(label)
  write(label)
  local first = read("*")
  write("Again: ")
  if read("*") ~= first then
    return nil, "the passwords differ"
  end
  return first
end

local function show_status()
  local membership = domain.membership()
  if not membership then
    print("This computer is not in a domain.")
    return
  end
  print("Domain:   " .. membership.domain)
  print("Computer: " .. membership.hostname .. " (#" .. os.getComputerID() .. ")")
  print("Server:   #" .. tostring(membership.server_id))
  local user = blockos.user
  print("User:     " .. (user and (user.name .. (user.is_admin and " (admin)" or "")) or "-"))
end

local function list(what)
  local result, err = domain.call("list")
  if not result then
    return fail(err)
  end
  if what == "roles" then
    for _, role in ipairs(result.roles) do
      print(string.format("%-14s %s%s", role.name, role.description or "",
        role.is_builtin and "" or " (own)"))
      print("               installs: " .. table.concat(role.packages, ", "))
    end
    return
  end
  if what == "users" then
    for _, user in ipairs(result.users) do
      print(string.format("%-16s %s", user.name, table.concat(user.groups, ", ")))
    end
  else
    for _, computer in ipairs(result.computers) do
      local status = computer.status
      local state = status and (#(status.problems or {}) > 0 and "problems" or "ok") or "-"
      print(string.format("%-16s #%-5d %-8s %s", computer.hostname, computer.id, state,
        table.concat(computer.roles or {}, ", ")))
    end
  end
end

local function run(op, call_args, done)
  local result, err = domain.call(op, call_args)
  if result then
    print(done)
  else
    fail(err)
  end
end

local command = args[1]
if command == nil then
  show_status()
elseif command == "users" or command == "computers" or command == "roles" then
  list(command)
elseif command == "user" and args[2] == "add" and args[3] then
  local password, err = ask_password("Password for " .. args[3] .. ": ")
  if not password then
    return fail(err)
  end
  run("user_add", { name = args[3], password = password }, "Added " .. args[3] .. ".")
elseif command == "user" and args[2] == "remove" and args[3] then
  run("user_del", { name = args[3] }, "Removed " .. args[3] .. ".")
elseif command == "passwd" then
  local password, err = ask_password("New password: ")
  if not password then
    return fail(err)
  end
  run("passwd", { name = args[2], password = password }, "Password changed.")
elseif command == "group" and args[2] and (args[3] == "add" or args[3] == "remove") and args[4] then
  run("group_member", { group = args[2], user = args[4], is_member = args[3] == "add" },
    "Done.")
elseif command == "role" and args[2] == "set" and args[3] then
  run("role_set", { name = args[3], packages = { table.unpack(args, 4) } },
    "Role " .. args[3] .. " saved. Its computers install it within half an hour"
    .. " (or at once with pkg update).")
elseif command == "role" and args[2] == "remove" and args[3] then
  run("role_del", { name = args[3] }, "Role " .. args[3] .. " removed.")
elseif command == "assign" and args[2] then
  run("assign", { hostname = args[2], roles = { table.unpack(args, 3) } },
    args[2] .. " now has: " .. (args[3] and table.concat(args, ", ", 3) or "no roles") .. ".")
elseif command == "leave" then
  domain.leave()
  print("This computer left the domain.")
else
  print("Usage: domain [users | computers | roles | user add|remove <name>")
  print("  | passwd [<name>] | group <group> add|remove <user>")
  print("  | role set <role> <package...> | role remove <role>")
  print("  | assign <computer> [<role>...] | leave]")
end

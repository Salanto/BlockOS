--- The session: the login screen, then the user's shell, then the login screen again.
--
-- A computer that is not in a domain only offers to join one (or, on a computer with
-- the server package, to set the server up); there is no way past this screen without
-- a domain login. Ctrl+T on this screen does nothing.
--
-- The logged-in user is `blockos.user`: { name, token, groups, is_admin }.
-- @module session

local session = {}

--- Seconds a message stays on screen before the next prompt.
session.PAUSE = 2

--- What the session uses (tests replace these).
session.env = {
  domain = function() return import("domain") end,
  run_shell = function()
    os.run({ shell = shell, multishell = multishell }, "/rom/programs/shell.lua")
  end,
  reboot = function() os.reboot() end,
  -- The server package's setup, when it is installed: function() -> ok, err.
  server_setup = function()
    local found, server = pcall(import, "server_setup")
    return found and server.interactive or nil
  end,
}

-- Keep a message on screen for a moment. sleep() swallows keys pressed meanwhile, so
-- there is no sleep at all when there is no pause.
local function pause()
  if session.PAUSE > 0 then
    sleep(session.PAUSE)
  end
end

-- read() that ignores Ctrl+T: terminate never leaves this screen.
local function prompt(label, hide)
  write(label)
  while true do
    local ok, value = pcall(read, hide and "*" or nil)
    if ok then
      return value
    end
    if value ~= "Terminated" then
      error(value, 0)
    end
  end
end

local function header(text)
  term.setBackgroundColour(colours.black)
  term.setTextColour(colours.white)
  term.clear()
  term.setCursorPos(1, 1)
  print("BlockOS " .. (os.getComputerLabel() or ("#" .. os.getComputerID())))
  print(text)
  print()
end

local function show(message, is_error)
  if is_error then
    printError(message)
  else
    print(message)
  end
end

--- Ask what this computer is for. It installs what the role lists after joining.
-- @tparam {table...} roles From domain.role_list.
-- @treturn {string...} The chosen role (none: an empty list).
function session.pick_role(roles)
  print("What is this computer for?")
  for index, role in ipairs(roles) do
    print(string.format("%d  %s: %s", index, role.name, role.description or ""))
  end
  print("Enter  nothing special (a role can be given later)")
  while true do
    local answer = prompt("> ")
    if answer == "" then
      return {}
    end
    local role = roles[tonumber(answer)]
    if role then
      return { role.name }
    end
  end
end

--- Join a domain from this screen.
-- @treturn boolean joined
function session.join_screen()
  local domain = session.env.domain()
  header("Join a domain")
  local name = prompt("Domain (empty: any): ")
  local server_id = domain.find_server(name ~= "" and name or nil)
  if not server_id then
    show("No BlockOS server answered. Is it on, and in modem range?", true)
    pause()
    return false
  end
  local hostname = prompt("Name for this computer: ")
  local roles = session.pick_role(domain.role_list(server_id) or {})
  local user = prompt("Your user name: ")
  local password = prompt("Password: ", true)
  local membership, err = domain.join(server_id, hostname, user, password, roles)
  if not membership then
    show(tostring(err), true)
    pause()
    return false
  end
  show("Joined " .. membership.domain .. " as " .. membership.hostname .. ".")
  pause()
  return true
end

--- Ask for a login until one works.
-- @treturn table blockos.user
function session.login_screen()
  local domain = session.env.domain()
  while true do
    header("Log in to " .. tostring((domain.membership() or {}).domain))
    local user = prompt("User: ")
    local password = prompt("Password: ", true)
    local result, err = domain.login(user, password)
    if result then
      return {
        name = result.user,
        token = result.token,
        groups = result.groups,
        is_admin = false,
        expires = result.expires,
      }
    end
    show(tostring(err), true)
    pause()
  end
end

local function is_admin(groups)
  for _, group in ipairs(groups or {}) do
    if group == "admins" then
      return true
    end
  end
  return false
end

--- One round: get a joined computer and a logged-in user, run the shell, log out.
function session.run_once()
  local domain = session.env.domain()
  if not domain.is_joined() then
    local setup = session.env.server_setup()
    header("This computer is not in a domain yet.")
    print("j  join a domain")
    if setup then
      print("s  set this computer up as the BlockOS server")
    end
    local choice = prompt("> ")
    if choice == "s" and setup then
      local ok, err = setup()
      if not ok then
        show(tostring(err), true)
        pause()
      end
    elseif choice == "j" then
      session.join_screen()
    end
    return
  end
  local user = session.login_screen()
  user.is_admin = is_admin(user.groups)
  blockos.user = user
  header("Welcome, " .. user.name .. ".")
  session.env.run_shell()
  pcall(domain.call, "logout")
  blockos.user = nil
  if blockos.restart_after_logout then
    -- An update was installed while someone was logged in (see the roles service).
    session.env.reboot()
  end
end

--- The session task: rounds forever.
function session.run()
  while true do
    session.run_once()
  end
end

return session

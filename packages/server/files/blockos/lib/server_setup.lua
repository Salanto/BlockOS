--- Setting a computer up as the BlockOS server: a new domain, its first admin, and the
-- server joined to its own domain (it is a computer of the domain like any other, so its
-- login screen and tools work the same way; it simply talks to itself).
-- @module server_setup

local directory = import("directory")
local fsx = import("fsx")
local paths = import("paths")

local server_setup = {}

--- The name the server computer gets in its domain.
server_setup.HOSTNAME = "server"

--- Create the domain.
-- @tparam string domain_name e.g. "home"
-- @tparam string admin
-- @tparam string password
-- @treturn[1] true
-- @treturn[2] nil
-- @treturn[2] string error message
function server_setup.setup(domain_name, admin, password)
  if fsx.read_table(paths.state("directory")) then
    return nil, "this computer already serves a domain"
  end
  local dir = directory.new()
  local ok, err = dir.create(domain_name, admin, password)
  if not ok then
    return nil, err
  end
  local joined = assert(dir.join(os.getComputerID(), server_setup.HOSTNAME))
  fsx.write_table(paths.state("sessions"), dir.sessions)
  fsx.write_table(paths.state("domain"), {
    domain = joined.domain,
    server_id = os.getComputerID(),
    hostname = joined.hostname,
    computer_token = joined.computer_token,
  })
  -- Written last: the server service starts serving once it sees the directory.
  fsx.write_table(paths.state("directory"), dir.data)
  os.setComputerLabel(server_setup.HOSTNAME)
  return true
end

--- Ask for the domain and the first admin on this computer's screen.
-- @treturn[1] true
-- @treturn[2] nil
-- @treturn[2] string error message
function server_setup.interactive()
  print("A new domain. Every other computer joins it.")
  write("Domain name (e.g. home): ")
  local domain_name = read()
  write("First admin's user name: ")
  local admin = read()
  write("Password: ")
  local password = read("*")
  write("Password again: ")
  if read("*") ~= password then
    return nil, "the passwords differ"
  end
  local ok, err = server_setup.setup(domain_name, admin, password)
  if ok then
    print("Domain " .. domain_name .. " is ready. Log in as " .. admin .. ".")
    sleep(2)
  end
  return ok, err
end

return server_setup

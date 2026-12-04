-- The BlockOS supervisor: run by the loader (/startup.lua) with the tree's path. It is
-- not an OS kernel (CC:Tweaked is): it starts and supervises services and the session
-- inside this one Lua VM.
--
-- Sets up `import` (the module loader) and the `blockos` table, tidies writes that were
-- cut short, then runs the services and the session side by side in one scheduler. It
-- never returns on purpose: if it does, the loader logs it and reboots.

local root = ... or "/blockos"

-- import(name): load /blockos/lib/<name>.lua once. Modules share the global
-- environment but set no globals of their own (luacheck checks that).
local loaded = {}
local function import(name)
  local module = loaded[name]
  if module ~= nil then
    return module
  end
  local path = fs.combine(root, "lib/" .. name .. ".lua")
  local chunk, load_error = loadfile(path, "t", _ENV)
  if not chunk then
    error("cannot load module " .. name .. ": " .. tostring(load_error), 2)
  end
  module = chunk(name)
  loaded[name] = module
  return module
end
_G.import = import

local paths = import("paths")
-- The tree sits at <prefix>/blockos: "" on a computer, a sandbox in tests.
paths.prefix = fs.getDir(root)
local fsx = import("fsx")
local log = import("log")
local scheduler = import("scheduler")
local services = import("services")

fsx.finish_interrupted_writes(paths.top("etc/blockos"))
log.write("INFO", "supervisor", "booting")

local tasks = scheduler.new()
local supervisor = services.new(tasks)

--- What programs may use. More is added as BlockOS grows (the user, the network).
_G.blockos = {
  services = supervisor,
  spawn = tasks.spawn,
}

-- The domain client sets rpc's credentials (the user's and this computer's tokens).
import("domain")

-- BlockOS commands come first on the shell's path.
if shell then
  shell.setPath(fs.combine(root, "bin") .. ":" .. shell.path())
end

supervisor.start_all(paths.services())

-- The session: the login screen, then the user's shell (see session). The shell is a
-- child of the shell that ran the loader; a top-level shell would run the startup files
-- (the loader) again.
tasks.spawn("session", function()
  import("session").run()
end, { terminate = true })

tasks.run()
error("every task ended", 0)

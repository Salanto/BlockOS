-- server service: serves `blockos.domain` for every computer of the domain, and hosts
-- the domain's name with rednet so new computers can find it.
local directory = import("directory")
local domain = import("domain")
local fsx = import("fsx")
local net = import("net")
local paths = import("paths")
local rpc = import("rpc")
local server_handlers = import("server_handlers")

return {
  name = "server",
  description = "Accounts, login, computers and names for the domain",
  run = function(ctx)
    local data_path, sessions_path = paths.state("directory"), paths.state("sessions")
    local dir = directory.new(fsx.read_table(data_path), fsx.read_table(sessions_path))
    if not dir.data.domain then
      ctx.log.warn("no domain yet: run server setup")
      while not (fsx.read_table(data_path) or {}).domain do
        sleep(5)
      end
      dir = directory.new(fsx.read_table(data_path), fsx.read_table(sessions_path))
    end
    local function save()
      local ok, err = pcall(function()
        fsx.write_table(data_path, dir.data)
        fsx.write_table(sessions_path, dir.sessions)
      end)
      if not ok then
        ctx.log.error("could not save the directory: %s", tostring(err))
      end
    end
    net.open_modems()
    if not pcall(rednet.host, domain.PROTOCOL, dir.data.domain) then
      error("another computer already serves a domain called " .. dir.data.domain, 0)
    end
    ctx.log.info("serving the domain %s", dir.data.domain)
    rpc.serve(domain.PROTOCOL, server_handlers.new(dir, save))
  end,
}

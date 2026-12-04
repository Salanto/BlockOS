-- status service: tells the server how this computer is (version, services, problems)
-- at start and every few minutes. Failed services are problems; the server turns them
-- into alerts.
local config = import("config")
local domain = import("domain")
local installer = import("installer")

config.define("blockos.status.interval", {
  description = "Seconds between status reports to the server.",
  default = 300,
  type = "number",
})

local function build_report()
  local base = installer.installed().base
  local services, problems = {}, {}
  for name, entry in pairs(blockos.services.status()) do
    services[name] = entry.state
    if entry.state == "failed" then
      problems[#problems + 1] = { key = "service/" .. name, level = "error",
        text = "The service " .. name .. " failed: " .. tostring(entry.error) }
    end
  end
  return {
    version = base and base.manifest.version or nil,
    services = services,
    problems = problems,
  }
end

return {
  name = "status",
  description = "Reports this computer's status to the server",
  run = function(ctx)
    while true do
      if domain.is_joined() then
        local ok, err = domain.report(build_report())
        if not ok then
          ctx.log.warn("status not sent: %s", tostring(err))
        end
      end
      sleep(config.get("blockos.status.interval"))
    end
  end,
}

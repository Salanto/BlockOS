-- roles service: keeps this computer's packages as its roles say. It checks shortly after
-- boot, every half hour, and at once on the event `blockos_update_now` (pkg update).
-- After an install it restarts the computer when nobody is logged in; otherwise the
-- update applies after logout (the session restarts the computer then).
local config = import("config")
local domain = import("domain")
local updater = import("updater")

config.define("blockos.update.interval", {
  description = "Seconds between checks for package updates from the server.",
  default = 1800,
  type = "number",
})

local function check(ctx)
  local changes, err = updater.run()
  if not changes then
    ctx.log.warn("update check: %s", tostring(err))
    return
  end
  local ok, groups_error = updater.ensure_groups()
  if not ok then
    ctx.log.warn("could not create the packages' groups: %s", tostring(groups_error))
  end
  if #changes == 0 then
    return
  end
  local names = {}
  for _, change in ipairs(changes) do
    names[#names + 1] = change.name .. " " .. tostring(change.to)
  end
  ctx.log.info("installed: %s", table.concat(names, ", "))
  if blockos.user then
    blockos.restart_after_logout = true
  else
    os.reboot()
  end
end

return {
  name = "roles",
  description = "Installs and updates this computer's packages from the server",
  run = function(ctx)
    sleep(5) -- let the network come up
    while true do
      if domain.is_joined() then
        check(ctx)
      end
      local timer = os.startTimer(config.get("blockos.update.interval"))
      repeat
        local event, id = os.pullEvent()
      until (event == "timer" and id == timer) or event == "blockos_update_now"
    end
  end,
}

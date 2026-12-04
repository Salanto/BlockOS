-- net service: opens every modem at boot, and each modem attached later.
local net = import("net")

return {
  name = "net",
  description = "Opens modems for rednet",
  run = function(ctx)
    local opened = net.open_modems()
    ctx.log.info("modems open: %s", #opened > 0 and table.concat(opened, ", ") or "none")
    while true do
      local _, side = os.pullEvent("peripheral")
      if peripheral.hasType(side, "modem") then
        net.open_modems()
        ctx.log.info("modem attached: %s", side)
      end
    end
  end,
}

-- position service: a computer that never moves saves its position the moment it has a
-- GPS fix (net.position keeps it), at boot and whenever a wireless or ender modem is
-- attached. So: put a modem on for a few seconds, take it off, and the computer still
-- knows where it is. Turtles and pocket computers move: they always ask GPS.

local function try(ctx)
  local pos, source = import("net").position(2)
  if pos and source == "gps" then
    ctx.log.info("position %d %d %d from GPS, saved", pos.x, pos.y, pos.z)
  end
end

local function is_wireless_modem(name)
  return peripheral.getType(name) == "modem" and peripheral.call(name, "isWireless")
end

local function run(ctx)
  try(ctx)
  while true do
    local _, name = os.pullEvent("peripheral")
    if is_wireless_modem(name) then
      sleep(1) -- let rednet open it first
      try(ctx)
    end
  end
end

return {
  name = "position",
  description = "Saves where this computer is from GPS, for when its modem is gone",
  after = { "net" },
  restart = "on-failure",
  condition = function()
    return import("net").is_stationary()
  end,
  run = run,
}

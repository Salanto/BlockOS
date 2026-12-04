--- Modems. Every modem is opened for rednet: wireless and ender modems are how computers
-- talk; a wired modem carries rednet too, which costs nothing and lets a computer on
-- cable alone still be reached. Rednet drops the copy of a message that arrives twice.
-- @module net

local net = {}

--- Open every attached modem for rednet.
-- @tparam[opt] table api The peripheral API (tests pass a fake).
-- @treturn {string...} The modems now open.
function net.open_modems(api)
  api = api or peripheral
  local opened = {}
  for _, name in ipairs(api.getNames()) do
    if api.hasType(name, "modem") then
      if not rednet.isOpen(name) then
        rednet.open(name)
      end
      opened[#opened + 1] = name
    end
  end
  table.sort(opened)
  return opened
end

--- Can this computer reach others (any modem open)?
-- @treturn boolean
function net.is_online()
  return rednet.isOpen()
end

--- Does this computer have a wireless or ender modem (the way computers talk)?
-- @tparam[opt] table api The peripheral API.
-- @treturn boolean
function net.has_wireless(api)
  api = api or peripheral
  for _, name in ipairs(api.getNames()) do
    if api.hasType(name, "modem") then
      local modem = api.wrap(name)
      if modem.isWireless and modem.isWireless() then
        return true
      end
    end
  end
  return false
end

return net

-- terminal: this computer as a terminal (an input chest and an output chest).
--
--   terminal          which room and chests this terminal uses
--   terminal setup    set it up: drop an item into each chest when asked

local args = { ... }
local storage_terminal = import("storage_terminal")

if args[1] == "setup" then
  print("Terminal setup. Both chests need a wired modem on the storage room's cable.")
  local config, err = storage_terminal.setup({
    say = print,
    ask = function(text)
      if text then
        write(text)
      end
      return read()
    end,
  })
  if not config then
    printError(tostring(err))
    return
  end
  print("Done: input " .. config.input .. ", output " .. config.output .. " in " .. config.room
    .. ". Anything put into the input is stored; 'storage' gets items to the output.")
  return
end

local config = storage_terminal.config()
if not config then
  print("This computer is not a terminal yet: terminal setup")
  return
end
print("Room:   " .. config.room)
print("Input:  " .. config.input)
print("Output: " .. config.output)

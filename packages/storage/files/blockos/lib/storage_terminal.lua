--- Terminals: a computer by an input chest (whatever goes in is stored) and an output
-- chest (fetched items come out). Both chests sit on a storage room's cable.
--
-- Setting one up is one step on the terminal computer: drop any item into the input
-- chest, then into the output chest; the room sees which chest changed each time. The
-- terminal remembers its room and output in etc/blockos/terminal.
-- @module storage_terminal

local fsx = import("fsx")
local paths = import("paths")
local storage = import("storage")

local storage_terminal = {}

--- What the setup uses (tests replace these).
storage_terminal.env = {
  rooms = storage.rooms,
  call = storage.call,
  hostname = function() return os.getComputerLabel() or ("terminal-" .. os.getComputerID()) end,
}

--- This computer's terminal, if it is one: { room, room_id, input, output }.
-- @treturn table|nil
function storage_terminal.config()
  return fsx.read_table(paths.state("terminal"))
end

-- Ask the room which chest the player drops an item into.
local function find_chest(room_id, which, screen)
  local started, err = storage_terminal.env.call(room_id, "find_start")
  if not started then
    return nil, err
  end
  screen.say("Drop any item into the " .. which .. " chest, then press Enter.")
  screen.ask()
  local found, finish_error = storage_terminal.env.call(room_id, "find_finish",
    { id = started.id })
  if not found then
    return nil, finish_error
  end
  if #found.changed == 0 then
    return nil, "no chest on the room's cable changed: is the " .. which
      .. " chest connected to it with a wired modem (switched on, red)?"
  end
  if #found.changed > 1 then
    return nil, "several chests changed at once (" .. table.concat(found.changed, ", ")
      .. "); try again without touching other chests"
  end
  return found.changed[1]
end

--- Set this computer up as a terminal.
-- @tparam table screen { say = function(text), ask = function(text?) -> string }
-- @treturn[1] table The terminal's config.
-- @treturn[2] nil
-- @treturn[2] string error message
function storage_terminal.setup(screen)
  local rooms, err = storage_terminal.env.rooms()
  if not rooms or #rooms == 0 then
    return nil, "no storage room found" .. (err and (": " .. tostring(err)) or "")
  end
  local chosen = rooms[1]
  if #rooms > 1 then
    for index, found in ipairs(rooms) do
      screen.say(index .. "  " .. found.hostname)
    end
    chosen = rooms[tonumber(screen.ask("Which storage room are the chests connected to? "))]
    if not chosen then
      return nil, "no such room"
    end
  end
  local input, input_error = find_chest(chosen.id, "input", screen)
  if not input then
    return nil, input_error
  end
  local output, output_error = find_chest(chosen.id, "output", screen)
  if not output then
    return nil, output_error
  end
  if input == output then
    return nil, "the input and the output must be two different chests"
  end
  local saved, save_error = storage_terminal.env.call(chosen.id, "terminal_set",
    { name = storage_terminal.env.hostname(), input = input, output = output })
  if not saved then
    return nil, save_error
  end
  local config = { room = chosen.hostname, room_id = chosen.id, input = input, output = output }
  fsx.write_table(paths.state("terminal"), config)
  return config
end

return storage_terminal

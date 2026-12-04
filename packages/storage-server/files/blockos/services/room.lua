-- room service: this computer is a storage room. It reads the inventories on its cable,
-- empties the input chests into storage every half second, answers requests
-- (blockos.storage) and pushes count changes to the computers watching.
--
-- Input and output chests are set in etc/blockos/room: { roles = { [name] = "input" |
-- "output" } } (terminal setup fills it in).
local domain = import("domain")
local fsx = import("fsx")
local paths = import("paths")
local room = import("room")
local rpc = import("rpc")
local storage = import("storage")

local INPUT_SECONDS = 0.5
local FULL_READ_SECONDS = 60

-- Fetching and sorting move items: a logged-in user asks. Looking is open to every
-- computer of the domain (boards, the catalogue).
local function require_user(ctx)
  return domain.validate(ctx.token)
end

return {
  name = "room",
  description = "Counts this storage room's chests, stores inputs, delivers items",
  run = function(ctx)
    local config = fsx.read_table(paths.state("room")) or {}
    local the_room = room.new({ roles = config.roles })
    local hostname = (domain.membership() or {}).hostname or ("#" .. os.getComputerID())
    the_room.read_all()
    local count = 0
    for _ in pairs(the_room.counts) do
      count = count + 1
    end
    ctx.log.info("%d inventories, %d kinds of item", #the_room.names(), count)

    local subscribers = {} -- [computer id] = lease end (os.clock)
    local function publish()
      local changes = the_room.take_changes()
      if not changes then
        return
      end
      local now = os.clock()
      local event = storage.changed_event(hostname, changes)
      for id, until_clock in pairs(subscribers) do
        if until_clock < now then
          subscribers[id] = nil
        else
          rednet.send(id, event, storage.PROTOCOL)
        end
      end
    end

    local handlers = {
      catalogue = rpc.handler(storage.OPS.catalogue, function()
        return { room = hostname, items = the_room.catalogue() }
      end),
      subscribe = rpc.handler(storage.OPS.subscribe, function(request)
        subscribers[request.sender] = os.clock() + storage.SUBSCRIBE_SECONDS
        return { lease = storage.SUBSCRIBE_SECONDS }
      end),
      fetch = rpc.handler(storage.OPS.fetch, function(request, args)
        local user, err = require_user(request)
        if not user then
          return nil, err
        end
        local moved, fetch_error = the_room.fetch(args.item, math.floor(args.count), args.to)
        publish()
        if not moved then
          return nil, fetch_error
        end
        return { moved = moved }
      end),
      sort = rpc.handler(storage.OPS.sort, function(request)
        local user, err = require_user(request)
        if not user then
          return nil, err
        end
        local moved = the_room.sort()
        publish()
        return { moved = moved }
      end),
    }

    local registered, register_error = domain.register_service(storage.SERVICE)
    if not registered then
      ctx.log.warn("could not register as a storage room: %s", tostring(register_error))
    end

    blockos.spawn("room requests", function()
      rpc.serve(storage.PROTOCOL, handlers)
    end)
    blockos.spawn("room full read", function()
      while true do
        sleep(FULL_READ_SECONDS)
        the_room.with_lock(the_room.read_all)
        publish()
      end
    end)
    -- Inputs, on their own and often: an item dropped in is stored within a second.
    while true do
      for _, input in ipairs(the_room.inputs()) do
        if the_room.store(input) > 0 then
          publish()
        end
      end
      sleep(INPUT_SECONDS)
    end
  end,
}

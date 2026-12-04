--- Storage: the protocol between players' computers and storage rooms, declared once,
-- and the client side of it.
--
-- A room serves `blockos.storage` (rpc) and pushes `changed` events to computers that
-- subscribed (a lease, renewed while they watch):
--   catalogue                     { room, items = { [key] = { count, label } } }
--   fetch { item, count, to }     moves items into the inventory `to`; { moved }
--   sort                          packs the room's storage; { moved }
--   subscribe                     changes pushed for SUBSCRIBE_SECONDS; { lease }
--   find_start / find_finish { id }   which inventory a player dropped an item into
--   terminal_set { name, input, output }   a terminal's chests (input stored, output
--                                 receives fetches); terminals: every terminal
--   event changed { room, items = { [key] = count } }   new counts (0: gone)
--
-- Items are named by key: the item id, plus "#" and its NBT hash for variants
-- (an enchanted book, a damaged tool), so different variants never mix.
-- @module storage

local domain = import("domain")
local rpc = import("rpc")
local wire = import("wire")

local storage = {}

storage.PROTOCOL = "blockos.storage"
storage.SERVICE = "storage-room"
storage.CHANGED_TOPIC = "changed"
storage.SUBSCRIBE_SECONDS = 60

local ITEM = { type = "string", max = 160 }

storage.OPS = {
  catalogue = {},
  fetch = {
    item = ITEM,
    count = { type = "number", min = 1 },
    to = { type = "string", max = 64 },
  },
  sort = {},
  subscribe = {},
  find_start = {},
  find_finish = { id = { type = "string", max = 32 } },
  terminal_set = {
    name = { type = "string", max = 24 },
    input = { type = "string", max = 64 },
    output = { type = "string", max = 64 },
  },
  terminals = {},
}

storage.CHANGED_SCHEMA = {
  room = { type = "string", max = 24 },
  items = "table",
}

--- The key of a stack as `list()` returns it.
-- @tparam table stack { name, nbt? }
-- @treturn string
function storage.key(stack)
  if stack.nbt then
    return stack.name .. "#" .. stack.nbt
  end
  return stack.name
end

--- The changed event a room pushes.
-- @tparam string room
-- @tparam table items [key] = count
-- @treturn table
function storage.changed_event(room, items)
  local data = { room = room, items = items }
  assert(wire.validate(data, storage.CHANGED_SCHEMA))
  return wire.event(storage.CHANGED_TOPIC, data)
end

--- The storage rooms of the domain: { { hostname, id } }.
function storage.rooms()
  return domain.find_service(storage.SERVICE)
end

--- Call a room.
-- @tparam number room_id
-- @tparam string op
-- @tparam[opt] table args
function storage.call(room_id, op, args)
  return rpc.call(room_id, storage.PROTOCOL, op, args or {}, { timeout = 5 })
end

return storage

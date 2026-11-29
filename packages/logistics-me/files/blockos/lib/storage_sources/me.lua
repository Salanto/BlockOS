--- Storage source: an AE2 ME system through an Advanced Peripherals ME Bridge (peripheral
-- type "meBridge", AP 0.7 for Minecraft 1.20.1) on the node's storage network. The whole
-- ME system is one storage block: its items count as stock, requests take from it and
-- sorting puts items into it like into any storage chest.
--
-- An ME system has no slots, so list() numbers its item types and push() exports by item
-- (exportItemToPeripheral); pull() imports from a chest (importItemFromPeripheral). Both
-- name the chest by its peripheral name on the wired network, as the bridge's docs ask.
-- @module storage_sources.me

local logistics = import("logistics")

local me = {}

me.kind = "me"

--- The peripheral API to use (tests replace it with a stub).
me.peripheral = peripheral

--- This source moves items to and from blocks of other sources (chests) itself.
me.crosses = true

-- The item list of each bridge from its last list() call: slot -> stack.
local listed = {}

function me.describe()
  return "AE2 ME systems (Advanced Peripherals ME Bridge)"
end

--- An ME system is storage until someone says otherwise.
function me.default_role()
  return "storage"
end

--- @treturn {string...} Names of every ME Bridge on the network.
function me.detect()
  local found = {}
  for _, name in ipairs(me.peripheral.getNames()) do
    if me.peripheral.hasType(name, "meBridge") then
      found[#found + 1] = name
    end
  end
  return found
end

-- Call a method of the bridge (through the node's scoped view: it has wrap, not call).
local function call(name, method, ...)
  local bridge = me.peripheral.wrap(name)
  if not bridge or type(bridge[method]) ~= "function" then
    error("no ME Bridge called " .. tostring(name) .. " (or it lacks " .. method .. ")", 0)
  end
  return bridge[method](...)
end

-- An AP item entry as a stack: { name, count, nbt? }. The nbt is AP's hash string.
local function stack_of(entry)
  if type(entry) ~= "table" or type(entry.name) ~= "string" then
    return nil
  end
  local count = tonumber(entry.amount or entry.count) or 0
  if count < 1 then
    return nil
  end
  local nbt = type(entry.nbt) == "string" and entry.nbt ~= "" and entry.nbt or nil
  return { name = entry.name, count = count, nbt = nbt,
    label = logistics.display_name(entry.displayName, entry.name) }
end

local function items_of(name)
  local items = call(name, "listItems")
  if type(items) ~= "table" then
    error("the ME system did not answer (is it powered?)", 0)
  end
  return items
end

-- Item types use bytes, not slots: the fill bar shows bytes when AP offers them.
local function fill_of(name)
  local ok_used, used = pcall(call, name, "getUsedItemStorage")
  local ok_total, total = pcall(call, name, "getTotalItemStorage")
  if ok_used and ok_total and type(used) == "number" and type(total) == "number" then
    return { used = used, size = total }
  end
  return {}
end

--- Add up the items in the ME system.
-- @tparam string name The bridge.
-- @treturn table [item key] = { count, label }
-- @treturn table fill { used, size }
function me.read(name)
  local items = {}
  for _, entry in ipairs(items_of(name)) do
    local stack = stack_of(entry)
    if stack then
      local key = logistics.item_key(stack)
      local found = items[key] or { count = 0, label = stack.label or stack.name }
      found.count = found.count + stack.count
      items[key] = found
    end
  end
  return items, fill_of(name)
end

--- @tparam string name
-- @treturn table [slot] = { name, count, nbt? }: one "slot" per item type
function me.list(name)
  local slots = {}
  for _, entry in ipairs(items_of(name)) do
    local stack = stack_of(entry)
    if stack then
      slots[#slots + 1] = stack
    end
  end
  listed[name] = slots
  return slots
end

--- Export items to a block on the same wired network.
-- @tparam string from The bridge.
-- @tparam string to Peripheral name of the target block.
-- @tparam number slot A slot from the last list().
-- @tparam[opt] number limit
-- @treturn number How many moved.
function me.push(from, to, slot, limit)
  local stack = (listed[from] or {})[slot]
  if not stack then
    return 0
  end
  local filter = { name = stack.name, count = math.min(limit or stack.count, stack.count),
    nbt = stack.nbt }
  local moved, err = call(from, "exportItemToPeripheral", filter, to)
  if type(moved) ~= "number" then
    error(tostring(err or "the ME system did not export"), 0)
  end
  stack.count = stack.count - moved
  return moved
end

--- Import one stack from a block on the same wired network into the ME system.
-- @tparam string into The bridge.
-- @tparam string from Peripheral name of the block.
-- @tparam table stack { name, count, nbt? } as listed there
-- @treturn number How many moved.
function me.pull(into, from, stack)
  local filter = { name = stack.name, count = stack.count, nbt = stack.nbt }
  local moved, err = call(into, "importItemFromPeripheral", filter, from)
  if type(moved) ~= "number" then
    error(tostring(err or "the ME system did not import"), 0)
  end
  return moved
end

return me

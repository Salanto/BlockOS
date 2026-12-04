--- Item logistics: empty input chests into storage and deliver requests to
-- output chests.
--
-- Works on the inventory list from logistics_sources.read_all. Items only move
-- between blocks of the same source, using the source's optional `list` and
-- `push` (for chests: CC's pushItems, which needs both blocks on the node's
-- storage network). Every peripheral call takes a game tick, so the
-- work per round is capped.
-- @module logistics_sorting

local logistics = import("logistics")

local logistics_sorting = {}

--- At most this many moves per sorting round (each takes about a tick).
logistics_sorting.MAX_MOVES = 32

local function can_move(source)
  return type(source.list) == "function" and type(source.push) == "function"
end

-- Can items go between two blocks: the same source, or one that moves items to and from
-- other sources itself (an ME system: source.crosses).
local function reaches(a, b)
  return a == b or a.crosses == true or b.crosses == true
end

-- Move a stack from one block to another (pcall-style results: ok, moved). Into a
-- crossing source (an ME system) it is pulled in, since a chest cannot push into it.
local function move(from, to, slot, stack, limit, to_slot)
  if from.source ~= to.source and not from.source.crosses and to.source.pull then
    local count = math.min(limit or stack.count, stack.count)
    return pcall(to.source.pull, to.handle, from.handle,
      { name = stack.name, nbt = stack.nbt, count = count })
  end
  return pcall(from.source.push, from.handle, to.handle, slot, limit, to_slot)
end

-- Does a block (as last read) hold the item: a key, or a plain id for any variant?
local function holds(inventory, item)
  return inventory.items ~= nil and logistics.count_of(inventory.items, item) > 0
end

local function append(list, more)
  for _, entry in ipairs(more) do
    list[#list + 1] = entry
  end
  return list
end

-- Storage blocks of the same source, the ones already holding the item first (to top up
-- stacks there), then the rest in their usual order.
--   "store": where an item may go. Chests whose filter names it first, then chests
--     without a filter; never a filtered chest that does not take it.
--   "take": where it may come from: any storage chest.
local function storage_targets(inventories, source, item, purpose)
  local groups = { {}, {}, {}, {} }
  for _, inventory in ipairs(inventories) do
    -- The second half of a double chest is the same slots as its first half: use one.
    if inventory.role == "storage" and not inventory.twin_of
      and reaches(inventory.source, source) then
      local group = nil
      if purpose == "store" then
        if logistics.filter_accepts(inventory.filter, item) then
          group = inventory.filter and 1 or 3
        end
      else
        group = 1
      end
      if group then
        group = group + (holds(inventory, item) and 0 or 1)
        groups[group][#groups[group] + 1] = inventory
      end
    end
  end
  local list = {}
  for _, group in ipairs(groups) do
    append(list, group)
  end
  return list
end

-- Move one input slot into storage. Returns moves made and the first error.
-- Does a chest of this node have a filter that takes the item?
local function has_local_filter(inventories, key)
  for _, inventory in ipairs(inventories) do
    if inventory.role == "storage" and not inventory.twin_of
      and inventory.filter and logistics.filter_accepts(inventory.filter, key) then
      return true
    end
  end
  return false
end

-- An item a filtered chest on another node takes (away(key) is true) goes from an input
-- into this node's port, for the controller to carry there; counted in `sent`.
local function send_away(inventories, input, slot, stack, on_move, sent)
  local port = nil
  for _, inventory in ipairs(inventories) do
    if inventory.role == "port" and inventory.source == input.source then
      port = inventory
      break
    end
  end
  if not port then
    return false
  end
  local key = logistics.item_key(stack)
  local ok, moved = move(input, port, slot, stack)
  if not ok or (moved or 0) == 0 then
    return false
  end
  sent[key] = (sent[key] or 0) + moved
  if on_move then
    on_move(input.handle, port.handle, key, moved)
  end
  return true
end

local function sort_slot(inventories, input, slot, stack, moves_left, on_move, options)
  options = options or {}
  local remaining = stack.count
  local moves = 0
  local key = logistics.item_key(stack)
  -- Filtered chests win across the network: an item another node has a filtered chest
  -- for (and this one has not) leaves through the port instead of into local storage.
  if options.away and input.role == "input" and options.away(key)
    and not has_local_filter(inventories, key)
    and send_away(inventories, input, slot, stack, on_move, options.sent) then
    return 1, nil
  end
  for _, target in ipairs(storage_targets(inventories, input.source, key, "store")) do
    if remaining <= 0 or moves >= moves_left then
      break
    end
    local ok, moved = move(input, target, slot, stack)
    moves = moves + 1
    if not ok then
      return moves, tostring(moved)
    end
    remaining = remaining - (moved or 0)
    if (moved or 0) > 0 and on_move then
      on_move(input.handle, target.handle, key, moved)
    end
  end
  return moves, nil
end

--- Empty every input block (and port) into storage (one capped round).
-- @tparam {table...} inventories From logistics_sources.read_all.
-- @tparam[opt] function on_move function(from, to, item, count), per move made
-- @tparam[opt] boolean skip_ports Leave ports alone (an item is crossing right now).
-- @tparam[opt] function away function(item) -> true when a filtered chest on another node
--   takes it: from an input it goes into the port instead (see sort_slot)
-- @treturn number Moves made.
-- @treturn {table...} failures: { handle, error }, for the log
-- @treturn table [item] = count put into the port for other nodes, and what the port
--   holds that no chest here takes (only with `away`: the node can send items on)
function logistics_sorting.sort_inputs(inventories, on_move, skip_ports, away)
  local moves = 0
  local failures = {}
  local options = { away = away, sent = {}, homeless = away and {} or nil }
  for _, input in ipairs(inventories) do
    -- A port with items just sent away this round waits: the controller carries them off
    -- right after (or, if it cannot, the next round sorts them here).
    local is_port = input.role == "port" and not skip_ports and next(options.sent) == nil
    local is_input = input.role == "input" or is_port
    if is_input and can_move(input.source) then
      local ok, slots = pcall(input.source.list, input.handle)
      if not ok then
        failures[#failures + 1] = { handle = tostring(input.handle), error = tostring(slots) }
      else
        for slot, stack in pairs(slots) do
          if moves >= logistics_sorting.MAX_MOVES then
            return moves, failures, options.sent
          end
          local key = logistics.item_key(stack)
          -- Something in the port no chest here takes (a filtered node got it): it goes on
          -- to a node that can store it (send_homeless), instead of waiting forever.
          local is_homeless = input.role == "port" and options.homeless
            and #storage_targets(inventories, input.source, key, "store") == 0
          if is_homeless then
            options.homeless[key] = (options.homeless[key] or 0) + stack.count
          end
          local made, err = 0, nil
          if not is_homeless then
            made, err = sort_slot(inventories, input, slot, stack,
              logistics_sorting.MAX_MOVES - moves, on_move, options)
          end
          moves = moves + made
          if err then
            failures[#failures + 1] = { handle = tostring(input.handle), error = err }
            break
          end
        end
      end
    end
  end
  -- Port items no chest here takes go along with what was sent away.
  for key, count in pairs(options.homeless or {}) do
    options.sent[key] = (options.sent[key] or 0) + count
  end
  return moves, failures, options.sent
end

local function find_block(inventories, role, handle)
  for _, inventory in ipairs(inventories) do
    local is_wanted = handle == nil or inventory.handle == handle
    if inventory.role == role and is_wanted and can_move(inventory.source) then
      return inventory
    end
  end
  return nil
end

local function find_output(inventories, handle)
  return find_block(inventories, "output", handle)
end

-- Take up to `wanted` of an item out of one storage block into the output.
local function take_from(storage, output, item, wanted, on_move, to_slot)
  local ok, slots = pcall(storage.source.list, storage.handle)
  if not ok then
    return 0
  end
  local moved_total = 0
  for slot, stack in pairs(slots) do
    if moved_total >= wanted then
      break
    end
    local key = logistics.item_key(stack)
    if logistics.item_matches(key, item) then
      local pushed, moved = move(storage, output, slot, stack, wanted - moved_total, to_slot)
      if not pushed or (moved or 0) == 0 then
        -- The output is full (or gone): no point in trying more slots.
        return moved_total, true
      end
      moved_total = moved_total + moved
      if on_move then
        on_move(storage.handle, output.handle, key, moved)
      end
    end
  end
  return moved_total, false
end

--- Deliver items from storage to an output block.
-- @tparam {table...} inventories From logistics_sources.read_all.
-- @tparam string item Item id.
-- @tparam number count How many.
-- @tparam[opt] string output_handle Which output block; default the first one.
-- @tparam[opt] function on_move function(from, to, item, count), per move made
-- @treturn[1] table { moved, output } (moved may be less than count)
-- @treturn[2] nil
-- @treturn[2] string error message
function logistics_sorting.request(inventories, item, count, output_handle, on_move)
  local output = find_output(inventories, output_handle)
  if not output then
    return nil, "no output chest: give one the 'output' role in the Storage tab"
  end
  return logistics_sorting.deliver(inventories, item, count, output, on_move)
end

--- Move items from storage into one block (an output, or a port for another node).
-- @tparam {table...} inventories
-- @tparam string item
-- @tparam number count
-- @tparam table target An entry of `inventories`.
-- @tparam[opt] function on_move
-- @treturn table { moved, output }
-- @tparam[opt] number to_slot A slot of the target (a furnace's input or fuel slot).
function logistics_sorting.deliver(inventories, item, count, target, on_move, to_slot)
  local output = target
  local moved = 0
  for _, storage in ipairs(storage_targets(inventories, output.source, item, "take")) do
    if moved >= count then
      break
    end
    if holds(storage, item) then
      local taken, is_output_full = take_from(storage, output, item, count - moved, on_move,
        to_slot)
      moved = moved + taken
      if is_output_full then
        break
      end
    end
  end
  return { moved = moved, output = output.handle }
end

--- Tidy: move what plain storage chests hold into this node's filtered chests that take
-- it (`logistics tidy`). Second halves of double chests are left alone.
-- @tparam {table...} inventories
-- @tparam[opt] function on_move
-- @tparam[opt] number max_moves
-- @treturn number items moved
function logistics_sorting.tidy(inventories, on_move, max_moves)
  max_moves = max_moves or logistics_sorting.MAX_MOVES
  local moves, moved_total = 0, 0
  for _, chest in ipairs(inventories) do
    local is_plain = chest.role == "storage" and not chest.filter
      and not chest.twin_of and can_move(chest.source)
    for key, found in pairs(is_plain and chest.items or {}) do
      local left = type(found) == "table" and found.count or found
      for _, target in ipairs(storage_targets(inventories, chest.source, key, "store")) do
        if moves >= max_moves or left <= 0 then
          break
        end
        if target.filter and target ~= chest then
          local moved = take_from(chest, target, key, left, on_move)
          moves, moved_total, left = moves + 1, moved_total + moved, left - moved
        end
      end
    end
  end
  return moved_total
end

--- Move items into a port, for the controller to carry to another node.
-- @treturn[1] table { moved, output }
-- @treturn[2] nil
-- @treturn[2] string error message
function logistics_sorting.to_port(inventories, item, count, port_handle, on_move)
  local port = find_block(inventories, "port", port_handle)
  if not port then
    return nil, "no port called " .. tostring(port_handle)
  end
  return logistics_sorting.deliver(inventories, item, count, port, on_move)
end

--- Move items that arrived in a port on to an output.
-- @treturn[1] table { moved, output }
-- @treturn[2] nil
-- @treturn[2] string error message
function logistics_sorting.from_port(inventories, port_handle, item, count, output_handle,
    on_move)
  local port = find_block(inventories, "port", port_handle)
  local output = find_output(inventories, output_handle)
  if not port then
    return nil, "no port called " .. tostring(port_handle)
  end
  if not output then
    return nil, "no output chest: give one the 'output' role in the Storage tab"
  end
  local moved = take_from(port, output, item, count, on_move)
  -- What is still in the port (an output that was full): tells a full output from a
  -- port the items never reached.
  local left = 0
  local ok, slots = pcall(port.source.list, port.handle)
  for _, stack in pairs(ok and slots or {}) do
    if logistics.item_matches(logistics.item_key(stack), item) then
      left = left + stack.count
    end
  end
  return { moved = moved, output = output.handle, left = left }
end

--- Put one item from storage into a port, so the controller can tell which block on
-- the main cable it is (the one that changed). It is sorted back later.
-- @treturn[1] table { item }
-- @treturn[2] nil
-- @treturn[2] string error message
function logistics_sorting.push_marker(inventories, port_handle, on_move)
  local port = find_block(inventories, "port", port_handle)
  if not port then
    return nil, "no port called " .. tostring(port_handle)
  end
  for _, storage in ipairs(inventories) do
    if storage.role == "storage" and storage.source == port.source
      and storage.items then
      for item in pairs(storage.items) do
        local moved = take_from(storage, port, item, 1, on_move)
        if moved > 0 then
          return { item = item }
        end
      end
    end
  end
  -- Empty storage (everything went to filtered chests elsewhere): an input or output
  -- chest of the node will do as well.
  for _, block in ipairs(inventories) do
    local is_other = block.role == "input" or block.role == "output"
    if is_other and block.source == port.source and can_move(block.source) then
      local ok, slots = pcall(block.source.list, block.handle)
      for _, stack in pairs(ok and slots or {}) do
        local item = logistics.item_key(stack)
        if take_from(block, port, item, 1, on_move) > 0 then
          return { item = item }
        end
      end
    end
  end
  -- Nothing to put in, but the port holds items (an access point's input that went there
  -- before pairing): take one out into an input or output instead; the controller then
  -- looks for the block on the main cable that has one fewer.
  local ok, slots = pcall(port.source.list, port.handle)
  for _, stack in pairs(ok and slots or {}) do
    local item = logistics.item_key(stack)
    for _, block in ipairs(inventories) do
      local is_other = block.role == "input" or block.role == "output"
      if is_other and block.source == port.source and can_move(block.source)
        and take_from(port, block, item, 1, on_move) > 0 then
        return { item = item, out = true }
      end
    end
  end
  return nil, "nothing in its chests to mark the port with"
end

return logistics_sorting

--- A storage room: every inventory on the room computer's cable, its item counts kept in
-- memory, and the moves (storing inputs, fetching, sorting).
--
-- Inventories have a role: storage (the default: counted, items go in and come out),
-- input (emptied into storage) or output (fetched items go there). Counts are read once
-- in full, then kept up to date from the room's own moves; a slow full read now and then
-- catches what players or machines changed by hand.
--
-- Every move is one pushItems between two inventories on the same cable. Moves take
-- turns (with_lock), so two moves never work on a stale picture of the same chest.
-- @module room

local storage = import("storage")

local room = {}

--- Inventories read side by side in one batch (each read costs a game tick).
room.BATCH = 16

--- The peripheral API rooms use unless told otherwise (tests replace it).
room.env = { api = peripheral }

--- Create a room.
-- @tparam table options
--   api     the peripheral API (tests pass fakes)
--   roles   [inventory name] = "input" | "output" (anything else is storage)
-- @treturn table room
function room.new(options)
  local api = options.api or room.env.api
  local self = {
    roles = options.roles or {},
    inventories = {}, -- [name] = { role, size, slots = { [slot] = { key, count } } }
    counts = {},      -- [key] = items in storage
    details = {},     -- [key] = { label, max }
    changed = {},     -- [key] = count, not yet sent to subscribers
    finds = {},       -- [id] = { before = { [name] = total }, touched = { [name] = true } }
  }

  -- An inventory the room moved items into or out of: no answer to "which chest did the
  -- player just use?" (see find_start).
  local function touch(name)
    for _, find in pairs(self.finds) do
      find.touched[name] = true
    end
  end

  local busy = false
  --- Run a move on its own: moves take turns.
  function self.with_lock(fn, ...)
    while busy do
      os.queueEvent("room_wait")
      os.pullEvent("room_wait")
    end
    busy = true
    local results = table.pack(pcall(fn, ...))
    busy = false
    if not results[1] then
      error(results[2], 0)
    end
    return table.unpack(results, 2, results.n)
  end

  local function role_of(name)
    return self.roles[name] or "storage"
  end

  local function set_count(key, count)
    if self.counts[key] ~= count then
      self.counts[key] = count > 0 and count or nil
      self.changed[key] = count
    end
  end

  -- Read one inventory into its slot table (nil when it is gone or failed).
  local function read(name)
    local ok, slots, size = pcall(function()
      local inventory = api.wrap(name)
      return inventory.list(), inventory.size()
    end)
    if not ok or type(slots) ~= "table" then
      return nil
    end
    local result = {}
    for slot, stack in pairs(slots) do
      result[slot] = { key = storage.key(stack), count = stack.count }
    end
    return { role = role_of(name), size = size, slots = result }
  end

  local function recount()
    local totals = {}
    for _, inventory in pairs(self.inventories) do
      if inventory.role == "storage" then
        for _, stack in pairs(inventory.slots) do
          totals[stack.key] = (totals[stack.key] or 0) + stack.count
        end
      end
    end
    for key in pairs(self.counts) do
      if not totals[key] then
        set_count(key, 0)
      end
    end
    for key, count in pairs(totals) do
      set_count(key, count)
    end
  end

  --- The inventories on the cable now.
  -- @treturn {string...}
  function self.names()
    local list = {}
    for _, name in ipairs(api.getNames()) do
      if api.hasType(name, "inventory") then
        list[#list + 1] = name
      end
    end
    table.sort(list)
    return list
  end

  --- Read every inventory (BATCH at a time, side by side) and count again.
  function self.read_all()
    local names = self.names()
    local found = {}
    for first = 1, #names, room.BATCH do
      local readers = {}
      for index = first, math.min(#names, first + room.BATCH - 1) do
        local name = names[index]
        readers[#readers + 1] = function() found[name] = read(name) end
      end
      parallel.waitForAll(table.unpack(readers))
    end
    self.inventories = found
    -- Labels of items seen for the first time (one call each, once).
    for name, inventory in pairs(found) do
      for slot, stack in pairs(inventory.slots) do
        if not self.details[stack.key] then
          self.detail(stack.key, name, slot)
        end
      end
    end
    recount()
  end

  --- Read one inventory again (after a move into it) and count again.
  function self.refresh(name)
    self.inventories[name] = read(name)
    recount()
  end

  --- An item's label and stack size, asked once per item.
  -- @tparam string key
  -- @tparam string inventory_name Where one of it is.
  -- @tparam number slot
  -- @treturn table|nil { label, max }
  function self.detail(key, inventory_name, slot)
    if not self.details[key] then
      local ok, item = pcall(function() return api.wrap(inventory_name).getItemDetail(slot) end)
      if ok and item then
        self.details[key] = { label = item.displayName, max = item.maxCount }
      end
    end
    return self.details[key]
  end

  -- Storage slots holding an item: { { name, slot, count } }.
  local function slots_of(key)
    local list = {}
    for name, inventory in pairs(self.inventories) do
      if inventory.role == "storage" then
        for slot, stack in pairs(inventory.slots) do
          if stack.key == key then
            list[#list + 1] = { name = name, slot = slot, count = stack.count }
          end
        end
      end
    end
    table.sort(list, function(a, b)
      if a.name ~= b.name then
        return a.name < b.name
      end
      return a.slot < b.slot
    end)
    return list
  end

  -- Where an item should go: storage already holding it first, then any with a free slot.
  local function targets_for(key)
    local holding, free = {}, {}
    for name, inventory in pairs(self.inventories) do
      if inventory.role == "storage" then
        local used, has_key = 0, false
        for _, stack in pairs(inventory.slots) do
          used = used + 1
          has_key = has_key or stack.key == key
        end
        if has_key then
          holding[#holding + 1] = name
        elseif used < (inventory.size or 0) then
          free[#free + 1] = name
        end
      end
    end
    table.sort(holding)
    table.sort(free)
    for _, name in ipairs(free) do
      holding[#holding + 1] = name
    end
    return holding
  end

  --- Move everything in an input into storage.
  -- @tparam string input
  -- @treturn number items stored
  function self.store(input)
    return self.with_lock(function()
      local ok, slots = pcall(function() return api.wrap(input).list() end)
      if not ok or type(slots) ~= "table" then
        return 0
      end
      local stored, touched = 0, {}
      for slot, stack in pairs(slots) do
        local key = storage.key(stack)
        self.detail(key, input, slot)
        local left = stack.count
        for _, target in ipairs(targets_for(key)) do
          if left <= 0 then
            break
          end
          local moved_ok, moved = pcall(function()
            return api.wrap(input).pushItems(target, slot)
          end)
          moved = moved_ok and moved or 0
          if moved > 0 then
            left = left - moved
            stored = stored + moved
            touched[target] = true
            touch(target)
            touch(input)
          end
        end
      end
      for name in pairs(touched) do
        self.inventories[name] = read(name)
      end
      recount()
      return stored
    end)
  end

  --- Move items from storage into an inventory on the cable.
  -- @tparam string key
  -- @tparam number count
  -- @tparam string to An inventory's name.
  -- @treturn[1] number items moved (may be fewer than asked: that is all there is)
  -- @treturn[2] nil
  -- @treturn[2] string error message
  function self.fetch(key, count, to)
    if not api.hasType(to, "inventory") then
      return nil, "no inventory called " .. to .. " on this room's cable"
    end
    return self.with_lock(function()
      local moved_total = 0
      for _, source in ipairs(slots_of(key)) do
        if moved_total >= count then
          break
        end
        local ok, moved = pcall(function()
          return api.wrap(source.name).pushItems(to, source.slot, count - moved_total)
        end)
        moved = ok and moved or 0
        if moved > 0 then
          moved_total = moved_total + moved
          touch(source.name)
          touch(to)
          local stack = self.inventories[source.name].slots[source.slot]
          stack.count = stack.count - moved
          if stack.count <= 0 then
            self.inventories[source.name].slots[source.slot] = nil
          end
        end
      end
      recount()
      return moved_total
    end)
  end

  --- Pack storage: merge partial stacks of each item into as few slots as possible.
  -- @treturn number items moved
  function self.sort()
    return self.with_lock(function()
      local moved_total, touched = 0, {}
      local keys = {}
      for key in pairs(self.counts) do
        keys[#keys + 1] = key
      end
      table.sort(keys)
      for _, key in ipairs(keys) do
        local slots = slots_of(key)
        local first = slots[1]
        local max = first and (self.detail(key, first.name, first.slot) or {}).max or 64
        local low, high = 1, #slots
        while low < high do
          local into, from = slots[low], slots[high]
          local room_left = max - into.count
          if room_left <= 0 then
            low = low + 1
          elseif from.count <= 0 then
            high = high - 1
          else
            local ok, moved = pcall(function()
              return api.wrap(from.name).pushItems(into.name, from.slot,
                math.min(room_left, from.count), into.slot)
            end)
            moved = ok and moved or 0
            if moved <= 0 then
              low = low + 1 -- that slot takes no more (a different variant, a full chest)
            else
              into.count, from.count = into.count + moved, from.count - moved
              moved_total = moved_total + moved
              touched[into.name], touched[from.name] = true, true
              touch(into.name)
              touch(from.name)
            end
          end
        end
      end
      for name in pairs(touched) do
        self.inventories[name] = read(name)
      end
      recount()
      return moved_total
    end)
  end

  --- The catalogue: every item in storage with its count and label.
  -- @treturn table [key] = { count, label }
  function self.catalogue()
    local items = {}
    for key, count in pairs(self.counts) do
      local found = self.details[key]
      items[key] = { count = count, label = found and found.label or nil }
    end
    return items
  end

  --- The counts that changed since the last call: [key] = count (0: gone).
  -- @treturn table|nil nil when nothing changed
  function self.take_changes()
    if next(self.changed) == nil then
      return nil
    end
    local changes = self.changed
    self.changed = {}
    return changes
  end

  -- How many items each inventory holds right now (read live).
  local function live_totals()
    local totals = {}
    for _, name in ipairs(self.names()) do
      local ok, slots = pcall(function() return api.wrap(name).list() end)
      local total = 0
      for _, stack in pairs(ok and slots or {}) do
        total = total + stack.count
      end
      totals[name] = total
    end
    return totals
  end

  --- Find a chest, step 1: remember what every inventory holds.
  -- @treturn string The search's id (several players may search at once).
  function self.find_start()
    local id = string.format("f%d", math.random(0, 0x7fffffff))
    self.finds[id] = { before = live_totals(), touched = {} }
    return id
  end

  --- Find a chest, step 2: the inventories whose contents changed since step 1, not
  -- counting the room's own moves.
  -- @tparam string id From find_start.
  -- @treturn {string...}
  function self.find_finish(id)
    local find = self.finds[id]
    self.finds[id] = nil
    if not find then
      return {}
    end
    local changed = {}
    for name, total in pairs(live_totals()) do
      if find.before[name] ~= nil and find.before[name] ~= total and not find.touched[name] then
        changed[#changed + 1] = name
      end
    end
    table.sort(changed)
    return changed
  end

  --- Give inventories their roles (a terminal's input and output).
  -- @tparam table roles [name] = "input" | "output" | nil (back to storage)
  function self.set_roles(roles)
    for name, role in pairs(roles) do
      self.roles[name] = role or nil
      if self.inventories[name] then
        self.inventories[name].role = role or "storage"
      end
    end
    recount()
  end

  --- The input inventories.
  -- @treturn {string...}
  function self.inputs()
    local list = {}
    for name, role in pairs(self.roles) do
      if role == "input" then
        list[#list + 1] = name
      end
    end
    table.sort(list)
    return list
  end

  return self
end

return room

--- Storage sources for logistics nodes.
--
-- Every file in <root>/lib/storage_sources/ is a source. Packages install into
-- the shared /blockos/lib, so a package that adds a new kind of storage (for
-- example an ME bridge) only has to ship one more file there.
--
-- A source returns:
--   kind                  short name, e.g. "inventory"
--   describe()            text for people
--   detect()              -> list of handles (e.g. peripheral names)
--   read(handle)          -> [item] = { count, label }
-- @module logistics_sources

local logistics_sources = {}

local SOURCE_DIR = "lib/storage_sources"

--- How many blocks are read at the same time (see read_all).
logistics_sources.BATCH = 8

--- Load every source module.
-- @tparam[opt] string root System tree (default blockos.root).
-- @tparam[opt] function loader Module loader (default import; tests pass their own).
-- @treturn {table...}
function logistics_sources.load(root, loader)
  loader = loader or import
  root = root or (blockos and blockos.root) or "/blockos"
  local dir = fs.combine(root, SOURCE_DIR)
  local sources = {}
  if not fs.isDir(dir) then
    return sources
  end
  local names = fs.list(dir)
  table.sort(names)
  for _, file in ipairs(names) do
    local name = file:match("^(.-)%.lua$")
    if name then
      local ok, source = pcall(loader, "storage_sources/" .. name)
      if ok and type(source) == "table" and type(source.read) == "function" then
        sources[#sources + 1] = source
      end
    end
  end
  return sources
end

--- Read and add up every item from every source.
-- Only blocks whose role is "storage" are read and counted; inputs, outputs
-- and ignored blocks are listed but not read (their items are in transit,
-- already taken, or not ours). A handle that fails (a chest broken mid-read)
-- is skipped, not an error; it is listed in the failures so the caller can
-- log it.
-- @tparam {table...} sources
-- @tparam[opt] function role_of function(handle, source) -> role; default: all storage
-- @tparam[opt] table options { twins = {}, exclusive = fn }: find double chests seen
--   through two modems (logistics_sources.mark_twins) and count them once
-- @treturn table [item] = { count, label }
-- @treturn number How many storage blocks were read.
-- @treturn {table...} failures: { handle, error } per block that could not be read
-- @treturn {table...} inventories: { handle, role, source, items?, fill? } per
--   block found (items only for storage blocks; fill { used, size } when the
--   source reports it, read here so screens never have to ask the blocks)
-- The contents of a storage block as one comparable text ("key=count;...").
local function signature(inventory)
  local keys = {}
  for key, found in pairs(inventory.items or {}) do
    keys[#keys + 1] = key .. "=" .. tostring(found.count)
  end
  table.sort(keys)
  return table.concat(keys, ";")
end

--- Mark the second half of each double chest (two modems on one inventory): a pair of
-- storage blocks of one source with the same size and the same contents is checked once
-- with source.same_inventory (a one-item probe) and remembered in `twins`; the second
-- half gets `twin_of` and is left out of counting, sorting and requests.
-- @tparam {table...} inventories As read_all fills them.
-- @tparam table twins [handle] = the other half's handle; kept between rounds
-- @tparam[opt] function exclusive Runs a probe under the node's lock: exclusive(fn, ...)
function logistics_sources.mark_twins(inventories, twins, exclusive)
  local by_key = {}
  for _, inventory in ipairs(inventories) do
    inventory.twin_of = nil
    if inventory.role == "storage" and inventory.items and next(inventory.items) then
      local size = inventory.fill and inventory.fill.size or 0
      local key = tostring(inventory.source) .. "|" .. size .. "|" .. signature(inventory)
      by_key[key] = by_key[key] or {}
      table.insert(by_key[key], inventory)
    end
  end
  local seen = {}
  for _, group in pairs(by_key) do
    table.sort(group, function(a, b) return a.handle < b.handle end)
    for index = 2, #group do
      local first, second = group[1], group[index]
      if twins[second.handle] == nil and type(first.source.same_inventory) == "function" then
        local run = exclusive or function(fn, ...) return fn(...) end
        local ok, is_same = pcall(run, first.source.same_inventory, first.handle, second.handle)
        if ok and is_same ~= nil then
          twins[second.handle] = is_same and first.handle or false
        end
      end
      if twins[second.handle] == first.handle then
        second.twin_of = first.handle
        seen[second.handle] = true
      end
    end
  end
  -- A pair whose contents now differ is no pair (a chest was re-placed): ask again later.
  for handle, other in pairs(twins) do
    if other and not seen[handle] then
      twins[handle] = nil
    end
  end
end

function logistics_sources.read_all(sources, role_of, options)
  local totals = {}
  local blocks = 0
  local failures = {}
  local inventories = {}
  local reads = {} -- one function per block to read; run in batches below
  for _, source in ipairs(sources) do
    for _, handle in ipairs(source.detect()) do
      local role = role_of and role_of(handle, source) or "storage"
      local inventory = { handle = handle, role = role, source = source }
      inventories[#inventories + 1] = inventory
      local is_transit = role == "input" or role == "output" or role == "port"
        or role == "machine" or role == "recycle"
      if is_transit and type(source.fill) == "function" then
        reads[#reads + 1] = function()
          local ok, fill = pcall(source.fill, handle)
          inventory.fill = ok and fill or nil
        end
      elseif role == "storage" then
        reads[#reads + 1] = function()
          inventory.read_ok, inventory.items, inventory.fill = pcall(source.read, handle)
        end
      end
    end
  end
  -- Every inventory call costs a game tick; calls from several coroutines share ticks,
  -- so blocks are read BATCH at a time instead of one after another.
  for first = 1, #reads, logistics_sources.BATCH do
    local last = math.min(#reads, first + logistics_sources.BATCH - 1)
    local batch = { table.unpack(reads, first, last) }
    if #batch == 1 then
      batch[1]()
    else
      parallel.waitForAll(table.unpack(batch))
    end
  end
  -- Failed reads hold their error in items: keep it apart, so only real lists compare.
  for _, inventory in ipairs(inventories) do
    local is_read = inventory.read_ok and type(inventory.items) == "table"
    if inventory.role == "storage" and not is_read then
      inventory.read_error, inventory.items = inventory.items, nil
    end
  end
  if options and options.twins then
    logistics_sources.mark_twins(inventories, options.twins, options.exclusive)
  end
  for _, inventory in ipairs(inventories) do
    local is_twin = inventory.twin_of ~= nil
    if is_twin then
      inventory.read_ok = nil
    end
    if inventory.role == "storage" and not is_twin then
      local ok, items, read_error = inventory.read_ok, inventory.items, inventory.read_error
      inventory.read_ok, inventory.read_error = nil, nil
      if not ok or type(items) ~= "table" then
        failures[#failures + 1] = {
          handle = tostring(inventory.handle),
          error = ok and "the source returned no item list" or tostring(read_error),
        }
        inventory.items, inventory.fill = nil, nil
      else
        blocks = blocks + 1
        for item, found in pairs(items) do
          local total = totals[item] or { count = 0, label = found.label }
          total.count = total.count + found.count
          total.label = total.label or found.label
          totals[item] = total
        end
      end
    end
  end
  return totals, blocks, failures, inventories
end

return logistics_sources

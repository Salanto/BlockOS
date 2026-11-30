--- The machine scan (`logistics machines scan`): what the node's storage modem sees, as a
-- first setup. Blocks that are inventories but no containers (furnaces, basins, mod
-- machines) are left alone by default; the scan groups the same machines into station
-- groups ("@furnaces": five furnaces, five stations) and, once ticked, gives them the
-- machine role. Running it again after placing more machines adds them to their group.
--
-- What it cannot see: recipes (taught, from the library, or the ME system), which chests
-- form a cell, and machines with no item handler (they never show up on a modem).
--
-- Known slot layouts let a taught recipe put fuel into the fuel slot and the rest into
-- the input slot (a furnace takes coal in its input slot otherwise).
-- @module logistics_scan

local logistics_scan = {}

--- Slot layouts of well-known blocks: input, fuel and output slot (1-based, as CC counts),
-- and the machine kind (the machine-icons kind, as the library names it): a group of these
-- makes its kind's recipes without any setup (logistics_known).
logistics_scan.LAYOUTS = {
  ["minecraft:furnace"] = { input = 1, fuel = 2, output = 3, kind = "@smelt" },
  ["minecraft:blast_furnace"] = { input = 1, fuel = 2, output = 3, kind = "@blast" },
  ["minecraft:smoker"] = { input = 1, fuel = 2, output = 3, kind = "@smoke" },
}

--- Items that go into a fuel slot.
logistics_scan.FUELS = {
  ["minecraft:coal"] = true,
  ["minecraft:charcoal"] = true,
  ["minecraft:coal_block"] = true,
  ["minecraft:lava_bucket"] = true,
  ["minecraft:blaze_rod"] = true,
  ["minecraft:dried_kelp_block"] = true,
}

-- Mods whose inventories are never machines to sort for (turtles, computers' drives).
local SKIPPED_MODS = { computercraft = true }

--- The block id of a peripheral: its type, else its name without the "_<n>" CC adds.
-- @tparam string handle
-- @tparam[opt] string type_name
-- @treturn string
function logistics_scan.block_id(handle, type_name)
  if type(type_name) == "string" and type_name:find(":") then
    return type_name
  end
  return (tostring(handle):gsub("_%d+$", ""))
end

--- A group name for a block id: "minecraft:furnace" -> "furnaces",
-- "thermal:machine_pulverizer" -> "pulverizers".
-- @tparam string block
-- @treturn string
function logistics_scan.group_name(block)
  local name = block:match(":(.+)$") or block
  name = name:gsub("^machine_", ""):gsub("[^%w_%-]", "_")
  if name:match("[sx]$") or name:match("[cs]h$") then
    return name .. "es"
  end
  if name:match("[^aeiou]y$") then
    return name:sub(1, -2) .. "ies"
  end
  return name .. "s"
end

-- Which group (if any) holds a block, and the groups made of single blocks by block id.
local function index_groups(groups)
  local grouped, by_block = {}, {}
  for name, stations in pairs(groups) do
    for _, station in ipairs(stations) do
      for _, handle in ipairs(station) do
        grouped[handle] = name
      end
    end
    if stations.block and stations[1] and #stations[1] == 1 then
      by_block[stations.block] = name
    end
  end
  return grouped, by_block
end

--- What the scan suggests.
-- @tparam table rows { { handle, role, block, is_configured } }: every block the node
--   sees; is_configured when someone set its role
-- @tparam table groups The crafter's groups.
-- @treturn table { { group, block, handles, is_new, layout } }, sorted by group
function logistics_scan.propose(rows, groups)
  local grouped, by_block = index_groups(groups)
  local found = {}
  for _, row in ipairs(rows) do
    local is_candidate = row.role == "machine"
      or (row.role == "ignore" and not row.is_configured)
    local mod = tostring(row.block):match("^([^:]+):")
    if is_candidate and not grouped[row.handle] and not SKIPPED_MODS[mod or ""]
      and not row.is_missing then
      found[row.block] = found[row.block] or {}
      table.insert(found[row.block], row.handle)
    end
  end
  local proposals, taken = {}, {}
  local blocks = {}
  for block in pairs(found) do
    blocks[#blocks + 1] = block
  end
  table.sort(blocks)
  for _, block in ipairs(blocks) do
    local handles = found[block]
    table.sort(handles)
    local name, is_new = by_block[block], false
    if not name then
      is_new = true
      local base = logistics_scan.group_name(block)
      name = base
      local suffix = 2
      while groups[name] or taken[name] do
        name, suffix = base .. "-" .. suffix, suffix + 1
      end
    end
    taken[name] = true
    proposals[#proposals + 1] = { group = name, block = block, handles = handles,
      is_new = is_new, layout = logistics_scan.LAYOUTS[block] }
  end
  table.sort(proposals, function(a, b) return a.group < b.group end)
  return proposals
end

--- Take a suggestion over: machine role for its blocks, one station each in its group.
-- @tparam table proposal From propose.
-- @tparam table crafter
-- @tparam table node
-- @treturn[1] number stations in the group now
-- @treturn[2] nil
-- @treturn[2] string error message
function logistics_scan.apply(proposal, crafter, node)
  for _, handle in ipairs(proposal.handles) do
    local ok, err = node.set_storage({ storage = handle, role = "machine" })
    if not ok then
      return nil, err
    end
  end
  local stations = {}
  for _, station in ipairs(crafter.groups[proposal.group] or {}) do
    stations[#stations + 1] = station
  end
  for _, handle in ipairs(proposal.handles) do
    stations[#stations + 1] = { handle }
  end
  stations.block, stations.layout = proposal.block, proposal.layout
  local ok, err = crafter.set_group(proposal.group, stations)
  if not ok then
    return nil, err
  end
  return #stations
end

--- The slot layout of a machine block: its group's, else a well-known block's.
-- @tparam string handle
-- @tparam table groups
-- @treturn table|nil { input?, fuel?, output? }
function logistics_scan.layout_for(handle, groups)
  for _, stations in pairs(groups) do
    for _, station in ipairs(stations) do
      for _, block in ipairs(station) do
        if block == handle and stations.layout then
          return stations.layout
        end
      end
    end
  end
  return logistics_scan.LAYOUTS[logistics_scan.block_id(handle)]
end

--- Give a recipe's supply steps their slot where the machine's layout is known: fuel
-- into the fuel slot, everything else into the input slot. Slots set by hand stay.
-- @tparam table recipe
-- @tparam table groups
-- @treturn table the recipe
function logistics_scan.fill_slots(recipe, groups)
  for _, step in ipairs(recipe.steps or {}) do
    if step.kind == "supply" and not step.slot then
      local layout = logistics_scan.layout_for(step.to, groups)
      if layout then
        local is_fuel = logistics_scan.FUELS[step.item] and layout.fuel
        step.slot = is_fuel and layout.fuel or layout.input
      end
    end
  end
  return recipe
end

return logistics_scan

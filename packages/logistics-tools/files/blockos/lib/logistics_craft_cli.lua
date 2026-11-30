--- `logistics craft ...`: crafting from the command line.
--
-- From any computer (through the hub):
--   logistics craft                         what can be crafted, and the jobs
--   logistics craft <item> [count]          start a job on the node with the recipe
-- On a node with logistics-crafting (recipes live there, next to the machines):
--   logistics get <item> [n] [where]      from stock; the rest is made after a yes
--   logistics recipes | recipe <item>       this node's recipes, or one recipe's steps
--   logistics recipe <item> teach           do the craft once; the node learns it
--   logistics recipe <item> new | edit      write one: an empty recipe, then its steps
--   logistics recipe <item> add supply|wait|retrieve ... | remove <step n>
--   logistics recipe <item> retries|makes <n> | scrap <item...> | machine <block> <@g>
--   logistics recipe <item> remove          forget it
--   logistics machines [scan]               machines and groups; scan sets them up
--   logistics machines group <name> <block[,block...]>... | remove <group>
--   (the old 'logistics craft ...' words still work for one release)
-- A machine group lists interchangeable stations (one block each, or several in the
-- same order, e.g. a depot and its output chest); each run takes a free station.
-- @module logistics_craft_cli

local logistics = import("logistics")
local ui = import("ui")

local logistics_craft_cli = {}

local LOCAL_COMMANDS = {
  teach = true, recipes = true, show = true, new = true, step = true, set = true,
  forget = true, cancel = true, group = true, groups = true, ["group-del"] = true,
  scan = true,
}

local function fail(message)
  ui.print(tostring(message), "error")
end

local function usage()
  print("Usage: logistics craft [<item> [count]]")
  print("       logistics craft teach <item id> | recipes | show <item>")
  print("       logistics craft new <item id> | forget <item> | cancel <item>")
  print("       logistics craft step <item> add supply <ingredient> <count> <machine> [slot]")
  print("       logistics craft step <item> add wait <result> <count> <block> [timeout]")
  print("       logistics craft step <item> add retrieve <block> | del <n>")
  print("       logistics craft set <item> retries <n> | makes <n> | scrap <item...>")
  print("       logistics craft set <item> machine <block> <@group[:n]>")
  print("       logistics craft group <name> <block[,block...]>... | groups")
  print("       logistics craft group-del <name>")
  print("       logistics craft scan [--yes]   (find machines, group and set them up)")
end

------------------------------------------------------------------------------
-- Through the hub
------------------------------------------------------------------------------

local function describe_job(job)
  local text = string.format("%-10s %-22s %d/%d %s", ui.fit(job.node or "", 10),
    ui.fit(job.item, 22), job.made or 0, job.count or 0, job.state)
  if job.note then
    text = text .. " (" .. job.note .. ")"
  end
  return text
end

local function job_role(job)
  if job.state == "failed" then
    return "error"
  elseif job.state == "waiting" then
    return "warn"
  elseif job.state == "done" or job.state == "cancelled" then
    return "dim"
  end
  return "text"
end

local function overview(connection)
  local recipes, err = connection.call("recipes")
  if not recipes then
    return fail(err)
  end
  ui.title("Crafting (" .. connection.describe .. ")")
  if #recipes == 0 then
    ui.print("No recipes yet: on a node with logistics-crafting, 'logistics recipe <item> teach'.",
      "dim")
  end
  ui.table({
    { title = "ITEM", key = "label" },
    { title = "STORED", key = "count" },
    { title = "NODE", key = "node" },
  }, recipes)
  local jobs = connection.call("jobs") or {}
  if #jobs > 0 then
    ui.title("Jobs")
    for _, job in ipairs(jobs) do
      ui.print(describe_job(job), job_role(job))
    end
  end
end

-- What became of a new order, in one line.
local function describe_placed(result, item, count)
  local where = result.node and (" on " .. result.node) or ""
  local text = string.format("Order #%d: %d %s%s.", result.order or 0, result.count or count,
    tostring(result.label or item), where)
  if result.reason then
    text = text .. " " .. result.reason .. "."
  end
  return text
end

local function start(connection, item, count_text)
  local count = tonumber(count_text) or 1
  local result, err = connection.call("craft", { item = item, count = count })
  if not result then
    return fail(err)
  end
  ui.print(describe_placed(result, item, count), "ok")
end

------------------------------------------------------------------------------
-- Orders (CraftNet)
------------------------------------------------------------------------------

local ORDER_ROLES = { held = "error", blocked = "warn", done = "dim", cancelled = "dim" }

local function list_orders(connection)
  local rows, err = connection.call("orders")
  if not rows then
    return fail(err)
  end
  ui.title("Orders (" .. connection.describe .. ")")
  if #rows == 0 then
    ui.print("No orders. Place one with 'logistics order <item> [count] [output]'.", "dim")
    return
  end
  for _, row in ipairs(rows) do
    local what = row.refill and ("refill to " .. row.count)
      or string.format("%d/%d", row.made or 0, row.count or 0)
    local text = string.format("#%-4d %-20s %-12s %s", row.id, ui.fit(row.label or row.item, 20),
      what, row.state)
    if row.node then
      text = text .. " @" .. row.node
    end
    ui.print(text, ORDER_ROLES[row.state] or "text")
    if row.reason then
      ui.print("      " .. row.reason, "dim")
    end
  end
end

--- `logistics machines`: machine slots per node and in total (the capability map).
-- @tparam function connect function() -> connection | nil
function logistics_craft_cli.capabilities(connect)
  local connection = connect()
  if not connection then
    return
  end
  local map, err = connection.call("capabilities")
  if not map then
    return fail(err)
  end
  ui.title("Crafting machines (" .. connection.describe .. ")")
  if #map.nodes == 0 then
    ui.print("No crafting nodes yet: install logistics-crafter on a node next to machines.",
      "dim")
    return
  end
  table.sort(map.nodes, function(a, b) return a.name < b.name end)
  for _, row in ipairs(map.nodes) do
    local units = {}
    for unit, figures in pairs(row.units) do
      units[#units + 1] = string.format("%s %d/%d", unit, figures.busy or 0, figures.slots or 0)
    end
    table.sort(units)
    local load = row.load and string.format(", crafting uses %d%% of its rounds",
      math.floor(row.load * 100 + 0.5)) or ""
    local head = string.format("%s (%s): %d recipe(s)%s%s", row.name, row.kind or "node",
      row.recipes or 0, load, row.online and "" or " (offline)")
    ui.print(head, row.online and "text" or "warn")
    if (row.load or 0) > 0.8 then
      ui.print("  busy: its machines would do better on a crafting-only node", "warn")
    end
    ui.print("  " .. (#units > 0 and table.concat(units, ", ") or "no machine units"), "dim")
  end
  -- A station group name on several nodes reads like one pool, but each is its own.
  local group_nodes = {}
  for _, row in ipairs(map.nodes) do
    for unit, figures in pairs(row.units) do
      if unit:sub(1, 1) == "@" and not figures.kind then
        group_nodes[unit] = (group_nodes[unit] or 0) + 1
      end
    end
  end
  for unit, nodes in pairs(group_nodes) do
    if nodes > 1 then
      ui.print(string.format("%s is a group on %d nodes: write @<node>/%s to mean one.", unit,
        nodes, unit:sub(2)), "warn")
    end
  end
  ui.title("What the network can make")
  ui.print(string.format("%d items can be made.", map.craftable or 0))
  if map.single_node and #map.single_node > 0 then
    ui.print("Only on one node: " .. table.concat(map.single_node, ", "), "warn")
  end
  local missing = {}
  for kind, count in pairs(map.no_machine or {}) do
    missing[#missing + 1] = kind .. " (" .. count .. " recipes)"
  end
  table.sort(missing)
  if #missing > 0 then
    ui.print("Recipes with no machine: " .. table.concat(missing, ", "), "warn")
  end
  if map.no_recipe and #map.no_recipe > 0 then
    ui.print("Machines no recipe uses: " .. table.concat(map.no_recipe, ", "), "dim")
  end
  local totals = {}
  for unit, figures in pairs(map.totals) do
    local only_one = figures.nodes == 1 and " (one node)" or ""
    totals[#totals + 1] = { unit = unit, text = string.format("%-16s %3d free of %3d%s",
      ui.fit(unit, 16), (figures.slots or 0) - (figures.busy or 0), figures.slots or 0,
      only_one) }
  end
  table.sort(totals, function(a, b) return a.unit < b.unit end)
  if #totals > 0 then
    ui.title("Network")
    for _, row in ipairs(totals) do
      ui.print(row.text)
    end
  end
end

--- `logistics library ...`: the recipes every node with a cell of their kind can run.
-- @tparam {string...} words (words[1] == "library")
-- @tparam function connect function() -> connection | nil
function logistics_craft_cli.library(words, connect)
  local action = words[2] or "list"
  if action == "help" then
    print("Usage: logistics library [list]")
    print("       logistics library add <item> from <cell>   (on the node with that cell)")
    print("       logistics library del <item> | prefer <item> [@kind...]")
    return
  end
  local connection = connect()
  if not connection then
    return
  end
  if action == "list" then
    local library, err = connection.call("library")
    if not library then
      return fail(err)
    end
    ui.title("Recipe library (version " .. tostring(library.version) .. ")")
    local items = {}
    for item in pairs(library.recipes) do
      items[#items + 1] = item
    end
    table.sort(items)
    if #items == 0 then
      ui.print("Empty: teach a cell, then 'logistics library add <item> from <cell>'.", "dim")
    end
    for _, item in ipairs(items) do
      local recipe = library.recipes[item]
      local parts = {}
      for input, count in pairs(recipe.inputs) do
        parts[#parts + 1] = count .. " " .. (input:match(":(.*)") or input)
      end
      table.sort(parts)
      ui.print(string.format("%s: %d %s <- %s", recipe.kind, recipe.makes,
        item:match(":(.*)") or item, table.concat(parts, ", ")))
    end
    for item, order in pairs(library.order) do
      ui.print("prefer for " .. item .. ": " .. table.concat(order, ", "), "dim")
    end
  elseif action == "add" and words[3] and words[4] == "from" and words[5] then
    local crafter = import("services").get("logistics.crafter")
    if not crafter then
      return fail("Run this on the node with the cell (logistics-crafter).")
    end
    local def = crafter.cells[words[5]]
    local recipe = crafter.recipe(words[3])
    if not (def and def.kind) then
      return fail("No cell called " .. words[5] .. " with a kind (@smelt ...).")
    end
    if not (recipe and recipe.cell == words[5]) then
      return fail("No recipe for " .. words[3] .. " in the cell " .. words[5] .. ".")
    end
    local kept, err = connection.call("library_set", { recipe = { item = recipe.item,
      makes = recipe.makes, kind = def.kind, inputs = recipe.inputs, timeout = recipe.timeout } })
    if not kept then
      return fail(err)
    end
    ui.print("Every " .. def.kind .. " cell can make " .. recipe.item .. " now.", "ok")
  elseif (action == "remove" or action == "del") and words[3] then
    local ok, err = connection.call("library_del", { item = words[3] })
    if not ok then
      return fail(err)
    end
    ui.print("Removed " .. words[3] .. " from the library.", "ok")
  elseif action == "prefer" and words[3] then
    local order = {}
    for index = 4, #words do
      order[#order + 1] = words[index]
    end
    local ok, err = connection.call("path_order", { item = words[3], order = order })
    if not ok then
      return fail(err)
    end
    ui.print(#order > 0 and ("For " .. words[3] .. ": " .. table.concat(order, ", ") .. " first.")
      or ("No preference for " .. words[3] .. " any more."), "ok")
  else
    print("Usage: logistics library [list] | add <item> from <cell> | del <item>")
    print("       logistics library prefer <item> [@kind...]")
  end
end

local function order_usage()
  print("Usage: logistics orders")
  print("       logistics order <item> [count] [output chest] [--yes]")
  print("       logistics order show <id> | cancel <id> | resume <id>")
end

-- "8 Oak Planks, 2 Oak Log" from { [item] = count }.
local function list_counts(counts)
  local parts = {}
  for item, count in pairs(counts or {}) do
    parts[#parts + 1] = count .. " " .. (item:match(":(.*)") or item)
  end
  table.sort(parts)
  return #parts > 0 and table.concat(parts, ", ") or "nothing"
end

local function show_preview(preview)
  ui.print(string.format("%d %s would take:", preview.count, tostring(preview.label)))
  ui.print("  make: " .. list_counts(preview.make))
  ui.print("  use:  " .. list_counts(preview.use))
  if not preview.ok then
    ui.print("  missing (nothing makes it): " .. list_counts(preview.missing), "warn")
  end
  -- Running out matters only when nothing can make more (older hubs send no used_up).
  for _, entry in ipairs(preview.used_up or {}) do
    if entry.can_make > 0 then
      ui.print(string.format("  uses all %d %s (%d more can be made)", entry.count, entry.item,
        entry.can_make), "dim")
    else
      ui.print(string.format("  uses all %d %s: nothing here makes more", entry.count,
        entry.item), "warn")
    end
  end
end

-- An order's chain, indented by depth, then its log.
local function show_order(connection, id)
  local tree, err = connection.call("order_status", { id = id })
  if not tree then
    return fail(err)
  end
  ui.title("Order #" .. id)
  for _, row in ipairs(tree.rows) do
    local text = string.format("%s#%d %s %d/%d %s", string.rep("  ", row.depth), row.id,
      ui.fit(row.label or row.item, 20), row.made or 0, row.want or 0, row.state)
    if #row.nodes > 0 then
      text = text .. " @" .. table.concat(row.nodes, ",")
    end
    ui.print(text, ORDER_ROLES[row.state] or "text")
    if row.reason then
      ui.print(string.rep("  ", row.depth) .. "   " .. row.reason, "dim")
    end
    if next(row.held) then
      ui.print(string.rep("  ", row.depth) .. "   held for it: " .. list_counts(row.held), "dim")
    end
  end
  if #tree.log > 0 then
    ui.title("Log")
    for _, line in ipairs(tree.log) do
      ui.print(line, "dim")
    end
  end
end

-- get's words: item, count, where, and --yes / -y anywhere.
local function get_args(words)
  local plain, is_sure = {}, false
  for index = 2, #words do
    if words[index] == "--yes" or words[index] == "-y" then
      is_sure = true
    else
      plain[#plain + 1] = words[index]
    end
  end
  return plain[1], math.max(1, math.floor(tonumber(plain[2]) or 1)), plain[3], is_sure
end

--- logistics get <item> [count] [output | here] [--yes]: what is in stock comes now,
-- the rest is made (after showing what it takes and asking) and delivered when done.
-- One command whether the item is in stock, partly, or not at all.
-- @tparam table words
-- @tparam function connect
function logistics_craft_cli.get(words, connect)
  local item, count, where, is_sure = get_args(words)
  if not item then
    print("Usage: logistics get <item> [count] [output chest | here] [--yes]")
    print("       in stock: delivered now; the rest: made after you say yes")
    return
  end
  local connection = connect()
  if not connection then
    return
  end
  local request = { item = item, count = count, output = where }
  if where == "here" then
    local pos, pos_error = import("net").position()
    if not pos then
      return fail(pos_error)
    end
    request.output, request.near = nil, pos
  end
  local result, request_error = connection.call("request", request)
  local moved = result and result.moved or 0
  if moved > 0 then
    ui.print(import("logistics_tool").describe_request(result, count))
    if result.pos then
      ui.print("At " .. result.pos.x .. " " .. result.pos.y .. " " .. result.pos.z .. ".", "dim")
    end
  end
  if moved >= count then
    return
  end
  -- Made items go where the stock went (the depot it picked), else the chest named.
  local missing = count - moved
  local output = result and result.output or (where ~= "here" and where or nil)
  local answer, preview_error = connection.call("order", { item = item, count = missing,
    output = output, preview = true })
  if not answer then
    if moved == 0 then
      return fail(request_error or preview_error)
    end
    ui.print(string.format("The other %d: %s", missing, tostring(preview_error)), "warn")
    return
  end
  if moved > 0 then
    ui.print(string.format("%d more to make.", missing))
  end
  show_preview(answer.preview)
  if not answer.preview.ok then
    return fail("They cannot be made: nothing on the network makes what is missing.")
  end
  if not output then
    ui.print("No output chest to deliver to: they go into storage.", "dim")
  end
  if not is_sure then
    write("Make them? (y/n) ")
    if not (read() or ""):lower():find("^y") then
      ui.print("Not made.", "dim")
      return
    end
  end
  local placed, order_error = connection.call("order", { item = item, count = missing,
    output = output })
  if not placed then
    return fail(order_error)
  end
  ui.print(describe_placed(placed, item, missing), "ok")
  ui.print("Follow it: logistics orders", "dim")
end

--- Run `logistics order ...` / `logistics orders`.
-- @tparam {string...} words The command's words (words[1] is "order" or "orders").
-- @tparam function connect function() -> connection | nil (prints its own error)
function logistics_craft_cli.orders(words, connect)
  local action = words[2]
  if words[1] == "order" and (action == nil or action == "help") then
    return order_usage()
  end
  local connection = connect()
  if not connection then
    return
  end
  if words[1] == "orders" or action == "list" then
    return list_orders(connection)
  end
  if action == "show" then
    local id = tonumber((tostring(words[3] or "")):gsub("^#", ""), 10)
    if not id then
      return order_usage()
    end
    return show_order(connection, id)
  end
  if action == "cancel" or action == "resume" then
    local id = tonumber((tostring(words[3] or "")):gsub("^#", ""), 10)
    if not id then
      return order_usage()
    end
    local result, err = connection.call("order_" .. action, { id = id })
    if not result then
      return fail(err)
    end
    if action == "cancel" then
      ui.print(string.format("Order #%d cancelled; %d running job(s) stopped.", id,
        result.stopped or 0), "ok")
    else
      ui.print(string.format("Order #%d resumed.", id), "ok")
    end
    return
  end
  local is_sure = false
  local rest = {}
  for index = 3, #words do
    if words[index] == "--yes" or words[index] == "-y" then
      is_sure = true
    else
      rest[#rest + 1] = words[index]
    end
  end
  local count = tonumber(rest[1]) or 1
  local output = rest[2]
  if not is_sure then
    -- Say what it would take first, then ask.
    local answer, preview_error = connection.call("order", { item = action, count = count,
      output = output, preview = true })
    if not answer then
      return fail(preview_error)
    end
    show_preview(answer.preview)
    write("Place the order? (y/n) ")
    if not (read() or ""):lower():find("^y") then
      ui.print("Not ordered.", "dim")
      return
    end
  end
  local result, err = connection.call("order", { item = action, count = count,
    output = output })
  if not result then
    return fail(err)
  end
  ui.print(describe_placed(result, action, count), "ok")
end

------------------------------------------------------------------------------
-- On the node
------------------------------------------------------------------------------

local function crafter_here()
  local crafter = import("services").get("logistics.crafter")
  if not crafter then
    return nil, "Run this on a logistics node with logistics-crafting installed."
  end
  return crafter
end

-- A machine or block by name or label, on this node; "@group" and "@group:n" pass, also
-- with this node's name in front ("@craft-a/mixers", kept as "@mixers").
local function block_named(query)
  local node_name, rest = tostring(query):match("^@([%w_%-]+)/(.+)$")
  if node_name then
    if node_name ~= import("net").self_name() then
      return nil, "@" .. node_name .. "/... is a group on " .. node_name .. ", not here"
    end
    query = "@" .. rest
  end
  if tostring(query):match("^@[%w_%-]+:?%d*$") then
    return query
  end
  local node = import("services").get("logistics.node")
  local handles = {}
  for _, row in ipairs(node.list_storages()) do
    handles[#handles + 1] = row.handle
  end
  return logistics.find_storage(node.config, handles, query)
end

-- A module of logistics-crafter: only on a node where the crafter runs (the commands that
-- need it are reached through the local crafter, so it is installed there).
local function crafter_lib(name)
  local found, module = pcall(import, name)
  if not found then
    error("logistics-crafter is not installed on this computer", 0)
  end
  return module
end

local function show_recipe(recipe)
  local recipes = crafter_lib("logistics_recipes")
  ui.title("Recipe: " .. recipe.item)
  ui.field("Makes", tostring(recipe.makes), nil, 8)
  ui.field("Retries", tostring(recipe.retries), nil, 8)
  ui.field("Scrap", #recipe.scrap > 0 and table.concat(recipe.scrap, ", ") or "-", nil, 8)
  if recipe.keeps then
    ui.field("Stays in", table.concat(recipe.keeps, ", "), nil, 8)
  end
  for index, step in ipairs(recipe.steps) do
    ui.print(string.format("%2d %s", index, recipes.describe_step(step)))
  end
  local reason = recipes.not_ready_reason and recipes.not_ready_reason(recipe)
  if reason then
    ui.print("Not ready: " .. reason .. ".", "warn")
  end
end

local function list_recipes(crafter)
  ui.title("Recipes on this node")
  local summary = crafter.summary()
  for _, item in ipairs(summary.recipes) do
    ui.print("  " .. item)
  end
  if #summary.recipes == 0 then
    ui.print("  (none)", "faint")
  end
end

-- Watch the machines while the player crafts once.
local function teach(crafter, item)
  if not item or not item:find(":") then
    return fail("Give the full item id, e.g. create:brass_ingot.")
  end
  local machines, err = crafter.teach_start(item)
  if not machines then
    return fail(err)
  end
  local function draw(seen)
    ui.clear()
    ui.title("Teaching " .. item)
    ui.print("Put one batch into the machines (" .. #machines .. ") and let them work", "dim")
    ui.print("until they are done. Then press Enter. q cancels.", "dim")
    for block, items in pairs(seen.supplies) do
      for ingredient, count in pairs(items) do
        ui.status(count .. " x " .. ingredient .. " -> " .. block, "text")
      end
    end
    if seen.result then
      ui.status(string.format("%d x %s in %s after %ds", seen.result.count, item,
        seen.result.block, math.floor(seen.result.seconds)), "ok")
      -- A machine that makes one item at a time is not done at the first one.
      local quiet = math.floor(os.clock() - (seen.changed_at or os.clock()))
      ui.print(quiet < 5 and "Still coming..." or ("Nothing new for " .. quiet .. " s: "
        .. "press Enter if the machines are done."), quiet < 5 and "dim" or "ok")
    end
  end
  -- Whatever ends this loop (Ctrl+T, a logout, an error), teaching must stop too, or
  -- the node's jobs stay paused.
  local finished, wants_save = pcall(function()
    local timer = os.startTimer(0.5)
    draw(crafter.teach_poll())
    while true do
      local event, value = import("events").pull()
      if event == "timer" and value == timer then
        draw(crafter.teach_poll())
        timer = os.startTimer(0.5)
      elseif event == "key" and value == keys.enter then
        return true
      elseif event == "char" and value == "q" then
        return false
      end
    end
  end)
  if not finished or not wants_save then
    crafter.teach_cancel()
    if not finished then
      error(wants_save, 0)
    end
    return ui.print("Cancelled.", "dim")
  end
  local recipe, first_step = crafter.teach_finish()
  if not recipe then
    return fail(first_step)
  end
  if first_step then
    -- A chain: the in-between item got its own recipe, made first when needed.
    show_recipe(first_step)
    ui.print("Then:", "dim")
  end
  show_recipe(recipe)
  ui.print("Saved. Add scrap items or retries with 'logistics recipe <item> edit'.", "ok")
end

local function parse_step(words)
  local kind = words[5]
  if kind == "supply" then
    local machine, err = block_named(words[8] or "")
    if not machine then
      return nil, err
    end
    return { kind = "supply", item = words[6], count = tonumber(words[7]), to = machine,
      slot = tonumber(words[9]) }
  elseif kind == "wait" then
    local block, err = block_named(words[8] or "")
    if not block then
      return nil, err
    end
    return { kind = "wait", item = words[6], count = tonumber(words[7]), at = block,
      timeout = tonumber(words[9]) }
  elseif kind == "retrieve" then
    local block, err = block_named(words[6] or "")
    if not block then
      return nil, err
    end
    return { kind = "retrieve", from = block }
  end
  return nil, "a step is supply, wait or retrieve"
end

local function copy(recipe)
  local result = {}
  for key, value in pairs(recipe) do
    result[key] = value
  end
  result.steps = {}
  for index, step in ipairs(recipe.steps) do
    result.steps[index] = step
  end
  return result
end

local function save_and_show(crafter, recipe)
  local saved, err = crafter.set_recipe(recipe)
  if not saved then
    return fail(err)
  end
  show_recipe(saved)
end

local function change_steps(crafter, words)
  local recipe = crafter.recipe(words[3] or "")
  if not recipe then
    return fail("No recipe for " .. tostring(words[3]) .. " (logistics recipe <item> new).")
  end
  recipe = copy(recipe)
  if words[4] == "add" then
    local step, err = parse_step(words)
    if not step then
      return fail(err)
    end
    recipe.steps[#recipe.steps + 1] = step
  elseif (words[4] == "del" or words[4] == "remove") and tonumber(words[5])
    and recipe.steps[tonumber(words[5])] then
    table.remove(recipe.steps, tonumber(words[5]))
  else
    return usage()
  end
  save_and_show(crafter, recipe)
end

local function change_setting(crafter, words)
  local recipe = crafter.recipe(words[3] or "")
  if not recipe then
    return fail("No recipe for " .. tostring(words[3]) .. ".")
  end
  recipe = copy(recipe)
  local what = words[4]
  if what == "retries" or what == "makes" then
    recipe[what] = tonumber(words[5])
  elseif what == "scrap" then
    recipe.scrap = { table.unpack(words, 5) }
  elseif what == "keeps" then
    -- Items that stay in the machine (a press); none clears it.
    recipe.keeps = words[5] and words[5] ~= "none" and { table.unpack(words, 5) } or nil
  elseif what == "machine" and words[5] and words[6] then
    -- Swap one block for a group reference in every step (after teaching).
    for index, step in ipairs(recipe.steps) do
      local changed = {}
      for key, value in pairs(step) do
        changed[key] = value
      end
      for _, field in ipairs({ "to", "at", "from" }) do
        if changed[field] == words[5] then
          changed[field] = words[6]
        end
      end
      recipe.steps[index] = changed
    end
  else
    return usage()
  end
  save_and_show(crafter, recipe)
end

local function show_groups(crafter)
  ui.title("Machine groups on this node")
  local names = {}
  for name in pairs(crafter.groups) do
    names[#names + 1] = name
  end
  table.sort(names)
  if #names == 0 then
    ui.print("  (none)", "faint")
  end
  for _, name in ipairs(names) do
    local stations = {}
    for index, station in ipairs(crafter.groups[name]) do
      stations[index] = table.concat(station, "+")
    end
    ui.print("  @" .. name .. ": " .. table.concat(stations, ", "))
  end
end

-- group <name> <block[,block...]>...: each word is a station.
local function set_group(crafter, words)
  local name = words[3]
  if not name then
    return usage()
  end
  if not words[4] then
    return show_groups(crafter)
  end
  local stations = {}
  for index = 4, #words do
    local station = {}
    for query in words[index]:gmatch("[^,]+") do
      local block, err = block_named(query)
      if not block then
        return fail(err)
      end
      station[#station + 1] = block
    end
    stations[#stations + 1] = station
  end
  local ok, err = crafter.set_group(name, stations)
  if not ok then
    return fail(err)
  end
  ui.print("Group @" .. name .. " has " .. #stations .. " station(s).", "ok")
  ui.print("Use it in a recipe: logistics recipe <item> machine <block> @" .. name, "dim")
end

-- What the storage modem sees, as rows for logistics_scan.propose.
local function scan_rows(node)
  local rows = {}
  for _, row in ipairs(node.list_storages()) do
    local entry = node.config.storages[row.handle]
    rows[#rows + 1] = { handle = row.handle, role = row.role, is_missing = row.is_missing,
      is_configured = entry ~= nil and entry.role ~= nil,
      block = crafter_lib("logistics_scan").block_id(row.handle,
        peripheral.getType(row.handle)) }
  end
  return rows
end

local function describe_proposal(proposal)
  local what = string.format("@%s  %d x %s", proposal.group, #proposal.handles,
    proposal.block)
  local detail = proposal.is_new and "new group" or "adds to the group"
  if proposal.layout then
    detail = detail .. ", slots known"
  end
  return what, detail
end

-- Find machines on the storage network, let the player tick them, set them up.
local function scan_machines(crafter, words)
  local node = import("services").get("logistics.node")
  local scan = crafter_lib("logistics_scan")
  local proposals = scan.propose(scan_rows(node), crafter.groups)
  if #proposals == 0 then
    ui.print("No new machines: every machine block is in a group already.", "ok")
    ui.print("Machines need an item handler to show up (furnaces, basins, most mod "
      .. "machines).", "dim")
    return
  end
  local chosen = {}
  if words[3] == "--yes" or words[3] == "-y" then
    for index in ipairs(proposals) do
      chosen[index] = true
    end
  else
    local items = {}
    for _, proposal in ipairs(proposals) do
      local label, detail = describe_proposal(proposal)
      items[#items + 1] = { label = label, detail = detail, is_checked = true }
    end
    chosen = ui.checklist({ title = "Machines found",
      text = "Ticked ones get the machine role, one station each in their group.",
      items = items })
    if not chosen then
      ui.print("Nothing changed.", "dim")
      return
    end
  end
  for index, proposal in ipairs(proposals) do
    if chosen[index] then
      local stations, err = scan.apply(proposal, crafter, node)
      if stations then
        ui.print(string.format("@%s: %d station(s).", proposal.group, stations), "ok")
      else
        ui.print("@" .. proposal.group .. ": " .. tostring(err), "error")
      end
    end
  end
  ui.print("Recipes for these: teach one (logistics recipe <item> teach) or use the "
    .. "library.", "dim")
end

local function run_local(words)
  local crafter, err = crafter_here()
  if not crafter then
    return fail(err)
  end
  local action, item = words[2], words[3]
  if action == "scan" then
    scan_machines(crafter, words)
  elseif action == "groups" then
    show_groups(crafter)
  elseif action == "group" then
    set_group(crafter, words)
  elseif action == "group-del" then
    local ok, del_error = crafter.set_group(item or "", nil)
    if not ok then
      return fail(del_error)
    end
    ui.print("Group removed.", "ok")
  elseif action == "teach" then
    teach(crafter, item)
  elseif action == "recipes" then
    list_recipes(crafter)
  elseif action == "show" then
    local recipe = crafter.recipe(item or "")
    if not recipe then
      return fail("No recipe for " .. tostring(item) .. ".")
    end
    show_recipe(recipe)
  elseif action == "new" then
    if crafter.recipe(item or "") then
      return fail("There is a recipe for " .. item .. " already.")
    end
    local recipes = crafter_lib("logistics_recipes")
    local saved, new_error = crafter.set_recipe(recipes.new(item or ""))
    if not saved then
      return fail(new_error)
    end
    ui.print("Empty recipe made; add steps with 'logistics recipe <item> edit'.", "ok")
  elseif action == "step" then
    change_steps(crafter, words)
  elseif action == "set" then
    change_setting(crafter, words)
  elseif action == "forget" then
    local ok, forget_error = crafter.forget(item or "")
    if not ok then
      return fail(forget_error)
    end
    ui.print("Forgot the recipe for " .. item .. ".", "ok")
  elseif action == "cancel" then
    local ok, cancel_error = crafter.cancel(item or "")
    if not ok then
      return fail(cancel_error)
    end
    ui.print("Cancelled; the machines were emptied into storage.", "ok")
  end
end

------------------------------------------------------------------------------
-- Cells and producers (on the node)
------------------------------------------------------------------------------

local function cell_usage()
  print("Usage: logistics cell list | scan")
  print("       logistics cell add <name> <@kind> in=<chest> out=<chest> [kit] [max=<n>]")
  print("       logistics cell producer <name> out=<chest> [switch=<side>|<relay>:<side>]")
  print("       logistics cell place <name> [@kind]   (water, a pool, a belt line)")
  print("       logistics cell teach <cell> | makes <producer> <item id> [per run]")
  print("       logistics cell del <name>")
end

-- key=value words into a table; plain words into a list.
local function cell_options(words, from)
  local named, plain = {}, {}
  for index = from, #words do
    local key, value = words[index]:match("^([%w_]+)=(.+)$")
    if key then
      named[key] = value
    else
      plain[#plain + 1] = words[index]
    end
  end
  return named, plain
end

local function list_cells(crafter)
  ui.title("Cells")
  local names = {}
  for name in pairs(crafter.cells) do
    names[#names + 1] = name
  end
  table.sort(names)
  if #names == 0 then
    ui.print("None yet: 'logistics cell add <name> <@kind> in=<chest> out=<chest>'.", "dim")
  end
  local units = crafter.units()
  for _, name in ipairs(names) do
    local def, unit = crafter.cells[name], units[name] or {}
    local what = def.producer and ("producer, out " .. def.outbox
      .. (def.switch and (", switch " .. (def.switch.relay and (def.switch.relay .. ":") or "")
        .. def.switch.side) or ""))
      or string.format("%s %s, in %s, out %s", def.kind or "", def.mode,
        table.concat(crafter_lib("logistics_cells").feed_chests(def), "+"), def.outbox)
    ui.print(string.format("%-12s %s", ui.fit(name, 12), what))
    ui.print(string.format("             %d of %d slots busy%s", unit.busy or 0, unit.slots or 0,
      def.max and (" (at most " .. def.max .. ")") or " (learned)"), "dim")
  end
end

-- Machine blocks on this node that no cell or recipe uses yet, with their block type.
local function scan_cells(crafter)
  local node = import("services").get("logistics.node")
  local used = {}
  for _, def in pairs(crafter.cells) do
    used[def.inbox or ""], used[def.outbox] = true, true
  end
  local recipes_module = crafter_lib("logistics_recipes")
  for _, item in ipairs(crafter.summary().recipes) do
    for _, block in ipairs(recipes_module.blocks(crafter.recipe(item))) do
      used[block] = true
    end
  end
  local found, icons = pcall(import, "machine_icons")
  local sets = found and icons.load_sets() or {}
  ui.title("Machine blocks not used yet")
  local any = false
  for _, handle in ipairs(node.machines and node.machines() or {}) do
    if not used[handle] then
      any = true
      local block = peripheral.getType(handle) or "?"
      local _, picture = nil, nil
      if found then
        _, picture = icons.for_block(sets, block)
      end
      ui.print(string.format("%-20s %s%s", ui.fit(handle, 20), block,
        picture and ("  (" .. picture .. ")") or ""))
    end
  end
  if not any then
    ui.print("None: give chests and machines the 'machine' role to see them here.", "dim")
  end
end

-- Set up a place: the node finds its chests while the player builds and feeds it.
local function setup_place(crafter, name, kind)
  local setup, err = crafter.place_start(name or "", kind)
  if not setup then
    return fail(err)
  end
  local SAYS = {
    build = { "Build it: a chest that feeds it (several for a belt line) and a chest",
      "results come back to, all on the wired modem. Enter when it is built." },
    feed = { "Put a few of an item into each chest that feeds it (for a belt line: the",
      "part that chest is for). Enter when every feed chest has its item." },
    ["return"] = { "Which chest do results come back to? Put any item into it." },
    ready = { "Found everything. Enter makes the place." },
  }
  local function draw(seen, problem)
    ui.clear()
    ui.title("Setting up " .. name)
    for _, line in ipairs(SAYS[seen.phase]) do
      ui.print(line, "dim")
    end
    local found = #seen.new > 0 and table.concat(seen.new, ", ") or "-"
    ui.status(#seen.new .. " new chest(s): " .. found, "text")
    for chest, item in pairs(seen.feeds) do
      ui.status(chest .. " feeds it (" .. item .. ")", "ok")
    end
    if seen.returns then
      ui.status(seen.returns .. " gets the results" .. (seen.travel
        and string.format(" (after %d s)", math.floor(seen.travel)) or ""), "ok")
    end
    if problem then
      ui.print(problem, "warn")
    end
    ui.print("q cancels.", "faint")
  end
  -- Whatever ends this (Ctrl+T, an error), the setup must end too: new chests are held back.
  local finished, outcome = pcall(function()
    local timer, problem = os.startTimer(0.5), nil
    while true do
      local seen = crafter.place_poll()
      draw(seen, problem)
      local event, value = import("events").pull()
      if event == "timer" and value == timer then
        timer = os.startTimer(0.5)
      elseif event == "key" and value == keys.enter then
        if seen.phase == "ready" then
          return "done"
        end
        local _, why = crafter.place_next()
        problem = why
      elseif event == "char" and value == "q" then
        return "cancel"
      end
    end
  end)
  if not finished or outcome ~= "done" then
    crafter.place_cancel()
    if not finished then
      error(outcome, 0)
    end
    return ui.print("Cancelled; nothing was set up.", "dim")
  end
  local def, finish_error = crafter.place_finish()
  if not def then
    crafter.place_cancel()
    return fail(finish_error)
  end
  ui.print("Set up. Teach what it makes: logistics cell teach " .. name, "ok")
end

-- Teach a cell's recipe by watching one set go through it.
local function teach_cell(crafter, name)
  local def = crafter.cells[name or ""]
  if not def or def.producer then
    return fail("No cell called " .. tostring(name) .. " (producers: logistics cell makes).")
  end
  -- The cell pauses while it is watched (its runner would empty the outbox).
  local started, start_error = crafter.cell_teach_start(name)
  if not started then
    return fail(start_error)
  end
  local function list(items)
    local parts = {}
    for item, count in pairs(items) do
      parts[#parts + 1] = count .. " x " .. item
    end
    table.sort(parts)
    return #parts > 0 and table.concat(parts, ", ") or "-"
  end
  local function draw(seen)
    ui.clear()
    ui.title("Teaching the cell " .. name)
    ui.print("Put one set of ingredients into " .. table.concat(
    crafter_lib("logistics_cells").feed_chests(def), " / ") .. ". The result is", "dim")
    ui.print("watched in " .. def.outbox .. " until the cell is done. q cancels.", "dim")
    ui.field("In", list(seen.inputs), nil, 4)
    ui.field("Out", list(seen.outputs), nil, 4)
    if seen.last_out_at then
      ui.print("Waiting for more... (Enter: it is done)", "dim")
    end
  end
  local finished, outcome = pcall(function()
    local timer = os.startTimer(0.5)
    while true do
      local seen = crafter.cell_teach_poll()
      draw(seen)
      if seen.is_done then
        return "done"
      end
      local event, value = import("events").pull()
      if event == "timer" and value == timer then
        timer = os.startTimer(0.5)
      elseif event == "key" and value == keys.enter and seen.last_out_at then
        return "done"
      elseif event == "char" and value == "q" then
        return "cancel"
      end
    end
  end)
  if not finished or outcome ~= "done" then
    crafter.cell_teach_cancel()
    if not finished then
      error(outcome, 0)
    end
    return ui.print("Cancelled; nothing was saved.", "dim")
  end
  local recipe, err = crafter.cell_teach_finish()
  if not recipe then
    return fail(err)
  end
  -- Show what was seen and let the player put it right before it is saved.
  ui.print(string.format("Seen: %s -> %d x %s (about %d s).", list(recipe.inputs), recipe.makes,
    recipe.item, math.floor(recipe.timeout / 3)), "ok")
  local inputs = {}
  for item in pairs(recipe.inputs) do
    inputs[#inputs + 1] = item
  end
  table.sort(inputs)
  local fields = { { label = "Makes: ", default = tostring(recipe.makes) } }
  for _, item in ipairs(inputs) do
    fields[#fields + 1] = { label = ui.fit(item, 20) .. ": ",
      default = tostring(recipe.inputs[item]) }
  end
  local answers = ui.form("Check the recipe for " .. recipe.item, fields)
  if not answers then
    return ui.print("Not saved.", "dim")
  end
  recipe.makes = tonumber(answers[1]) or recipe.makes
  for index, item in ipairs(inputs) do
    local count = tonumber(answers[index + 1]) or recipe.inputs[item]
    -- 0 drops an input that only happened to be in the inbox.
    recipe.inputs[item] = count >= 1 and count or nil
  end
  local saved, save_error = crafter.set_recipe(recipe)
  if not saved then
    return fail(save_error)
  end
  ui.print(string.format("Learned: %s -> %d x %s in %s.", list(saved.inputs), saved.makes,
    saved.item, name), "ok")
  -- Recipe families: one colour taught, the other fifteen offered.
  local cells_module = crafter_lib("logistics_cells")
  local colour = cells_module.colour_of(recipe)
  if colour then
    write("Same recipe for the other 15 colours? (y/n) ")
    if (read() or ""):lower():find("^y") then
      local added = 0
      for _, other in ipairs(cells_module.COLOURS) do
        if other ~= colour and crafter.set_recipe(cells_module.recolour(recipe, colour, other)) then
          added = added + 1
        end
      end
      ui.print(added .. " more recipes. Each is checked the first time it runs.", "ok")
    end
  end
end

local function parse_switch(text)
  if not text then
    return nil
  end
  local relay, side = text:match("^(.+):(%a+)$")
  if relay then
    return { relay = relay, side = side }
  end
  return { side = text }
end

--- Run `logistics cell ...` (on a node with logistics-crafter).
-- @tparam {string...} words The command's words (words[1] == "cell").
function logistics_craft_cli.cells(words)
  local crafter, err = crafter_here()
  if not crafter then
    return fail(err)
  end
  local action, name = words[2] or "list", words[3]
  local named, plain = cell_options(words, 4)
  if action == "list" then
    return list_cells(crafter)
  elseif action == "scan" then
    return scan_cells(crafter)
  elseif action == "teach" then
    return teach_cell(crafter, name)
  elseif action == "place" then
    return setup_place(crafter, name, plain[1])
  elseif (action == "remove" or action == "del") and name then
    local ok, del_error = crafter.set_cell(name, nil)
    if not ok then
      return fail(del_error)
    end
    return ui.print("Removed the cell " .. name .. ".", "ok")
  elseif action == "add" and name and named["in"] and named.out then
    local inbox = block_named(named["in"])
    local outbox = block_named(named.out)
    if not (inbox and outbox) then
      return fail("No chest called " .. tostring(inbox and named.out or named["in"]) .. ".")
    end
    local mode = "bulk"
    local kind = nil
    for _, word in ipairs(plain) do
      if word == "kit" then
        mode = "kit"
      elseif word:match("^@") then
        kind = word
      end
    end
    local def, add_error = crafter.set_cell(name, { kind = kind, inbox = inbox, outbox = outbox,
      mode = mode, max = named.max })
    if not def then
      return fail(add_error)
    end
    ui.print(string.format("Cell %s: %s %s, in %s, out %s. Teach it: logistics cell teach %s",
      name, kind or "", mode, inbox, outbox, name), "ok")
  elseif action == "producer" and name and named.out then
    local outbox = block_named(named.out)
    if not outbox then
      return fail("No chest called " .. named.out .. ".")
    end
    local def, add_error = crafter.set_cell(name, { producer = true, outbox = outbox,
      switch = parse_switch(named.switch) })
    if not def then
      return fail(add_error)
    end
    ui.print("Producer " .. name .. ". Say what it makes: logistics cell makes " .. name
      .. " <item id>", "ok")
  elseif action == "makes" and name and plain[1] then
    local def = crafter.cells[name]
    if not (def and def.producer) then
      return fail("No producer called " .. name .. ".")
    end
    local ok, make_error = crafter.set_recipe({ item = plain[1], cell = name, inputs = {},
      makes = tonumber(plain[2]) or 64 })
    if not ok then
      return fail(make_error)
    end
    ui.print(name .. " makes " .. plain[1] .. ".", "ok")
  else
    cell_usage()
  end
end

--- Run `logistics craft ...`.
-- @tparam {string...} words The command's words (words[1] == "craft").
-- @tparam function connect function() -> connection | nil (prints its own error)
------------------------------------------------------------------------------
-- The short words: machines, recipes, recipe <item> ...
------------------------------------------------------------------------------

local function recipe_usage()
  print("Usage: logistics recipes")
  print("       logistics recipe <item> [show] | teach | new | edit | remove")
  print("       logistics recipe <item> add supply <ingredient> <count> <machine> [slot]")
  print("       logistics recipe <item> add wait <result> <count> <block> [timeout]")
  print("       logistics recipe <item> add retrieve <block> | remove <step n>")
  print("       logistics recipe <item> retries|makes <n> | scrap <item...>")
  print("       logistics recipe <item> keeps <item...> | none  (stays in the machine)")
  print("       logistics recipe <item> machine <block> <@group[:n]>")
end

local SETTING_WORDS = { retries = true, makes = true, scrap = true, machine = true, keeps = true }

-- One change to a recipe in the words of the old step/set commands.
local function change_recipe(crafter, item, change)
  local first = change[1]
  if first == "add" or ((first == "remove" or first == "del") and tonumber(change[2])) then
    return change_steps(crafter, { "craft", "step", item, table.unpack(change) })
  end
  if SETTING_WORDS[first] then
    return change_setting(crafter, { "craft", "set", item, table.unpack(change) })
  end
  return recipe_usage()
end

-- A line editor: the recipe, then one change per line until an empty line.
local function edit_recipe(crafter, item)
  if not crafter.recipe(item) then
    return fail("No recipe for " .. item .. ": 'logistics recipe " .. item .. " new' or teach.")
  end
  show_recipe(crafter.recipe(item))
  ui.print("Change it one line at a time; an empty line ends.", "dim")
  ui.print("  add supply|wait|retrieve ...   remove <step n>   retries|makes <n>", "dim")
  ui.print("  scrap <item...>   machine <block> <@group[:n]>", "dim")
  while true do
    write("> ")
    local line = read()
    if not line or line:match("^%s*$") then
      return
    end
    local change = {}
    for word in line:gmatch("%S+") do
      change[#change + 1] = word
    end
    change_recipe(crafter, item, change)
  end
end

--- logistics recipes | recipe <item> [show | teach | new | edit | remove | <change>]: the
-- recipes of this crafting node.
-- @tparam table words
function logistics_craft_cli.recipe(words)
  local crafter, err = crafter_here()
  if not crafter then
    return fail(err)
  end
  if words[1] == "recipes" then
    return list_recipes(crafter)
  end
  local item, action = words[2], words[3] or "show"
  if not item or item == "help" then
    return recipe_usage()
  end
  if action == "show" then
    local recipe = crafter.recipe(item)
    if not recipe then
      return fail("No recipe for " .. item .. ": teach it ('logistics recipe " .. item
        .. " teach') or write it ('... new', then '... edit').")
    end
    return show_recipe(recipe)
  elseif action == "teach" then
    return teach(crafter, item)
  elseif action == "new" then
    return run_local({ "craft", "new", item })
  elseif action == "edit" then
    return edit_recipe(crafter, item)
  elseif (action == "remove" or action == "forget" or action == "del") and not words[4] then
    return run_local({ "craft", "forget", item })
  end
  return change_recipe(crafter, item, { table.unpack(words, 3) })
end

local function machines_usage()
  print("Usage: logistics machines           every node's machines, busy/slots, kinds")
  print("       logistics machines scan [--yes]  find machines here, group, set them up")
  print("       logistics machines group <name> <block[,block...]>...")
  print("       logistics machines remove <group>")
end

--- logistics machines [scan | group ... | remove <group>]: the network's machines (the
-- capability map), and on a crafting node its groups and unused machine blocks.
-- @tparam table words
-- @tparam function connect
function logistics_craft_cli.machines(words, connect)
  local action = words[2]
  if action == "help" then
    return machines_usage()
  end
  if action == nil then
    logistics_craft_cli.capabilities(connect)
    local crafter = crafter_here()
    if crafter then
      show_groups(crafter)
      scan_cells(crafter)
    end
    return
  end
  local crafter, err = crafter_here()
  if not crafter then
    return fail(err)
  end
  if action == "scan" then
    return scan_machines(crafter, { "craft", "scan", words[3] })
  elseif action == "group" then
    return set_group(crafter, words)
  elseif (action == "remove" or action == "del") and words[3] then
    local ok, del_error = crafter.set_group(words[3], nil)
    if not ok then
      return fail(del_error)
    end
    return ui.print("Group @" .. words[3] .. " removed.", "ok")
  end
  machines_usage()
end

-- The old craft words and their new spelling (still taken for one release).
local NEW_SPELLING = {
  teach = "recipe <item> teach",
  recipes = "recipes",
  show = "recipe <item>",
  new = "recipe <item> new",
  step = "recipe <item> add ... | remove <n> (or: recipe <item> edit)",
  set = "recipe <item> retries|makes|scrap|machine ...",
  forget = "recipe <item> remove",
  group = "machines group <name> <blocks>",
  groups = "machines",
  ["group-del"] = "machines remove <group>",
  scan = "machines scan",
}

function logistics_craft_cli.run(words, connect)
  local action = words[2]
  if action == "help" then
    return usage()
  end
  if NEW_SPELLING[action] then
    ui.print("Now: logistics " .. NEW_SPELLING[action], "dim")
  end
  if LOCAL_COMMANDS[action] then
    return run_local(words)
  end
  if action ~= nil then
    ui.print("Tip: 'logistics get <item>' takes from stock and makes only the rest.", "dim")
  end
  local connection = connect()
  if not connection then
    return
  end
  if action == nil then
    return overview(connection)
  end
  start(connection, action, words[3])
end

return logistics_craft_cli

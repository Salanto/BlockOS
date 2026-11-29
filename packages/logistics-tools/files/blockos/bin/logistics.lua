-- logistics: storage, requests, levels and alarms across the logistics nodes.
--
--   logistics                          full-screen tool (Overview, Catalog, Alarms,
--                                      Alerts, Storage, Nodes)
--   logistics status | alerts | nodes  print the current state
--   logistics storage [list]           every chest with its node, role and label
--   logistics storage role <chest> storage|input|output|ignore
--   logistics storage label <chest> <label...>   (nothing removes it)
--   logistics storage pos <chest> <x y z> | here | clear
--   logistics storage filter <chest> <item...> | clear   (mod:* for a whole mod)
--   logistics storage hold <chest> on | off   (a hold chest: what CraftNet holds)
--                                      an output with a position is a depot
--   logistics request <item> [count] [output | here]
--                                      deliver items to an output chest (here: the
--                                      nearest depot to this computer, by GPS)
--   logistics depots                   the depots, nearest first
--   logistics map                      the network map, with item moves animated
--   logistics board <peripheral> [wall|list|craftnet|master|auto] | off
--                                      a board on a monitor or Display Link: the wall
--                                      (whole network, animated) on big monitors, else
--                                      the list of levels
--   logistics sound note|sound|file <value> [volume] | test
--                                      alarm sound: a note block instrument, a
--                                      Minecraft sound event, or a .dfpwm audio file
--   logistics react add <item> <target> <side> | remove <item> | list
--                                      on THIS computer: a redstone output that stays
--                                      on while the item is low (e.g. run a farm until
--                                      it is refilled); target is "computer" or a relay
--   logistics levels import <node>     move a node's lone-mode levels to the controller
--   logistics node forget <node>       drop a node that was taken down for good
--   logistics node private <node>      managed mode: only members of the role
--                                      logistics-node-<node> see that node's items
--   logistics node side <side>         on a node: which modem is the storage network
--   logistics node alone               on a node: stop reporting to a controller that
--                                      is gone for good, run alone again
--   logistics craft [<item> [count]]  crafting: what can be made, jobs, order some
--                                      (logistics craft help: teaching and recipes)
--   logistics orders                   CraftNet orders and refills, with why they wait
--   logistics order <item> [count] [output]   order items (delivered to the output);
--                                      shows what it would take and asks (--yes: no)
--   logistics order show <id>          the order's chain, why parts wait, its log
--   logistics order cancel|resume <id>       stop an order, or resume a held one
--   logistics capabilities             crafting machine slots per node and in total
--   logistics backup on|off            on the controller: copy the crafting books to BAK-
--                                      floppies, and take them back after a loss
--   logistics library ...              shared recipes any cell of their kind runs, and
--                                      which kind to prefer per item
--   logistics cell ...                 on a crafting node: cells (machines behind an inbox
--                                      and an outbox), producers, teaching them
--   logistics rename <name> | --clear  on the controller: register as logistics-<name>
--   --server <name>                    use the controller "logistics-<name>"
local args = { ... }
local ui = blockos.ui
local logistics = import("logistics")
local logistics_client = import("logistics_client")
local logistics_tool = import("logistics_tool")

-- Shared with the full-screen tool (lib/logistics_tool.lua).
local describe_alert = logistics_tool.describe_alert
local alert_role = logistics_tool.alert_role
local load_alert_history = logistics_tool.load_alert_history
local describe_fill = logistics_tool.describe_fill

local function print_usage()
  print("Usage: logistics [--server <name>]   the full-screen tool")
  print("       logistics status | alerts | nodes | depots | map")
  print("       logistics get <item> [count] [output | here] [--yes]")
  print("                 (from stock; what is missing is made after you say yes)")
  print("       logistics orders | order show|cancel|resume <id> | order <item> [n]")
  print("       logistics chests | chest <chest> [role|label|pos|filter|hold ...]")
  print("       logistics tidy     filtered chests get what belongs in them, everywhere")
  print("       logistics moves [text]   what moved where and why, newest first")
  print("       logistics machines [scan]   machines, busy/slots; scan sets them up")
  print("       logistics recipes | recipe <item> [teach|edit|remove|...]")
  print("       logistics cell ... | library ...   (cells and the shared recipes)")
  print("       logistics board <monitor> [wall|list|craftnet|master|auto] | off")
  print("       logistics node forget|private <node> | side <side> | alone")
  print("       logistics set sound|backup|name|react ...   (settings)")
  print("       logistics levels import <node>")
end

local function parse_args()
  local options = { words = {} }
  local i = 1
  while i <= #args do
    local flag = args[i]
    if flag == "--server" then
      options[flag:sub(3)] = args[i + 1]
      i = i + 1
    elseif flag:match("^%-%-server=") then
      options.server = flag:sub(10)
    else
      options.words[#options.words + 1] = flag
    end
    i = i + 1
  end
  return options
end

local function fail(message)
  ui.print(tostring(message), "error")
end

-- The two usual reasons a node sees no storage at all.
local function print_no_storage_hint()
  ui.print("No storage found. Right-click each wired modem so it turns red,", "warn")
  ui.print("and put it on the storage's interface block (multiblocks).", "warn")
end

local function connect(options)
  local connection, err = logistics_client.connect(options.server, { interactive = true })
  if not connection then
    fail(err)
  end
  return connection
end

------------------------------------------------------------------------------
-- Printing commands
------------------------------------------------------------------------------

local function show_status(connection)
  local data, err = connection.call("status")
  if not data then
    return fail(err)
  end
  ui.title((data.title or "Logistics") .. " (" .. connection.describe .. ")")
  ui.table({
    { title = "ITEM", key = "label" },
    { title = "COUNT", key = "count" },
    { title = "LIMIT", key = "limit" },
    { title = "STATE", key = function(row) return row.is_low and "LOW" or "ok" end },
  }, data.rows, function(row) return row.is_low and "error" or "text" end)
  if data.nodes == 0 then
    ui.print("No node has reported yet: install logistics-node next to the chests.", "warn")
  elseif data.sources == 0 then
    print_no_storage_hint()
  end
end

local function show_nodes(connection)
  local rows, err = connection.call("nodes")
  if not rows then
    return fail(err)
  end
  ui.title("Nodes (" .. connection.describe .. ")")
  ui.table({
    { title = "NODE", key = "name" },
    { title = "CHESTS", key = "blocks" },
    { title = "ITEMS", key = "items" },
    { title = "SEEN", key = function(row) return row.age .. "s ago" end },
  }, rows, function(row) return row.is_stale and "warn" or "text" end)
end

local function show_alerts(connection)
  local history, err = load_alert_history(connection)
  if not history then
    return fail(err)
  end
  ui.title("Recent level alerts (newest first)")
  if #history == 0 then
    ui.print("  (none)", "faint")
  end
  for _, alert in ipairs(history) do
    ui.status(describe_alert(alert), alert_role(alert))
  end
end

local BOARD_STYLES = { auto = true, wall = true, list = true, craftnet = true, master = true }

local function set_board(name, style)
  if not (blockos.user and blockos.user.is_admin) then
    return fail("Only administrators can change the board.")
  end
  if name == "off" then
    blockos.config.set("blockos.logistics.board", nil)
    ui.print("Board turned off.", "ok")
    return
  end
  if not peripheral.isPresent(name) then
    return fail("No peripheral named " .. name)
  end
  if style and not BOARD_STYLES[style] then
    return print_usage()
  end
  blockos.config.set("blockos.logistics.board", name)
  if style then
    blockos.config.set("blockos.logistics.board_style", style)
  end
  ui.print("Board shown on " .. name .. ".", "ok")
  ui.print("A big monitor shows the wall (the whole network); 'list' for levels only,", "dim")
  ui.print("'master' for nodes, levels, CraftNet and alerts on one screen.", "dim")
end

local SOUND_KINDS = { note = true, sound = true, file = true }

local function set_sound(connection, kind, value, volume)
  if kind == "test" then
    local ok, err = connection.call("test_sound")
    if not ok then
      return fail(err)
    end
    return ui.print("Played the alarm sound.", "ok")
  end
  if not SOUND_KINDS[kind] or not value then
    return print_usage()
  end
  local sound = { kind = kind, value = value, volume = tonumber(volume) or 1 }
  local ok, err = connection.call("settings", { sound = sound })
  if not ok then
    return fail(err)
  end
  ui.print("Alarm sound set to " .. kind .. " " .. value .. ".", "ok")
end

-- Find an item by its label or ID among the watched items.
local function find_item(connection, typed)
  local data, err = connection.call("status")
  if not data then
    return nil, err
  end
  -- Exact ID or label first, then any single label containing the text
  -- ("iron" finds "Iron Ingot"), so nobody has to type minecraft:iron_ingot.
  local wanted = typed:lower()
  local partial = {}
  for _, row in ipairs(data.rows) do
    local label = tostring(row.label):lower()
    if row.item == typed or label == wanted then
      return row
    end
    if label:find(wanted, 1, true) or row.item:find(wanted, 1, true) then
      partial[#partial + 1] = row
    end
  end
  if #partial == 1 then
    return partial[1]
  elseif #partial > 1 then
    return nil, "\"" .. typed .. "\" matches several items; be more specific"
  end
  return nil, "no watched item called " .. typed
end

local function show_reactions()
  local reactions = blockos.config.get("blockos.logistics.reactions", {})
  ui.title("Reactions on this computer")
  ui.table({
    { title = "ITEM", key = "item" },
    { title = "OUTPUT", key = function(r) return r.target .. ":" .. r.side end },
  }, reactions)
end

-- logistics react add <item> <target> <side> | remove <item> | list
local function change_reactions(connection, action, typed, target, side)
  if action == "list" or action == nil then
    return show_reactions()
  end
  if not (blockos.user and blockos.user.is_admin) then
    return fail("Only administrators can change reactions.")
  end
  if not typed then
    return print_usage()
  end
  local row, err = find_item(connection, typed)
  if not row then
    return fail(err)
  end
  local kept = {}
  for _, reaction in ipairs(blockos.config.get("blockos.logistics.reactions", {})) do
    if reaction.item ~= row.item then
      kept[#kept + 1] = reaction
    end
  end
  if action == "add" then
    local ok, output_error = logistics.validate_output({ target = target, side = side })
    if not ok then
      return fail(output_error)
    end
    kept[#kept + 1] = { item = row.item, target = target, side = side }
  elseif action ~= "remove" then
    return print_usage()
  end
  blockos.config.set("blockos.logistics.reactions", kept)
  ui.print("Reactions updated.", "ok")
  show_reactions()
end

------------------------------------------------------------------------------
-- Logistics
------------------------------------------------------------------------------

local function describe_storage_fill(row)
  return row.is_missing and "missing"
    or (row.twin_of and ("half of " .. row.twin_of)) or describe_fill(row)
end

-- The role, with a chest's rules: "storage (hold)", "storage: iron_ingot, create:*".
local function describe_role(row)
  if row.role == "port" and row.port then
    return row.port == "paired" and "port (paired)" or "port (pairing...)"
  end
  if row.hold then
    return row.role .. " (hold)"
  end
  if type(row.filter) == "table" and #row.filter > 0 then
    local names = {}
    for _, entry in ipairs(row.filter) do
      names[#names + 1] = entry:gsub("^minecraft:", "")
    end
    return row.role .. ": " .. table.concat(names, ", ")
  end
  return row.role
end

local function show_storages(connection)
  local rows, err = connection.call("storages")
  if not rows then
    return fail(err)
  end
  ui.title("Storage (" .. connection.describe .. ")")
  ui.table({
    { title = "NODE", key = "node" },
    { title = "CHEST", key = "label" },
    { title = "ROLE", key = describe_role },
    { title = "FILL", key = describe_storage_fill },
    { title = "NAME", key = "handle" },
  }, rows, function(row) return row.role == "ignore" and "faint" or "text" end)
end

-- logistics moves [text]: recent moves, newest first, optionally only those that match.
local function show_moves(connection, filter)
  local result, err = connection.call("moves", { since = 0 })
  if not result then
    return fail(err)
  end
  local wanted = filter and filter:lower() or nil
  local shown = 0
  ui.title("Moves (newest first)")
  for index = #result.moves, 1, -1 do
    local line = logistics_tool.describe_move(result.moves[index])
    local is_match = not wanted or (line .. " " .. tostring(result.moves[index].item)):lower()
      :find(wanted, 1, true)
    if is_match and shown < 40 then
      ui.print(line)
      shown = shown + 1
    end
  end
  if shown == 0 then
    ui.print(wanted and ("No moves of \"" .. filter .. "\" since the controller started.")
      or "No moves since the controller started.", "dim")
  end
end

-- logistics tidy: filtered chests get what belongs in them, across the network.
local function tidy(connection)
  local plan, err = connection.call("tidy")
  if not plan then
    return fail(err)
  end
  if #plan.nodes == 0 and #plan.moves == 0 then
    ui.print("Nothing to tidy: no filtered chest is missing anything stored elsewhere.", "ok")
    return
  end
  ui.title("Tidying")
  if #plan.nodes > 0 then
    ui.print("On " .. table.concat(plan.nodes, ", ") .. ": plain chests into the filtered ones.")
  end
  for _, move in ipairs(plan.moves) do
    ui.print(string.format("%d %s: %s -> %s", move.count, move.label, move.from, move.to))
  end
  ui.print("It runs in the background (crossings through the ports); watch the map.", "dim")
end

-- Everything about one chest: where it is, its role and rules, how full it is, and what
-- it holds.
local function show_chest(connection, query)
  local row, err = connection.call("inspect", { storage = query })
  if not row and tostring(err):find("unknown operation", 1, true) then
    return fail("The controller or that chest's node runs an older BlockOS: run 'pkg update'"
      .. " there, then try again.")
  elseif not row then
    return fail(err)
  end
  ui.title("Chest " .. tostring(row.label))
  ui.field("Name", row.node .. "/" .. row.handle, nil, 8)
  ui.field("Role", describe_role(row), nil, 8)
  ui.field("Fill", describe_storage_fill(row), nil, 8)
  if row.pos then
    ui.field("Depot", string.format("%d %d %d", row.pos.x, row.pos.y, row.pos.z), nil, 8)
  end
  ui.print(logistics_tool.describe_contents(row, 12))
  local suggestion = logistics_tool.suggest_label(row)
  if suggestion and suggestion ~= row.label then
    ui.print("Label it: logistics chest " .. query .. " label " .. suggestion, "dim")
  end
  ui.print("Change it: logistics chest " .. query .. " role|label|pos|filter|hold ...", "dim")
end

-- This computer's position by GPS (pocket computers and turtles next to a chest).
local function here()
  return import("net").position()
end

-- pos <chest> x y z | here | clear
local function position_args(call_args, words)
  if words[4] == "clear" then
    call_args.clear_pos = true
  elseif words[4] == "here" then
    local pos, err = here()
    if not pos then
      return nil, err
    end
    call_args.pos = pos
  else
    call_args.pos = { x = tonumber(words[4]), y = tonumber(words[5]), z = tonumber(words[6]) }
  end
  return call_args
end

local STORAGE_ACTIONS = { role = true, label = true, pos = true, filter = true, hold = true }

local function change_storage(connection, words)
  local action, chest = words[2], words[3]
  if action == nil or action == "list" then
    return show_storages(connection)
  end
  if not chest or not STORAGE_ACTIONS[action] then
    return print_usage()
  end
  local call_args = { storage = chest }
  if action == "role" then
    call_args.role = words[4]
  elseif action == "label" then
    call_args.label = table.concat(words, " ", 4)
  elseif action == "filter" then
    if words[4] == "clear" or words[4] == nil then
      call_args.clear_filter = true
    else
      call_args.filter = { table.unpack(words, 4) }
    end
  elseif action == "hold" then
    call_args.hold = words[4] ~= "off"
  else
    local ok, err = position_args(call_args, words)
    if not ok then
      return fail(err)
    end
  end
  local result, err = connection.call("set_storage", call_args)
  if not result then
    return fail(err)
  end
  ui.print("Changed " .. result.storage .. " on " .. tostring(result.node) .. ".", "ok")
  if call_args.hold then
    ui.print("A hold chest keeps only items held for crafting orders: everything else in it"
      .. " moves to your other storage chests over the next rounds.", "warn")
  elseif call_args.filter then
    ui.print("Only those items may go in from now on; nothing was moved.", "dim")
  end
end

local function show_depots(connection)
  local pos = here()
  local depots, err = connection.call("depots", { near = pos })
  if not depots then
    return fail(err)
  end
  ui.title("Depots (" .. connection.describe .. ")")
  ui.table({
    { title = "DEPOT", key = "label" },
    { title = "NODE", key = "node" },
    { title = "AT", key = function(row)
      return row.pos.x .. " " .. row.pos.y .. " " .. row.pos.z
    end },
    { title = "AWAY", key = function(row)
      return row.distance and (math.floor(row.distance) .. "m") or "-"
    end },
  }, depots)
  if #depots == 0 then
    ui.print("No depots yet: 'logistics chest <output chest> pos here'.", "dim")
  end
end

------------------------------------------------------------------------------
-- Levels and nodes
------------------------------------------------------------------------------

local function import_levels(connection, node)
  if not node then
    return print_usage()
  end
  local result, err = connection.call("import_levels", { node = node })
  if not result then
    return fail(err)
  end
  ui.print("Took over " .. result.added .. " levels from " .. node .. ".", "ok")
  ui.print("Alarm outputs stay behind (they used the node's sides): set them again", "dim")
  ui.print("in the Alarms tab.", "dim")
end

-- Managed mode: a role for one node, so it can be kept to some players.
local function make_private(node)
  local found, roles = pcall(import, "roles")
  local has_domain, domain = pcall(import, "domain")
  if not found or not has_domain or not domain.is_joined() then
    return fail("Private nodes need a domain (everything is open without one).")
  end
  local role = logistics.NODE_ROLE_PREFIX .. node
  local ok, err = roles.create(role, logistics.ADMINS, true)
  if not ok then
    return fail(err)
  end
  ui.print("Created " .. role .. " (still open to everyone).", "ok")
  ui.print("To keep it to some players: 'domain group everyone " .. role .. " off',", "dim")
  ui.print("then 'domain group addmember " .. role .. " <user>' (or in dsa).", "dim")
end

local function change_node(connection, action, value)
  if action == "forget" and value then
    local ok, err = connection.call("forget_node", { node = value })
    if not ok then
      return fail(err)
    end
    return ui.print("Forgot node " .. value .. ".", "ok")
  elseif action == "private" and value then
    return make_private(value)
  end
  print_usage()
end

-- On a node: which modem is the storage network (closed for rednet).
local function set_node_side(side)
  local node = import("services").get("logistics.node")
  if not node then
    return fail("Run this on a logistics node (package logistics-node).")
  end
  if not (blockos.user and blockos.user.is_admin) then
    return fail("Only administrators can change the storage modem.")
  end
  if not side or not peripheral.hasType(side, "modem") then
    return fail("No modem on side " .. tostring(side) .. ".")
  end
  local net = import("net")
  local old = node.config.storage_side
  if old and old ~= side and not node.config.is_shared then
    net.close_side(old, true)
  end
  node.config.storage_side = side
  node.config.is_shared = nil
  node.config.side_by_hand = true -- the node never switches it by itself
  node.save()
  net.close_side(side)
  blockos.services.restart("logistics-node")
  ui.print("The storage network is on " .. side .. " (closed for rednet).", "ok")
end

------------------------------------------------------------------------------
-- logistics rename
------------------------------------------------------------------------------

-- In a domain, refuse a name whose record already points at another computer.
local function check_name_is_free(domain, service_type)
  local service = domain.find_service(service_type)
  if service and service.id ~= os.getComputerID() then
    return nil, service_type .. " is already used by " .. tostring(service.host)
  end
  return true
end

-- Give the controller a new name (or none, with --clear). The service registers the
-- new record when it restarts; the old record is removed here.
local function rename(wanted)
  local hub = import("services").get("logistics.hub")
  if not (hub and blockos.services.state("logistics-controller") == "running") then
    fail("Run this on the logistics controller itself.")
    return
  end
  if not (blockos.user and blockos.user.is_admin) then
    fail("Only administrators can rename the controller.")
    return
  end

  local new_name = nil
  if wanted ~= "--clear" then
    local err
    new_name, err = logistics.check_name(wanted)
    if not new_name then
      fail(err)
      return
    end
  end
  local config = hub.config
  if new_name == config.name then
    ui.print("The name is unchanged.", "warn")
    return
  end

  local old_type = logistics_client.service_type(config.name)
  local new_type = logistics_client.service_type(new_name)
  local found, domain = pcall(import, "domain")
  local is_joined = found and domain.is_joined()
  if is_joined then
    local ok, err = check_name_is_free(domain, new_type)
    if not ok then
      fail(err)
      return
    end
  end

  config.name = new_name
  local saved, save_error = hub.hub.save()
  if not saved then
    fail(save_error)
    return
  end
  if is_joined then
    local ok, err = domain.unregister_service(old_type)
    if not ok then
      ui.print("Could not remove the old " .. old_type .. " record: " .. tostring(err), "warn")
    end
  end
  -- Restarting re-registers under the new name (rednet.host and the domain record).
  blockos.services.restart("logistics-controller")

  ui.status("Now registered as " .. new_type .. ".", "ok")
  if new_name then
    ui.print("Other computers: 'logistics --server " .. new_name .. "',", "dim")
    ui.print("or as default: 'set blockos.logistics.server " .. new_name .. "'.", "dim")
  else
    ui.print("Other computers find it without --server again.", "dim")
  end
end

------------------------------------------------------------------------------

local REMOTE_COMMANDS = {
  status = true,
  alerts = true,
  nodes = true,
  depots = true,
  set = true,
  chests = true,
  chest = true,
  tidy = true,
  moves = true,
  map = true,
  levels = true,
  node = true,
}

local options = parse_args()
local command = options.words[1]

-- Old words, still taken for one release: each says its new spelling and is rewritten.
local RENAMED = {
  storage = "chests / chest <chest> ...",
  capabilities = "machines",
  pools = "machines",
  rename = "set name",
  backup = "set backup",
  sound = "set sound",
  react = "set react",
}
if RENAMED[command] then
  ui.print("'logistics " .. command .. "' is now 'logistics " .. RENAMED[command] .. "'.", "dim")
  if command == "storage" then
    local action, chest = options.words[2], options.words[3]
    if action == nil or action == "list" then
      options.words = { "chests" }
    else
      options.words = { "chest", chest, action, table.unpack(options.words, 4) }
    end
  elseif command == "capabilities" or command == "pools" then
    options.words = { "machines" }
  else
    local new_word = command == "rename" and "name" or command
    options.words = { "set", new_word, table.unpack(options.words, 2) }
  end
  command = options.words[1]
end

-- Settings: logistics set sound|backup|name|react ...
local function set_backup(value)
  if value ~= "on" and value ~= "off" then
    print("Usage: logistics set backup on | off   (on the controller)")
  elseif not (blockos.user and blockos.user.is_admin) then
    fail("Only administrators can change this.")
  else
    blockos.config.set("blockos.logistics.backup", value == "on")
    ui.print(value == "on" and "Crafting books are copied to BAK- floppies every few minutes;"
      .. " blank floppies in drives here are claimed." or "No more BAK- copies.", "ok")
  end
end

if command == "set" and options.words[2] == "name" then
  if options.words[3] then
    rename(options.words[3])
  else
    print("Usage: logistics set name <name> | --clear   (on the controller)")
  end
elseif command == "set" and options.words[2] == "backup" then
  set_backup(options.words[3])
elseif command == "set" and options.words[2] ~= "sound" and options.words[2] ~= "react" then
  print("Usage: logistics set sound note|sound|file <value> [volume] | test")
  print("       logistics set react add <item> <target> <side> | remove <item> | list")
  print("       logistics set backup on | off")
  print("       logistics set name <name> | --clear")
elseif command == "machines" then
  import("logistics_craft_cli").machines(options.words, function() return connect(options) end)
elseif command == "recipe" or command == "recipes" then
  import("logistics_craft_cli").recipe(options.words)
elseif command == "board" then
  if options.words[2] then
    set_board(options.words[2], options.words[3])
  else
    print_usage()
  end
elseif command == "node" and options.words[2] == "side" then
  set_node_side(options.words[3])
elseif command == "node" and options.words[2] == "alone" then
  local node = import("services").get("logistics.node")
  if not (node and node.go_alone) then
    fail("Run this on a logistics node (package logistics-node).")
  elseif not (blockos.user and blockos.user.is_admin) then
    fail("Only administrators can change this.")
  else
    node.go_alone()
    ui.print("This node runs alone now ('logistics' works here again).", "ok")
  end
elseif command == "get" then
  import("logistics_craft_cli").get(options.words, function() return connect(options) end)
elseif command == "request" then
  -- Old name: still works for one release, says the new one.
  ui.print("'logistics request' is now 'logistics get' (it also offers to make the rest).",
    "dim")
  import("logistics_craft_cli").get(options.words, function() return connect(options) end)
elseif command == "craft" then
  import("logistics_craft_cli").run(options.words, function() return connect(options) end)
elseif command == "order" or command == "orders" then
  import("logistics_craft_cli").orders(options.words, function() return connect(options) end)
elseif command == "library" then
  import("logistics_craft_cli").library(options.words, function() return connect(options) end)
elseif command == "cell" then
  import("logistics_craft_cli").cells(options.words)
elseif command == nil or REMOTE_COMMANDS[command] then
  local connection = connect(options)
  if not connection then
    return
  end
  if command == "status" then
    show_status(connection)
  elseif command == "alerts" then
    show_alerts(connection)
  elseif command == "nodes" then
    show_nodes(connection)
  elseif command == "depots" then
    show_depots(connection)
  elseif command == "set" and options.words[2] == "sound" then
    set_sound(connection, options.words[3], options.words[4], options.words[5])
  elseif command == "map" then
    logistics_tool.show_map(connection)
  elseif command == "tidy" then
    tidy(connection)
  elseif command == "moves" then
    show_moves(connection, options.words[2] and table.concat(options.words, " ", 2) or nil)
  elseif command == "chests" then
    show_storages(connection)
  elseif command == "chest" and options.words[2] and not options.words[3] then
    show_chest(connection, options.words[2])
  elseif command == "chest" and options.words[2] then
    change_storage(connection, { "storage", options.words[3], options.words[2],
      table.unpack(options.words, 4) })
  elseif command == "set" and options.words[2] == "react" then
    change_reactions(connection, options.words[3], options.words[4], options.words[5],
      options.words[6])
  elseif command == "levels" and options.words[2] == "import" then
    import_levels(connection, options.words[3])
  elseif command == "node" then
    change_node(connection, options.words[2], options.words[3])
  elseif command == nil then
    logistics_tool.run(connection)
  else
    print_usage()
  end
else
  print_usage()
end

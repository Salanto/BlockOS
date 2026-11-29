--- The logistics tool's full-screen interface (tabs: Overview, Catalog, Alarms,
-- Alerts, Storage, Nodes, Crafting) and the formatting it shares with the `logistics`
-- command. Kept apart from bin/logistics.lua so the command stays argument
-- parsing and dispatch.
-- @module logistics_tool

local logistics = import("logistics")
local ui = import("ui")

local logistics_tool = {}

local function fail(message)
  ui.print(tostring(message), "error")
end

logistics_tool.NO_STORAGE_SHORT = "No storage found: right-click each wired modem"
--- Shown while no node has reported to the controller yet.
logistics_tool.NO_NODES_SHORT = "No nodes yet: install logistics-node by chests"

logistics_tool.DEFAULT_REQUEST = 64

function logistics_tool.describe_fill(row)
  if not row.size then
    return "-"
  end
  return row.used .. "/" .. row.size .. " slots"
end

--- What a chest is, in at most 8 characters, with what matters most about it: a port's
-- pairing (`port ok` / `pairing`), a depot, a hold chest; else its role.
-- @tparam table row A row of the storages op.
-- @treturn string
function logistics_tool.role_text(row)
  if row.role == "port" and row.port then
    return row.port == "paired" and "port ok" or "pairing"
  elseif row.role == "output" and row.pos then
    return "depot"
  elseif row.hold then
    return "hold"
  end
  return tostring(row.role)
end

--- A list line: the name filling the screen's width, the number lined up at the right,
-- an optional short note after it.
-- @tparam string name
-- @tparam string|number number
-- @tparam[opt] string note
-- @treturn string
function logistics_tool.columns(name, number, note)
  local width = ui.size() - 4 -- the row's pointer, and the scroll arrow
  local note_width = note and (#note + 1) or 0
  local name_width = math.max(8, width - 8 - note_width)
  return string.format("%-" .. name_width .. "s %7s%s", ui.fit(tostring(name), name_width),
    tostring(number), note and (" " .. note) or "")
end

--- One move of the log as a line: when, how many of what, where from and to, why.
-- @tparam table move From the moves op.
-- @treturn string
function logistics_tool.describe_move(move)
  local when = move.at and os.date("%H:%M", math.floor(move.at / 1000)) or "--:--"
  local where
  if move.crossing then
    where = tostring(move.from_node) .. " -> " .. tostring(move.node)
  else
    where = string.format("%s: %s -> %s", tostring(move.node),
      move.from_label or move.from or "?", move.to_label or move.to or "?")
  end
  return string.format("%s %5d %s  %s%s", when, move.count or 0,
    logistics.display_name(move.label, move.item), where,
    move.why and (" (" .. move.why .. ")") or "")
end

--- A label for an inventory from what it holds: its main item (most of what is inside),
-- else the mod everything comes from ("create items"), else nothing.
-- @tparam table info From the inspect op: { items = { { item, label, count } }, total }.
-- @treturn string|nil
function logistics_tool.suggest_label(info)
  local items = info.items or {}
  if #items == 0 then
    return nil
  end
  if #items == 1 or items[1].count >= (info.total or 0) * 0.6 then
    return items[1].label
  end
  local mod = items[1].item:match("^([^:]+):")
  for _, entry in ipairs(items) do
    if entry.item:match("^([^:]+):") ~= mod then
      return nil
    end
  end
  return mod and (mod .. " items") or nil
end

--- What an inventory holds, as one short text for a card ("640 Iron Ingot, ...").
-- @tparam table info From the inspect op.
-- @tparam[opt] number most Items named before "+N more" (default 6).
-- @treturn string
function logistics_tool.describe_contents(info, most)
  local items = info.items or {}
  if #items == 0 then
    return "Empty."
  end
  most = most or 6
  local parts = {}
  for index = 1, math.min(most, #items) do
    parts[index] = items[index].count .. " " .. items[index].label
  end
  local more = (info.kinds or #items) - #parts
  local text = string.format("Holds %d kind(s), %d item(s): %s", info.kinds or #items,
    info.total or 0, table.concat(parts, ", "))
  return more > 0 and (text .. ", +" .. more .. " more") or text
end

--- A filter from what an inventory holds: the items ticked, and "mod:*" for mods ticked.
-- @tparam table choices { { item = id } | { mod = name } }
-- @tparam table ticked [index] = true
-- @treturn table filter entries (at most logistics.MAX_FILTER)
-- @treturn boolean whether some had to be left out
function logistics_tool.filter_from(choices, ticked)
  local filter = {}
  for index, choice in ipairs(choices) do
    if ticked[index] then
      filter[#filter + 1] = choice.mod and (choice.mod .. ":*") or choice.item
    end
  end
  local most = import("logistics").MAX_FILTER
  local is_cut = #filter > most
  while #filter > most do
    table.remove(filter)
  end
  return filter, is_cut
end

function logistics_tool.describe_request(result, count)
  local text = string.format("Moved %d of %d %s to %s.", result.moved, count,
    tostring(result.label), tostring(result.output))
  if result.node then
    text = text:sub(1, -2) .. " on " .. result.node .. "."
  end
  return text, result.moved < count and "warn" or "ok"
end

-- "12:04 LOW: Copper Ingot 0/1".
function logistics_tool.describe_alert(alert)
  local state = alert.is_low and "LOW" or "ok again"
  local time = alert.time and (alert.time .. " ") or ""
  return string.format("%s%s: %s %d/%d", time, state, alert.label or alert.item, alert.count,
    alert.limit)
end

-- Only the newest alert of an item is in colour; older ones are history.
function logistics_tool.alert_role(alert)
  if not alert.is_current then
    return "faint"
  end
  return alert.is_low and "error" or "ok"
end

function logistics_tool.load_alert_history(connection)
  local alerts, err = connection.call("alerts")
  return alerts and logistics.alert_history(alerts), err
end

-- Short local names inside the tool.
local NO_STORAGE_SHORT = logistics_tool.NO_STORAGE_SHORT
local NO_NODES_SHORT = logistics_tool.NO_NODES_SHORT
local DEFAULT_REQUEST = logistics_tool.DEFAULT_REQUEST
local describe_alert = logistics_tool.describe_alert
local alert_role = logistics_tool.alert_role
local load_alert_history = logistics_tool.load_alert_history
local describe_fill = logistics_tool.describe_fill
local describe_request = logistics_tool.describe_request

------------------------------------------------------------------------------
-- The tool
------------------------------------------------------------------------------

function logistics_tool.show_map(connection)
  local ok, err = import("logistics_map").run(connection)
  if not ok then
    fail(err)
  end
end

--- Run the full-screen tool until q is pressed.
-- @tparam table connection From logistics_client.connect.
function logistics_tool.run(connection)
  local app = nil -- the running tab app (tab_app), for status messages

  local function set_message(text, role)
    if app then
      app.set_message(text, role)
    end
  end

  local function run(op, call_args, success)
    local result, err = connection.call(op, call_args)
    if result then
      set_message(success, "ok")
    else
      set_message(err, "error")
    end
    return result
  end

  local function choose_sound()
    local kinds = { "note", "sound", "file" }
    local labels = { "Note block instrument", "Minecraft sound", "Audio file (.dfpwm)" }
    local examples = { "bell", "minecraft:block.bell.use", "/sounds/alert.dfpwm" }
    local choice = ui.menu({
      title = "Alarm sound",
      text = "A .dfpwm file plays any recording, e.g. an ALERT voice clip.",
      items = labels,
    })
    local answers = ui.form(labels[choice], {
      { label = "Value (" .. examples[choice] .. "): " },
      { label = "Volume 1-3: " },
    })
    if answers then
      local volume = tonumber(answers[2]) or 1
      local sound = { kind = kinds[choice], value = answers[1], volume = volume }
      run("settings", { sound = sound }, "Alarm sound changed.")
    end
  end

  local function load_watches()
    local data = connection.call("watches")
    return data and data.watches or {}
  end

  local tabs = {}

  tabs[1] = {
    title = "Overview",
    searchable = true,
    load = function()
      local data, err = connection.call("status")
      if data and data.nodes == 0 then
        set_message(NO_NODES_SHORT, "warn")
      elseif data and data.sources == 0 then
        set_message(NO_STORAGE_SHORT, "warn")
      end
      return data and data.rows, err
    end,
    describe = function(row)
      local target = row.refill_to and (" to " .. row.refill_to) or ""
      return logistics_tool.columns(logistics.display_name(row.label, row.item),
        row.count .. "/" .. row.limit, (target ~= "" and (target:sub(2) .. " ") or "")
        .. (row.is_low and "LOW" or ""))
    end,
    role = function(row) return row.is_low and "error" or nil end,
    hints = { { "e", "Limit" }, { "f", "Refill to" }, { "d", "Unwatch" } },
    keys = {
      f = function(row)
        local answers = ui.form("Refill " .. row.label .. " to (0 = off)",
          { { label = "Refill to: " } })
        if answers then
          local refill_to = tonumber(answers[1]) or 0
          run("watch", { item = row.item, limit = row.limit, refill_to = refill_to },
            refill_to > 0 and ("Refills to " .. refill_to .. ".") or "Refill target removed.")
        end
      end,
      e = function(row)
        local answers = ui.form("Limit for " .. row.label, { { label = "Limit: " } })
        if answers then
          run("watch", { item = row.item, limit = tonumber(answers[1]) or 0 }, "Limit changed.")
        end
      end,
      d = function(row)
        if ui.confirm("Stop watching " .. row.label .. "?") then
          run("unwatch", { item = row.item }, "No longer watched.")
        end
      end,
    },
  }

  tabs[2] = {
    title = "Catalog",
    rowless = { W = true },
    searchable = true,
    search_text = function(row)
      return logistics.display_name(row.label, row.item) .. " " .. row.label .. " " .. row.item
    end,
    load = function() return connection.call("catalog") end,
    describe = function(row)
      -- "*" marks watched items (the legend is in the keys list, ?).
      return logistics_tool.columns(logistics.display_name(row.label, row.item), row.count,
        row.is_watched and "*" or " ")
    end,
    hints = { { "g", "Get" }, { "w", "Watch (*)" }, { "W", "Watch all" } },
    keys = {
      -- Like `logistics get`: what is in stock now, the rest made after a yes.
      g = function(row)
        local answers = ui.form("Get " .. row.label .. " (" .. row.count .. " stored)",
          { { label = "How many (" .. DEFAULT_REQUEST .. "): " } })
        if not answers then
          return
        end
        local count = tonumber(answers[1]) or DEFAULT_REQUEST
        local result, err = connection.call("request", { item = row.item, count = count })
        local moved = result and result.moved or 0
        if moved >= count then
          return set_message(describe_request(result, count))
        end
        local missing = count - moved
        local output = result and result.output or nil
        local answer = connection.call("order", { item = row.item, count = missing,
          output = output, preview = true })
        if not (answer and answer.preview and answer.preview.ok) then
          return set_message(result and describe_request(result, count) or err, "warn")
        end
        local question = string.format("%s%d more can be made. Make them?",
          moved > 0 and (moved .. " came from stock. ") or "", missing)
        if not ui.confirm(question) then
          return set_message(result and describe_request(result, count) or "Not made.")
        end
        local placed, order_error = connection.call("order", { item = row.item,
          count = missing, output = output })
        if placed then
          set_message(string.format("Order #%d: %d %s; follow it with logistics orders.",
            placed.order or 0, missing, row.label), "ok")
        else
          set_message(order_error, "error")
        end
      end,
      w = function(row)
        local default = tostring(math.max(1, math.floor(row.count / 2)))
        local answers = ui.form("Watch " .. row.label .. " (now " .. row.count .. ")",
          { { label = "Limit (" .. default .. "): " } })
        if answers then
          local limit = tonumber(answers[1]) or tonumber(default)
          run("watch", { item = row.item, limit = limit }, row.label .. " is watched.")
        end
      end,
      W = function()
        local answers = ui.form("Watch everything", { { label = "Limit as % of count: " } })
        if answers then
          local share = (tonumber(answers[1]) or 50) / 100
          local result = run("watch_all", { share = share }, "Watching more items.")
          if result then
            set_message("Added " .. result.added .. " items.", "ok")
          end
        end
      end,
    },
  }

  tabs[3] = {
    title = "Alarms",
    searchable = true,
    rowless = { s = true, t = true },
    load = function() return load_watches() end,
    describe = function(row)
      local outputs = {}
      for _, output in ipairs(row.outputs or {}) do
        outputs[#outputs + 1] = output.target .. ":" .. output.side
      end
      local shown = #outputs > 0 and table.concat(outputs, " ") or "-"
      return string.format("%-18s %s", row.label, shown)
    end,
    hints = { { "o", "Output" }, { "x", "Clear" }, { "s", "Sound" }, { "t", "Test" } },
    keys = {
      s = choose_sound,
      t = function() run("test_sound", nil, "Played the alarm sound.") end,
      o = function(row)
        local targets = connection.call("outputs")
        if not targets then
          return set_message("Only admins can change alarms.", "error")
        end
        local names = {}
        for index, target in ipairs(targets) do
          names[index] = target.target
        end
        local target_menu = { title = "Redstone output for " .. row.label, items = names }
        local target = targets[ui.menu(target_menu)]
        local side_menu = { title = "Side of " .. target.target, items = logistics.SIDES }
        local side = logistics.SIDES[ui.menu(side_menu)]
        local outputs = row.outputs or {}
        outputs[#outputs + 1] = { target = target.target, side = side }
        run("watch", { item = row.item, limit = row.limit, outputs = outputs }, "Output added.")
      end,
      x = function(row)
        run("watch", { item = row.item, limit = row.limit, outputs = {} }, "Outputs cleared.")
      end,
    },
  }

  tabs[4] = {
    title = "Alerts",
    load = function() return load_alert_history(connection) end,
    describe = describe_alert,
    role = alert_role,
    hints = {},
    keys = {},
  }

  -- Storage --------------------------------------------------------------

  -- node/handle: two nodes may have a chest of the same name.
  local function storage_ref(row)
    return row.node and (row.node .. "/" .. row.handle) or row.handle
  end

  local function set_role(row, role)
    if row then
      local message = row.label .. " is now " .. role .. "."
      run("set_storage", { storage = storage_ref(row), role = role }, message)
    end
  end

  local function set_label(row)
    local answers = ui.form("Label for " .. row.handle, { { label = "Label: " } })
    if answers then
      run("set_storage", { storage = storage_ref(row), label = answers[1] }, "Label set.")
    end
  end

  -- An inventory's card: what it holds, its role and rules, and actions that start from
  -- the contents (a label from the main item, a filter ticked from what is inside).
  local ROLE_CHOICES = { "storage", "input", "output", "ignore", "port", "machine", "recycle" }

  -- One change from the card: what it did, or why not (the card shows either).
  local function card_change(call_args, done)
    local result, err = connection.call("set_storage", call_args)
    if result then
      return done
    end
    return "Not changed: " .. tostring(err)
  end

  local function filter_from_contents(row, info)
    local choices, items, mods = {}, {}, {}
    for _, entry in ipairs(info.items or {}) do
      choices[#choices + 1] = { item = entry.item }
      items[#items + 1] = { label = entry.label, detail = entry.item, is_checked = true }
      local mod = entry.item:match("^([^:]+):")
      if mod and not mods[mod] then
        mods[mod] = true
      end
    end
    for mod in pairs(mods) do
      choices[#choices + 1] = { mod = mod }
      items[#items + 1] = { label = "everything from " .. mod, detail = mod .. ":*" }
    end
    if #choices == 0 then
      return set_message("It is empty: put in what belongs there first.", "warn")
    end
    local ticked = ui.checklist({ title = "Filter for " .. row.label,
      text = "Only the ticked items go into it (sorting puts them there first).",
      items = items })
    if not ticked then
      return
    end
    local filter, is_cut = logistics_tool.filter_from(choices, ticked)
    if #filter == 0 then
      return "Nothing ticked: the filter is unchanged."
    end
    return card_change({ storage = storage_ref(row), filter = filter },
      string.format("Filter set: only %s may go in%s. Nothing was moved.",
        table.concat(filter, ", "), is_cut and " (the first " .. #filter .. " only)" or ""))
  end

  local function inventory_card(row)
    local note = nil -- what the last change did, shown on top of the card
    while true do
      local info, err = connection.call("inspect", { storage = storage_ref(row) })
      if not info and tostring(err):find("unknown operation", 1, true) then
        -- The controller or the chest's node runs a version from before inventory cards:
        -- the card still opens with what the list knows, and says what to update.
        info = {}
        for key, value in pairs(row) do
          info[key] = value
        end
        info.items, info.older = {}, "Contents unknown: the controller or node "
          .. tostring(row.node) .. " runs an older BlockOS (pkg update there)."
      elseif not info then
        return set_message(err, "error")
      end
      row = info
      local rules = info.hold and ", hold chest" or ""
      if type(info.filter) == "table" and #info.filter > 0 then
        rules = rules .. ", filter: " .. table.concat(info.filter, " ")
      end
      if info.twin_of then
        rules = rules .. ", the other half of " .. info.twin_of .. " (counted there)"
      end
      if info.hold then
        rules = rules .. " (keeps only items held for crafting orders)"
      end
      local text = string.format("%s%s on %s: %s%s, %s.\n%s", note and (note .. "\n") or "",
        info.handle, info.node, info.role, rules, describe_fill(info),
        info.older or logistics_tool.describe_contents(info))
      local suggestion = logistics_tool.suggest_label(info)
      local labels, actions = {}, {}
      local function action(label, fn)
        labels[#labels + 1] = label
        actions[#actions + 1] = fn
      end
      if suggestion and suggestion ~= info.label then
        action("Label it \"" .. suggestion .. "\"", function()
          return card_change({ storage = storage_ref(row), label = suggestion },
              "Labelled \"" .. suggestion .. "\".")
        end)
      end
      action("Type a label", function() set_label(row) end)
      action("Role: what it is for (now " .. info.role .. ")", function()
        local choice = ui.menu({ title = "Role of " .. info.label, items = ROLE_CHOICES })
        set_role(row, ROLE_CHOICES[choice])
        return "Role set to " .. ROLE_CHOICES[choice] .. "."
      end)
      if info.role == "storage" then
        action("Only let these items in (choose from what is inside; nothing moves out)",
          function() return filter_from_contents(row, info) end)
        if type(info.filter) == "table" and #info.filter > 0 then
          action("Remove the filter (anything may go in again)", function()
            return card_change({ storage = storage_ref(row), clear_filter = true },
                "Filter removed: anything may go in again.")
          end)
        end
        if info.hold then
          action("Stop being a hold chest", function()
            return card_change({ storage = storage_ref(row), hold = false },
                "No longer a hold chest: it is ordinary storage again.")
          end)
        else
          -- A hold chest empties itself of everything not held: ask, and say so plainly.
          action("Make it a hold chest (crafting orders only; it empties itself)", function()
            local question = string.format("A hold chest keeps only items held for crafting"
              .. " orders. The %d item(s) in it now move to your other storage chests. Make"
              .. " it a hold chest?", info.total or 0)
            if not ui.confirm(question) then
              return "Not changed."
            end
            return card_change({ storage = storage_ref(row), hold = true },
                "Now a hold chest: its other items move out over the next rounds.")
          end)
        end
      end
      action("Done (back to the list)", nil)
      local choice = ui.menu({ title = "Inventory " .. info.label, text = text, items = labels })
      if not actions[choice] then
        return
      end
      note = actions[choice]()
    end
  end

  -- Find a chest by dropping an item into it: whichever block's contents
  -- changed meanwhile is the one. Sorting pauses meanwhile, so the input
  -- chest and its targets do not change on their own.
  local function find_chest()
    local started = run("find_start", nil, nil)
    if not started then
      return
    end
    local is_done = ui.confirm("Drop any item into the chest, then choose yes.")
    local changed = connection.call("find_finish", { id = started.id }) or {}
    if not is_done then
      return set_message(nil)
    end
    if #changed == 0 then
      return set_message("No chest changed; is its modem switched on (red)?", "warn")
    end
    local row = changed[1]
    if #changed > 1 then
      local names = {}
      for index, candidate in ipairs(changed) do
        names[index] = candidate.label
      end
      row = changed[ui.menu({ title = "Several chests changed", items = names })]
    end
    -- Show what it holds, so naming it and choosing its role and filter is easy.
    inventory_card(row)
  end

  -- An output with a position is a depot: requests "near" a place go to the nearest.
  local function set_position(row)
    local answers = ui.form("Position of " .. row.label,
      { { label = "x y z (empty: here by GPS, - clears): " } })
    if not answers then
      return
    end
    local text = answers[1]
    local change = { storage = storage_ref(row) }
    if text == "-" then
      change.clear_pos = true
    elseif text == "" then
      change.pos = import("net").position()
      if not change.pos then
        return set_message("No GPS fix here; type the position instead.", "warn")
      end
    else
      local x, y, z = text:match("^%s*(%-?%d+)[%s,]+(%-?%d+)[%s,]+(%-?%d+)%s*$")
      if not x then
        return set_message("Type three numbers: x y z.", "warn")
      end
      change.pos = { x = tonumber(x), y = tonumber(y), z = tonumber(z) }
    end
    run("set_storage", change, change.clear_pos and "Position removed." or "Position set.")
  end

  -- A configured chest that is gone (e.g. its modem was re-placed).
  local function forget(row)
    if row and row.is_missing and ui.confirm("Forget " .. row.label .. "?") then
      run("set_storage", { storage = storage_ref(row), forget = true },
        row.label .. " forgotten.")
    elseif row then
      set_message("Only missing chests can be forgotten.", "warn")
    end
  end

  tabs[5] = {
    title = "Storage",
    searchable = true,
    rowless = { f = true, m = true },
    load = function() return connection.call("storages") end,
    describe = function(row)
      -- What matters first, so a small screen never cuts it off: node, what the chest is
      -- (with a port's pairing), its fill; the label takes the width that is left.
      local fill = row.is_missing and "missing"
        or (row.twin_of and "half") or (row.size and (row.used .. "/" .. row.size)) or "-"
      local width = ui.size() - 4
      local label_width = math.max(6, width - 10 - 8 - 7 - 3)
      return string.format("%-10s %-" .. label_width .. "s %-8s %s", ui.fit(row.node or "", 10),
        ui.fit(row.label, label_width), logistics_tool.role_text(row), fill)
    end,
    role = function(row) return row.role == "ignore" and "faint" or nil end,
    -- How full each chest is, as a meter where the row has room.
    after_row = function(row, y, free_x, width)
      if row.size and row.size > 0 and not row.is_missing then
        ui.row_meter(y, free_x, width, row.used / row.size)
      end
    end,
    hints = { { "Enter", "Open" }, { "f", "Find" }, { "m", "Map" }, { "l", "Label" },
      { "s/i/o/x/t/c/y", "Role" }, { "p", "Position" }, { "d", "Forget" } },
    keys = {
      enter = function(row)
        if row.is_missing then
          return set_message("It is missing: nothing to show (d forgets it).", "warn")
        end
        inventory_card(row)
      end,
      m = function() logistics_tool.show_map(connection) end,
      f = find_chest,
      l = set_label,
      p = set_position,
      s = function(row) set_role(row, "storage") end,
      i = function(row) set_role(row, "input") end,
      o = function(row) set_role(row, "output") end,
      x = function(row) set_role(row, "ignore") end,
      t = function(row) set_role(row, "port") end,
      c = function(row) set_role(row, "machine") end,
      y = function(row) set_role(row, "recycle") end,
      d = forget,
    },
  }

  tabs[6] = {
    title = "Nodes",
    searchable = true,
    load = function() return connection.call("nodes") end,
    describe = function(row)
      local health = row.is_stale and "STALE" or "ok"
      return string.format("%-14s %3d chests %5d items %5ss %s", ui.fit(row.name, 14),
        row.blocks, row.items, tostring(row.age), health)
    end,
    role = function(row) return row.is_stale and "warn" or nil end,
    hints = { { "d", "Forget" } },
    keys = {
      d = function(row)
        if ui.confirm("Forget node " .. row.name .. "? (It comes back if it reports.)") then
          run("forget_node", { node = row.name }, row.name .. " forgotten.")
        end
      end,
    },
  }

  -- Crafting: jobs first, then what can be crafted.
  tabs[7] = {
    title = "Crafting",
    searchable = true,
    load = function()
      local recipes, err = connection.call("recipes")
      if not recipes then
        return nil, err
      end
      local rows = {}
      for _, job in ipairs(connection.call("jobs") or {}) do
        job.is_job = true
        rows[#rows + 1] = job
      end
      for _, recipe in ipairs(recipes) do
        rows[#rows + 1] = recipe
      end
      return rows
    end,
    describe = function(row)
      if row.is_job then
        return string.format("%-8s %-18s %d/%d %s", row.state, ui.fit(row.item, 18),
          row.made or 0, row.count or 0, row.note or "")
      end
      return logistics_tool.columns(logistics.display_name(row.label, row.item), row.count,
        "on " .. tostring(row.node))
    end,
    role = function(row)
      if row.is_job and row.state == "failed" then
        return "error"
      elseif row.is_job and row.state == "waiting" then
        return "warn"
      end
      return row.is_job and "dim" or nil
    end,
    hints = { { "c", "Craft" } },
    keys = {
      c = function(row)
        if row.is_job then
          return set_message("Pick an item below the jobs.", "warn")
        end
        local answers = ui.form("Craft " .. row.label, { { label = "How many: ", default = "1" } })
        if answers then
          local count = tonumber(answers[1]) or 1
          run("craft", { item = row.item, count = count },
            "Crafting " .. count .. " " .. row.label .. " on " .. row.node .. ".")
        end
      end,
    },
  }

  -- Moves: what went where and why, newest first (searchable: "/ pink").
  tabs[#tabs + 1] = {
    title = "Moves",
    searchable = true,
    load = function()
      local result, err = connection.call("moves", { since = 0 })
      if not result then
        return nil, err
      end
      local rows = {}
      for index = #result.moves, 1, -1 do
        rows[#rows + 1] = result.moves[index]
      end
      return rows
    end,
    describe = function(move) return logistics_tool.describe_move(move) end,
    search_text = function(move)
      return logistics_tool.describe_move(move) .. " " .. tostring(move.item)
    end,
    hints = {},
    keys = {},
  }

  import("tab_app").run({
    title = "Logistics " .. ui.GLYPHS.dot .. " " .. connection.describe,
    right = function() return blockos.user and blockos.user.name end,
    tabs = tabs,
    on_start = function(running) app = running end,
  })
end

return logistics_tool

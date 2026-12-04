--- The storage app: every item in every storage room, searched as you type, fetched to
-- a terminal's output chest. Works with the keyboard alone, on basic and advanced
-- computers and pocket computers; counts update live as rooms push changes.
--
--   type       search (every word must match the name or the item id)
--   Up/Down    choose an item (Page Up/Down: a screen at a time)
--   Enter      get some: asks how many, then fetches to the chosen terminal
--   Tab        the next terminal to deliver to (a pocket computer picks one this way)
--   Ctrl+T     close
-- @module storage_app

local storage = import("storage")
local ui = import("ui")
local wire = import("wire")

local storage_app = {}

--- Seconds between renewing the rooms' change subscriptions.
storage_app.RENEW_SECONDS = 40

--- Create the app's state over a storage client.
-- @tparam table options
--   client    { rooms() -> { { hostname, id } }, call(id, op, args) } (default: storage)
--   terminal  this computer's terminal config, if it is one (storage_terminal.config())
-- @treturn table app
function storage_app.new(options)
  local client = options.client or storage
  local app = {
    rooms = {},       -- [hostname] = { id, items = { [key] = { count, label } } }
    targets = {},     -- terminals to deliver to: { { name, room, room_id, output } }
    target = 1,
    query = "",
    selected = 1,
    scroll = 0,
    message = nil,
    message_role = "dim",
  }

  local function say(text, role)
    app.message, app.message_role = text, role or "dim"
  end

  --- Load every room's catalogue and terminals, and subscribe to their changes.
  function app.load()
    local rooms, err = client.rooms()
    if not rooms then
      say(tostring(err), "error")
      return
    end
    app.rooms, app.targets = {}, {}
    local own = options.terminal
    if own then
      app.targets[1] = { name = "this terminal", room = own.room, room_id = own.room_id,
        output = own.output }
    end
    for _, found in ipairs(rooms) do
      local catalogue = client.call(found.id, "catalogue")
      app.rooms[found.hostname] = { id = found.id, items = catalogue and catalogue.items or {} }
      client.call(found.id, "subscribe")
      local terminals = client.call(found.id, "terminals") or {}
      local names = {}
      for name in pairs(terminals) do
        names[#names + 1] = name
      end
      table.sort(names)
      for _, name in ipairs(names) do
        local is_own = own and own.room == found.hostname and own.output == terminals[name].output
        if not is_own then
          app.targets[#app.targets + 1] = { name = name, room = found.hostname,
            room_id = found.id, output = terminals[name].output }
        end
      end
    end
    if #rooms == 0 then
      say("No storage room found.", "error")
    end
  end

  --- A room pushed new counts.
  -- @tparam string room_name
  -- @tparam table items [key] = count
  function app.changed(room_name, items)
    local room = app.rooms[room_name]
    if not room then
      return
    end
    for key, count in pairs(items) do
      if count <= 0 then
        room.items[key] = nil
      else
        room.items[key] = room.items[key] or {}
        room.items[key].count = count
      end
    end
  end

  local function matches(row, words)
    local text = (row.label .. " " .. row.key):lower()
    for _, word in ipairs(words) do
      if not text:find(word, 1, true) then
        return false
      end
    end
    return true
  end

  --- The items to show: every room's added up, filtered by the search, by name.
  -- @treturn {table...} { key, label, count, rooms = { [room] = count } }
  function app.rows()
    local merged = {}
    for room_name, room in pairs(app.rooms) do
      for key, item in pairs(room.items) do
        local row = merged[key]
        if not row then
          row = { key = key, label = item.label or key:gsub("^[^:]*:", ""), count = 0,
            rooms = {} }
          merged[key] = row
        end
        row.count = row.count + item.count
        row.rooms[room_name] = item.count
        if item.label then
          row.label = item.label
        end
      end
    end
    local words = {}
    for word in app.query:lower():gmatch("%S+") do
      words[#words + 1] = word
    end
    local rows = {}
    for _, row in pairs(merged) do
      if matches(row, words) then
        rows[#rows + 1] = row
      end
    end
    table.sort(rows, function(a, b)
      if a.label ~= b.label then
        return a.label < b.label
      end
      return a.key < b.key
    end)
    return rows
  end

  --- Fetch some of a row to the chosen terminal.
  -- @tparam table row
  -- @tparam number count
  -- @treturn boolean
  function app.fetch(row, count)
    local target = app.targets[app.target]
    if not target then
      say("No terminal to deliver to: set one up with 'terminal setup'.", "error")
      return false
    end
    if not row.rooms[target.room] then
      local where = {}
      for room_name in pairs(row.rooms) do
        where[#where + 1] = room_name
      end
      table.sort(where)
      say(row.label .. " is only in " .. table.concat(where, ", ") .. "; "
        .. target.name .. " is in " .. target.room .. ".", "error")
      return false
    end
    local result, err = client.call(target.room_id, "fetch",
      { item = row.key, count = count, to = target.output })
    if not result then
      say(tostring(err), "error")
      return false
    end
    if result.moved < count then
      say(string.format("Got %d of %d %s (that is all there is).", result.moved, count,
        row.label), "error")
    else
      say(string.format("Got %d %s to %s.", result.moved, row.label, target.name), "ok")
    end
    return result.moved > 0
  end

  --- Deliver to the next terminal.
  function app.next_target()
    if #app.targets > 0 then
      app.target = app.target % #app.targets + 1
      say("Delivering to " .. app.targets[app.target].name .. ".")
    end
  end

  return app
end

------------------------------------------------------------------------------
-- Screen
------------------------------------------------------------------------------

--- Draw the app.
-- @tparam table app
function storage_app.draw(app)
  local width, height = term.getSize()
  local rows = app.rows()
  app.selected = math.max(1, math.min(app.selected, #rows))
  local list_height = math.max(1, height - 3)
  if app.selected <= app.scroll then
    app.scroll = app.selected - 1
  elseif app.selected > app.scroll + list_height then
    app.scroll = app.selected - list_height
  end
  local target = app.targets[app.target]
  ui.line(1, ui.columns("Storage", target and ("to " .. target.name) or "no terminal", width),
    "title", "bar")
  ui.line(2, "Find: " .. app.query .. "_")
  for line = 1, list_height do
    local row = rows[app.scroll + line]
    local y = line + 2
    if not row then
      ui.line(y, (line == 1 and #rows == 0) and "  nothing found" or "", "dim")
    else
      local is_selected = app.scroll + line == app.selected
      -- The marker shows the choice without colour too (basic computers).
      local text = ui.columns((is_selected and "> " or "  ") .. row.label, row.count, width)
      if is_selected then
        ui.line(y, text, "selected_text", "selected")
      else
        ui.line(y, text)
      end
    end
  end
  ui.line(height, app.message or "Enter get  Tab terminal  Ctrl+T close", app.message_role)
end

-- Ask how many on the last line.
local function ask_amount(row)
  local _, height = term.getSize()
  local default = math.min(64, row.count)
  ui.line(height, "")
  term.setCursorPos(1, height)
  term.setTextColour(ui.colour("text"))
  term.write("How many " .. row.label .. " (" .. default .. ")? ")
  local ok, answer = pcall(read)
  if not ok then
    return nil -- Ctrl+T: never mind
  end
  if answer == "" then
    return default
  end
  local count = tonumber(answer)
  return count and count >= 1 and math.floor(count) or nil
end

local function handle_key(app, key)
  local _, height = term.getSize()
  local page = math.max(1, height - 3)
  local rows = app.rows()
  if key == keys.up then
    app.selected = app.selected - 1
  elseif key == keys.down then
    app.selected = app.selected + 1
  elseif key == keys.pageUp then
    app.selected = app.selected - page
  elseif key == keys.pageDown then
    app.selected = app.selected + page
  elseif key == keys.backspace then
    app.query = app.query:sub(1, -2)
    app.selected = 1
  elseif key == keys.tab then
    app.next_target()
  elseif key == keys.enter and rows[app.selected] then
    local row = rows[app.selected]
    local count = ask_amount(row)
    if count then
      app.fetch(row, count)
    end
  end
end

--- Run the app until Ctrl+T.
-- @tparam[opt] table options As storage_app.new.
function storage_app.run(options)
  local app = storage_app.new(options or {})
  term.setBackgroundColour(ui.colour("background"))
  term.clear()
  ui.line(1, "Storage: loading...", "title", "bar")
  app.load()
  local renew = os.startTimer(storage_app.RENEW_SECONDS)
  while true do
    storage_app.draw(app)
    local event, a, b, c = os.pullEventRaw()
    if event == "terminate" then
      break
    elseif event == "char" then
      app.query = app.query .. a
      app.selected = 1
    elseif event == "paste" then
      app.query = app.query .. a
      app.selected = 1
    elseif event == "key" then
      handle_key(app, a)
    elseif event == "mouse_click" and c >= 3 then
      app.selected = app.scroll + c - 2
    elseif event == "mouse_scroll" then
      app.selected = app.selected + a
    elseif event == "rednet_message" and c == storage.PROTOCOL then
      local changed = wire.parse(b, "event", storage.CHANGED_SCHEMA)
      if changed then
        app.changed(changed.data.room, changed.data.items)
      end
    elseif event == "timer" and a == renew then
      for _, room in pairs(app.rooms) do
        (options and options.client or storage).call(room.id, "subscribe")
      end
      renew = os.startTimer(storage_app.RENEW_SECONDS)
    end
  end
  term.setBackgroundColour(colours.black)
  term.setTextColour(colours.white)
  term.clear()
  term.setCursorPos(1, 1)
end

return storage_app

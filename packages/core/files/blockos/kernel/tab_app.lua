--- Full-screen tools with tabs (dsa, the logistics tool): one shared loop, so every
-- tool has the same keys.
--
--   1-9 / Tab  switch tab     Up/Down/PgUp/PgDn, mouse  choose a row
--   r          refresh        q                         quit
--   Delete     the tab's "d" action; other letters run the tab's actions
--   ?          every key of the tab (the footer shows "? More" when they do not fit)
--   Enter      the tab's "enter" action (also a click on the selected row)
--   /          search (tabs with searchable = true): type to filter the list, every word
--              must match; Enter keeps the filter, Backspace on an empty search ends it
--
-- A tab is { title, load() -> rows | nil, err, describe(row) -> text, role?(row),
-- hints = { { key, label }... }, keys = { [char] = function(row, app) }, rowless? = {
-- [char] = true } }. An action runs with the selected row; actions listed in rowless
-- also run on an empty list (e.g. "add"). The list is loaded again after each action.
-- `after_row(row, y, free_x, width, is_selected)` may draw in the free space at the end of
-- a visible row, from column free_x (e.g. ui.row_meter). A tab with `searchable = true`
-- gets the search bar; `search_text(row)` says what a row is found by (default: its
-- describe text).
-- @module tab_app

local ui = import("ui")

local tab_app = {}

-- Shown at the end of the footer when the tab's hints do not all fit.
local MORE_HINT = { "?", "More" }

-- Keys every tab has (listed on the keys screen).
local GLOBAL_HINTS = {
  { "Tab, 1-9", "Switch tab" },
  { "/", "Search (where the footer shows it)" },
  { "Delete", "Same as d" },
  { "r", "Refresh" },
  { "q", "Quit" },
}

--- Run a tool until q.
-- @tparam table spec { title = string | function, right? = string | function,
--   tabs = { tab... }, message? = text shown at the start, message_role?,
--   on_start? = function(app) before the first draw (e.g. to keep the app for actions) }
-- @treturn table The app ({ set_message, refresh, selected, tab }) after it ended.
function tab_app.run(spec)
  local app = { tab = 1, rows = {}, all_rows = {}, list = ui.new_list(), message = spec.message,
    message_role = spec.message_role or "dim", query = "", is_searching = false }
  local tabs = spec.tabs

  -- The rows the search lets through: every word of the query in the row's text.
  local function matches(tab, row, words)
    local text = (tab.search_text and tab.search_text(row) or tab.describe(row)):lower()
    for _, word in ipairs(words) do
      if not text:find(word, 1, true) then
        return false
      end
    end
    return true
  end

  local function apply_search()
    local tab = tabs[app.tab]
    local words = {}
    for word in app.query:lower():gmatch("%S+") do
      words[#words + 1] = word
    end
    if #words == 0 then
      app.rows = app.all_rows
    else
      app.rows = {}
      for _, row in ipairs(app.all_rows) do
        if matches(tab, row, words) then
          app.rows[#app.rows + 1] = row
        end
      end
    end
    if app.list.selected > #app.rows then
      app.list.selected = math.max(1, #app.rows)
    end
  end

  function app.set_message(text, role)
    app.message, app.message_role = text, role or "dim"
  end

  function app.refresh()
    local rows, err = tabs[app.tab].load()
    app.all_rows = rows or {}
    if not rows then
      app.set_message(err, "error")
    end
    apply_search()
  end

  function app.selected()
    return app.rows[app.list.selected]
  end

  local function value(field)
    if type(field) == "function" then
      return field()
    end
    return field
  end

  -- Inside a desktop window the title bar already names the tool: no header of our own,
  -- so the tabs move up and the list gets the row.
  local has_desktop, desktop = pcall(import, "desktop")
  local has_header = not (has_desktop and desktop.owns and desktop.owns(term.current()))
  local tabs_y = has_header and 2 or 1

  -- The search bar takes the row under the tabs while it is open or filtering.
  local function has_bar()
    return app.is_searching or app.query ~= ""
  end

  local function list_rows()
    local _, height = ui.size()
    return tabs_y + 1 + (has_bar() and 1 or 0), height - 2
  end

  local function draw()
    local _, height = ui.size()
    ui.clear()
    if has_header then
      ui.header(1, tostring(value(spec.title)), value(spec.right))
    end
    local titles = {}
    for index, tab in ipairs(tabs) do
      titles[index] = tab.title
    end
    ui.tabs(tabs_y, titles, app.tab)
    local tab = tabs[app.tab]
    local lines, roles = {}, {}
    for index, row in ipairs(app.rows) do
      lines[index] = tab.describe(row)
      roles[index] = tab.role and tab.role(row) or nil
    end
    local top, bottom = list_rows()
    if has_bar() then
      -- "_" marks typing; the count says how much the filter left (not colour alone).
      local cursor = app.is_searching and "_" or ""
      ui.line(tabs_y + 1, string.format("Search: %s%s  (%d of %d)", app.query, cursor,
        #app.rows, #app.all_rows), app.is_searching and "text" or "dim")
    end
    ui.draw_list(app.list, lines, top, bottom, roles)
    if #app.rows == 0 and app.query ~= "" then
      ui.line(top, "  Nothing matches \"" .. app.query .. "\".", "dim")
    end
    -- A tab may draw more in the free space at the end of each visible row (e.g. a meter).
    if tab.after_row then
      local width = ui.size()
      for y = top, bottom do
        local index = app.list.scroll + (y - top) + 1
        local row = app.rows[index]
        if row then
          local free_x = 3 + #lines[index] + 1 -- rows start at column 3, after the pointer
          tab.after_row(row, y, free_x, width, index == app.list.selected)
        end
      end
    end
    if app.message then
      ui.line(height - 1, app.message, app.message_role)
    end
    -- Quit first: hints that do not fit on a small screen are dropped from the end.
    if app.is_searching then
      ui.footer({ { "type", "Filter" }, { "Enter", "Done" }, { "Bksp", "Erase" } })
      return
    end
    local hints = { { "q", "Quit" } }
    if tab.searchable then
      hints[#hints + 1] = { "/", app.query ~= "" and "Search (Bksp clears)" or "Search" }
    end
    for _, hint in ipairs(tab.hints or {}) do
      hints[#hints + 1] = hint
    end
    hints[#hints + 1] = { "r", "Refresh" }
    ui.footer(hints, nil, MORE_HINT)
  end

  -- Every key of the current tab, for when the footer cannot show them all. A key
  -- pressed here is handled as if pressed on the tab (so "?" then "d" deletes).
  local function show_keys()
    local tab = tabs[app.tab]
    ui.clear()
    ui.header(1, "Keys: " .. tab.title)
    local lines = {}
    for _, hint in ipairs(tab.hints or {}) do
      lines[#lines + 1] = hint
    end
    for _, hint in ipairs(GLOBAL_HINTS) do
      lines[#lines + 1] = hint
    end
    local _, height = ui.size()
    for index, hint in ipairs(lines) do
      local y = index + 2
      if y < height then
        ui.text_at(2, y, ui.pad(hint[1], 8), "key")
        ui.text_at(10, y, hint[2], "text")
      end
    end
    ui.footer({ { "any key", "Back" } })
    while true do
      local event, pressed = import("events").pull()
      if event == "char" then
        return pressed
      elseif event == "key" or event == "mouse_click" then
        return nil
      end
    end
  end

  local function switch(index)
    if tabs[index] and index ~= app.tab then
      app.tab = index
      app.list = ui.new_list()
      app.query, app.is_searching = "", false
      app.set_message(nil)
      app.refresh()
    end
  end

  local function act(char)
    local tab = tabs[app.tab]
    local action = (tab.keys or {})[char]
    local row = app.selected()
    if action and (row or (tab.rowless or {})[char]) then
      action(row, app)
      app.refresh()
    end
  end

  if spec.on_start then
    spec.on_start(app)
  end
  app.refresh()
  local events = import("events")
  -- Typing into the search bar: letters filter, Enter or a tab switch ends typing.
  local function search_event(event, a)
    local top, bottom = list_rows()
    if event == "char" or event == "paste" then
      app.query = app.query .. a
    elseif event == "key" and a == keys.backspace then
      if app.query == "" then
        app.is_searching = false
      else
        app.query = app.query:sub(1, -2)
      end
    elseif event == "key" and (a == keys.enter or a == keys.numPadEnter) then
      app.is_searching = false
    elseif event == "key" and a == keys.tab then
      app.is_searching = false
      switch(app.tab % #tabs + 1)
      return
    elseif event == "key" then
      ui.list_key(app.list, a, #app.rows, bottom - top + 1)
      return
    else
      return
    end
    app.list = ui.new_list()
    apply_search()
  end

  while true do
    draw()
    local event, a, _, c = events.pull()
    if app.is_searching and (event == "char" or event == "paste" or event == "key") then
      search_event(event, a)
      event = nil
    elseif event == "char" and a == "/" and tabs[app.tab].searchable then
      app.is_searching = true
      event = nil
    elseif event == "key" and a == keys.backspace and app.query ~= "" then
      app.query = ""
      app.list = ui.new_list()
      apply_search()
      event = nil
    end
    if event == "char" and a == "?" then
      -- The key chosen on the keys screen counts as pressed here.
      a = show_keys()
      event = a and "char" or nil
    end
    if event == "char" then
      local number = tonumber(a)
      if number then
        switch(number)
      elseif a == "q" then
        break
      elseif a == "r" then
        app.set_message(nil)
        app.refresh()
      else
        act(a)
      end
    elseif event == "key" then
      local top, bottom = list_rows()
      if a == keys.tab then
        switch(app.tab % #tabs + 1)
      elseif a == keys.delete then
        act("d")
      elseif a == keys.enter or a == keys.numPadEnter then
        act("enter")
      else
        ui.list_key(app.list, a, #app.rows, bottom - top + 1)
      end
    elseif event == "mouse_click" and has_bar() and c == tabs_y + 1 then
      app.is_searching = tabs[app.tab].searchable == true -- a click on the bar types into it
    elseif event == "mouse_click" then
      local top, bottom = list_rows()
      local index = app.list.scroll + (c - top) + 1
      if c >= top and c <= bottom and app.rows[index] then
        -- A click selects; a click on the selected row opens it, like Enter.
        if app.list.selected == index then
          act("enter")
        else
          app.list.selected = index
        end
      end
    end
  end
  ui.clear()
  return app
end

return tab_app

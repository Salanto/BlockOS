--- Menus of the desktop: popup menus (right-click, the tray) and the Start menu, whose
-- list of apps narrows down as you type. Up/Down choose, Enter opens, a click on an
-- item opens it, a click elsewhere closes the menu.
--
-- An item is { label, action?, detail?, is_header?, is_separator?, is_disabled? };
-- only items with an action can be chosen.
-- @module menus

local ui = import("ui")

local menus = {}

local MIN_WIDTH = 12
local START_WIDTH = 28

local function is_choosable(item)
  return item and item.action ~= nil and not item.is_disabled and not item.is_separator
    and not item.is_header
end

local function first_choosable(items, from, step)
  local index = from
  while items[index] do
    if is_choosable(items[index]) then
      return index
    end
    index = index + step
  end
  return nil
end

local function list_height(menu)
  return menu.h - #menu.header
end

-- Keep the chosen item on screen.
local function scroll_to_selected(menu)
  local rows = list_height(menu)
  if not menu.selected then
    menu.scroll = 0
    return
  end
  if menu.selected <= menu.scroll then
    menu.scroll = menu.selected - 1
  elseif menu.selected > menu.scroll + rows then
    menu.scroll = menu.selected - rows
  end
end

local function place(menu, x, y, area_w, area_h)
  menu.h = math.min(#menu.header + #menu.items, area_h)
  menu.w = math.min(menu.w, area_w)
  menu.x = math.max(1, math.min(x, area_w - menu.w + 1))
  menu.y = math.max(1, math.min(y, area_h - menu.h + 1))
end

--- A popup menu at a point (moved so it fits the area).
-- @tparam {table...} items
-- @tparam number x
-- @tparam number y
-- @tparam number area_w
-- @tparam number area_h
-- @treturn table menu
function menus.popup(items, x, y, area_w, area_h)
  local width = MIN_WIDTH
  for _, item in ipairs(items) do
    local shortcut = item.shortcut and (#item.shortcut + 2) or 0
    width = math.max(width, #(item.label or "") + 3 + shortcut)
  end
  local menu = { items = items, header = {}, w = width, scroll = 0 }
  place(menu, x, y, area_w, area_h)
  menu.selected = first_choosable(items, 1, 1)
  return menu
end

local function matches(app, query)
  local wanted = query:lower()
  return (app.title or ""):lower():find(wanted, 1, true) ~= nil
    or (app.description or ""):lower():find(wanted, 1, true) ~= nil
end

--- The Start menu's list: apps grouped by category, or only those matching the search;
-- then the footer (Get apps, Log out...).
-- @tparam {table...} apps From app_catalog.installed_apps, each with an action.
-- @tparam string query What was typed.
-- @tparam {table...} footer Items for the bottom.
-- @treturn {table...} items
function menus.start_items(apps, query, footer)
  local items = {}
  local category = nil
  for _, app in ipairs(apps) do
    if query == "" or matches(app, query) then
      if query == "" and app.category ~= category then
        category = app.category
        items[#items + 1] = { label = category, is_header = true }
      end
      items[#items + 1] = { label = app.title, detail = app.description, action = app.action,
        app = app }
    end
  end
  if #items == 0 then
    items[#items + 1] = { label = "Nothing matches", is_disabled = true }
  end
  items[#items + 1] = { is_separator = true }
  for _, item in ipairs(footer) do
    items[#items + 1] = item
  end
  return items
end

--- The Start menu, above the taskbar's Start button.
-- @tparam {table...} apps
-- @tparam {table...} footer
-- @tparam string user Shown at the top.
-- @tparam number area_w
-- @tparam number area_h
-- @treturn table menu
function menus.start(apps, footer, user, area_w, area_h)
  local menu = { is_start = true, apps = apps, footer = footer, query = "", user = user,
    w = START_WIDTH, scroll = 0, area_w = area_w, area_h = area_h }
  menus.set_query(menu, "")
  return menu
end

--- Narrow the Start menu down to what matches.
-- @tparam table menu
-- @tparam string query
function menus.set_query(menu, query)
  menu.query = query
  menu.header = { { text = " " .. menu.user, role = "title" },
    { text = " Search: " .. query .. "_", role = "panel_text" } }
  menu.items = menus.start_items(menu.apps, query, menu.footer)
  menu.h = math.min(#menu.header + #menu.items, menu.area_h)
  place(menu, 1, menu.area_h - menu.h + 1, menu.area_w, menu.area_h)
  menu.selected = first_choosable(menu.items, 1, 1)
  menu.scroll = 0
  scroll_to_selected(menu)
end

--- Draw a menu on the current terminal.
-- @tparam table menu
-- One item's line: a pointer marks the selected one (not colour alone), a shortcut sits
-- at the right end.
local function item_text(item, is_selected, width)
  local mark = is_selected and (ui.GLYPHS.pointer .. " ") or "  "
  if item.is_header then
    mark = " "
  end
  local shortcut = item.shortcut and (item.shortcut .. " ") or ""
  local label = ui.fit(mark .. item.label, width - #shortcut)
  return ui.pad(label, width - #shortcut) .. shortcut
end

function menus.draw(menu)
  for row, line in ipairs(menu.header) do
    ui.text_at(menu.x, menu.y + row - 1, ui.pad(ui.fit(line.text, menu.w), menu.w),
      line.role, "panel")
  end
  local top = menu.y + #menu.header
  for row = 1, list_height(menu) do
    local index = menu.scroll + row
    local item = menu.items[index]
    local y = top + row - 1
    local text, role, background = string.rep(" ", menu.w), "menu_text", "menu"
    if item and item.is_separator then
      text = string.rep(ui.GLYPHS.rule, menu.w)
      role = "menu_dim"
    elseif item then
      local is_selected = index == menu.selected
      text = item_text(item, is_selected, menu.w)
      if item.is_header or item.is_disabled then
        role = "menu_dim"
      end
      if is_selected then
        role, background = "menu_selected_text", "menu_selected"
      end
    end
    ui.text_at(menu.x, y, text, role, background)
  end
end

--- Is a point inside the menu?
-- @tparam table menu
-- @tparam number x
-- @tparam number y
-- @treturn boolean
function menus.contains(menu, x, y)
  return x >= menu.x and x < menu.x + menu.w and y >= menu.y and y < menu.y + menu.h
end

--- The item at a point, if it can be chosen.
-- @tparam table menu
-- @tparam number x
-- @tparam number y
-- @treturn table|nil
function menus.item_at(menu, x, y)
  if not menus.contains(menu, x, y) then
    return nil
  end
  local index = menu.scroll + (y - menu.y - #menu.header) + 1
  local item = menu.items[index]
  if y >= menu.y + #menu.header and is_choosable(item) then
    menu.selected = index
    return item
  end
  return nil
end

--- A key pressed while the menu is open.
-- @tparam table menu
-- @tparam number key
-- @treturn[1] table The item chosen (Enter).
-- @treturn[2] string "close"
-- @treturn[3] nil Nothing to do (the selection may have moved).
function menus.key(menu, key)
  if key == keys.up or key == keys.down then
    local step = key == keys.up and -1 or 1
    local from = (menu.selected or 0) + step
    menu.selected = first_choosable(menu.items, from, step) or menu.selected
    scroll_to_selected(menu)
  elseif key == keys.enter or key == keys.numPadEnter then
    return menu.items[menu.selected or 0]
  elseif key == keys.backspace then
    if menu.is_start and #menu.query > 0 then
      menus.set_query(menu, menu.query:sub(1, -2))
    else
      return "close"
    end
  elseif key == keys.tab then
    return "close"
  end
  return nil
end

--- A character typed while the menu is open (the Start menu searches).
-- @tparam table menu
-- @tparam string char
function menus.char(menu, char)
  if menu.is_start then
    menus.set_query(menu, menu.query .. char)
  end
end

return menus

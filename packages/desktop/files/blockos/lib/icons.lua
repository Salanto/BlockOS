--- Desktop icons: the pinned apps, in columns from the top-left. A click selects one,
-- a double-click (or Enter) opens it, a right-click gives its menu.
-- @module icons

local ui = import("ui")

local icons = {}

icons.CELL_WIDTH = 10
icons.CELL_HEIGHT = 3

--- Where each icon goes.
-- @tparam {table...} apps The pinned apps ({ title }).
-- @tparam number area_w
-- @tparam number area_h
-- @treturn {table...} { x, y, app }
function icons.layout(apps, area_w, area_h)
  local items = {}
  local rows = math.max(1, math.floor((area_h - 1) / icons.CELL_HEIGHT))
  for index, app in ipairs(apps) do
    local column = math.floor((index - 1) / rows)
    local row = (index - 1) % rows
    local x = 1 + column * icons.CELL_WIDTH
    if x + icons.CELL_WIDTH - 1 > area_w then
      break
    end
    items[#items + 1] = { x = x, y = 2 + row * icons.CELL_HEIGHT, app = app }
  end
  return items
end

--- Draw the icons on the current terminal.
-- @tparam {table...} items
-- @tparam[opt] number selected Index of the selected icon.
function icons.draw(items, selected)
  for index, item in ipairs(items) do
    local letter = (item.app.title or "?"):sub(1, 1):upper()
    ui.text_at(item.x + 3, item.y, " " .. letter .. " ", "icon_text", "icon")
    local label = ui.fit(item.app.title or "?", icons.CELL_WIDTH - 1)
    local pad = math.floor((icons.CELL_WIDTH - 1 - #label) / 2)
    local role, background = "desktop_text", "desktop"
    if index == selected then
      role, background = "menu_selected_text", "menu_selected"
    end
    ui.text_at(item.x + pad, item.y + 1, label, role, background)
  end
end

--- The icon at a point.
-- @tparam {table...} items
-- @tparam number x
-- @tparam number y
-- @treturn number|nil Its index.
function icons.index_at(items, x, y)
  for index, item in ipairs(items) do
    if x >= item.x and x < item.x + icons.CELL_WIDTH - 1 and y >= item.y and y <= item.y + 1 then
      return index
    end
  end
  return nil
end

return icons

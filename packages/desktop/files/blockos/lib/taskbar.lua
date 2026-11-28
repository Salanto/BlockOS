--- The taskbar on the bottom row: the Start button, a button for every open window
-- (oldest first) and the tray with the notice count and the clock.
-- @module taskbar

local ui = import("ui")

local taskbar = {}

taskbar.START_LABEL = " Start "
local MAX_BUTTON_WIDTH = 12

--- The clock text.
-- @tparam[opt] string kind "game" (Minecraft time) or "real" (the server's clock)
-- @treturn string e.g. "14:05"
function taskbar.clock_text(kind)
  local time = kind == "real" and os.time("local") or os.time()
  return textutils.formatTime(time, true)
end

--- Where everything goes.
-- @tparam number width
-- @tparam {table...} windows Open windows, oldest first ({ title }).
-- @tparam table tray { notices = number, clock = string }
-- @treturn {table...} { x, text, target } with target "start", a window, "more" (windows
--   that did not fit), "notices" or "clock".
function taskbar.layout(width, windows, tray)
  local items = { { x = 1, text = taskbar.START_LABEL, target = "start" } }
  local right = {}
  local clock = " " .. tray.clock .. " "
  local right_x = width - #clock + 1
  right[#right + 1] = { x = right_x, text = clock, target = "clock" }
  if tray.notices > 0 then
    local mark = " !" .. tray.notices .. " "
    right_x = right_x - #mark
    right[#right + 1] = { x = right_x, text = mark, target = "notices" }
  end
  local x = #taskbar.START_LABEL + 2
  local limit = right_x - 2
  for index, win in ipairs(windows) do
    local text = " " .. ui.fit(win.title or "?", MAX_BUTTON_WIDTH) .. " "
    local left = #windows - index
    local reserve = left > 0 and (#tostring(left) + 2) or 0
    if x + #text - 1 > limit - reserve then
      items[#items + 1] = { x = x, text = "+" .. (#windows - index + 1), target = "more" }
      break
    end
    items[#items + 1] = { x = x, text = text, target = win }
    x = x + #text + 1
  end
  for _, item in ipairs(right) do
    items[#items + 1] = item
  end
  return items
end

--- Draw the taskbar on row y of the current terminal.
-- @tparam {table...} items From taskbar.layout.
-- @tparam number y
-- @tparam number width
-- @tparam table|nil focused The window in front.
-- @tparam boolean has_problems Notices include problems (shown as a warning).
-- @tparam boolean is_start_open
function taskbar.draw(items, y, width, focused, has_problems, is_start_open)
  ui.fill(1, y, width, 1, "taskbar")
  for _, item in ipairs(items) do
    local role, background = "taskbar_text", "taskbar"
    if item.target == "start" then
      role, background = "window_title_text", "window_title"
      if is_start_open then
        role, background = "selected_text", "selected"
      end
    elseif item.target == "notices" then
      role = has_problems and "warn" or "taskbar_text"
    elseif type(item.target) == "table" then
      if item.target == focused then
        role, background = "menu_text", "menu"
      elseif item.target.is_minimised then
        role = "menu_dim"
      end
    end
    ui.text_at(item.x, y, item.text, role, background)
  end
end

--- The item at column x.
-- @tparam {table...} items
-- @tparam number x
-- @treturn table|nil
function taskbar.item_at(items, x)
  for _, item in ipairs(items) do
    if x >= item.x and x < item.x + #item.text then
      return item
    end
  end
  return nil
end

return taskbar

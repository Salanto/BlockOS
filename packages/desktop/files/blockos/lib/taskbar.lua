--- The taskbar on the bottom row: the Start button, a button for every open window
-- (oldest first) and the tray: problems (!N), messages (*N) and the clock.
--
-- States never rely on colour alone: a minimised window's button starts with "_", the
-- window in front is drawn inverted, problems and messages have their own mark.
-- @module taskbar

local ui = import("ui")

local taskbar = {}

taskbar.START_LABEL = " Start "
taskbar.MINIMISED_MARK = "_"
local MAX_BUTTON_WIDTH = 12
-- Minecraft's day: the sun is up from 6:00 to 18:00.
local DAY_START, DAY_END = 6, 18

--- The clock text; Minecraft time gets a sun or a moon so it is not taken for real time.
-- @tparam[opt] string kind "game" (Minecraft time) or "real" (the server's clock)
-- @treturn string e.g. "14:05"
function taskbar.clock_text(kind)
  if kind == "real" then
    return textutils.formatTime(os.time("local"), true)
  end
  local time = os.time()
  local mark = (time >= DAY_START and time < DAY_END) and "\15" or "\7"
  return mark .. " " .. textutils.formatTime(time, true)
end

--- A window's button label.
-- @tparam table win { title, is_minimised }
-- @treturn string
function taskbar.button_label(win)
  local mark = win.is_minimised and taskbar.MINIMISED_MARK or ""
  return " " .. ui.fit(mark .. (win.title or "?"), MAX_BUTTON_WIDTH) .. " "
end

--- Where everything goes.
-- @tparam number width
-- @tparam {table...} windows Open windows, oldest first ({ title, is_minimised }).
-- @tparam table tray { problems = number, messages = number, clock = string }
-- @treturn {table...} { x, text, target } with target "start", a window, "more" (windows
--   that did not fit), "notices" or "clock".
function taskbar.layout(width, windows, tray)
  local items = { { x = 1, text = taskbar.START_LABEL, target = "start" } }
  local right = {}
  local clock = " " .. tray.clock .. " "
  local right_x = width - #clock + 1
  right[#right + 1] = { x = right_x, text = clock, target = "clock" }
  local marks = {}
  if (tray.problems or 0) > 0 then
    marks[#marks + 1] = "!" .. tray.problems
  end
  if (tray.messages or 0) > 0 then
    marks[#marks + 1] = "*" .. tray.messages
  end
  if #marks > 0 then
    local text = " " .. table.concat(marks, " ") .. " "
    right_x = right_x - #text
    right[#right + 1] = { x = right_x, text = text, target = "notices",
      is_problem = (tray.problems or 0) > 0 }
  end
  local x = #taskbar.START_LABEL + 2
  local limit = right_x - 2
  for index, win in ipairs(windows) do
    local text = taskbar.button_label(win)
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
-- @tparam boolean is_start_open
function taskbar.draw(items, y, width, focused, is_start_open)
  ui.fill(1, y, width, 1, "taskbar")
  for _, item in ipairs(items) do
    local role, background = "taskbar_text", "taskbar"
    if item.target == "start" then
      role, background = "start_text", "start"
      if is_start_open then
        role, background = "menu_selected_text", "menu_selected"
      end
    elseif item.target == "notices" and item.is_problem then
      role = "taskbar_alert"
    elseif type(item.target) == "table" and item.target == focused then
      role, background = "menu_text", "menu"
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

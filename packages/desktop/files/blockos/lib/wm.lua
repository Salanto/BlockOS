--- The desktop's window manager: where windows are, which is in front, and what a
-- click on the screen hits. Only geometry and order live here (no drawing, no
-- programs), so it is easy to test.
--
-- A window is a table with at least { title, x, y, w, h }: x and y are its top-left
-- corner (the title bar), w and h its size including the title bar. The desktop area is
-- the screen without the taskbar row.
-- @module wm

local wm = {}

wm.MIN_WIDTH = 16
wm.MIN_HEIGHT = 4
--- The buttons at the right end of a title bar, from the left.
wm.BUTTONS = { "minimise", "maximise", "close" }
wm.BUTTON_WIDTH = 3
--- Columns between maximise and close, so a slip does not close the window.
wm.CLOSE_GAP = 1

--- A new window manager for a desktop area.
-- @tparam number width
-- @tparam number height The desktop area's height (screen height minus the taskbar).
-- @tparam[opt] boolean is_maximised_default New windows fill the area (small screens and
--   devices without a mouse).
-- @treturn table state { width, height, stack (back to front), order (oldest first) }
function wm.new(width, height, is_maximised_default)
  return { width = width, height = height, stack = {}, order = {}, cascade = 0,
    is_maximised_default = is_maximised_default == true }
end

local function index_of(list, item)
  for index, value in ipairs(list) do
    if value == item then
      return index
    end
  end
  return nil
end

local function clamp(value, low, high)
  if high < low then
    return low
  end
  return math.max(low, math.min(high, value))
end

-- Keep a window inside the area: its title bar always reachable.
local function fit(state, win)
  win.w = clamp(win.w, math.min(wm.MIN_WIDTH, state.width), state.width)
  win.h = clamp(win.h, math.min(wm.MIN_HEIGHT, state.height), state.height)
  win.x = clamp(win.x, 1, state.width - win.w + 1)
  win.y = clamp(win.y, 1, state.height - win.h + 1)
end

local function fill_area(state, win)
  win.x, win.y, win.w, win.h = 1, 1, state.width, state.height
end

--- Add a window in front, with a cascaded default size (or maximised).
-- @tparam table state
-- @tparam table win
-- @treturn table win
function wm.add(state, win)
  local w = math.max(math.floor(state.width * 0.8), math.min(wm.MIN_WIDTH, state.width))
  local h = math.max(math.floor(state.height * 0.75), math.min(wm.MIN_HEIGHT, state.height))
  local step = state.cascade % 4
  state.cascade = state.cascade + 1
  -- Three columns per step keep the title of the window behind readable.
  win.x, win.y, win.w, win.h = 2 + step * 3, 1 + step, w, h
  fit(state, win)
  win.restore = { x = win.x, y = win.y, w = win.w, h = win.h }
  win.is_maximised = false
  win.is_minimised = false
  if state.is_maximised_default then
    win.is_maximised = true
    fill_area(state, win)
  end
  state.stack[#state.stack + 1] = win
  state.order[#state.order + 1] = win
  return win
end

--- Take a window away.
-- @tparam table state
-- @tparam table win
function wm.remove(state, win)
  local at = index_of(state.stack, win)
  if at then
    table.remove(state.stack, at)
  end
  at = index_of(state.order, win)
  if at then
    table.remove(state.order, at)
  end
end

--- The window in front that is not minimised (it gets the keyboard), if any.
-- @tparam table state
-- @treturn table|nil
function wm.focused(state)
  for index = #state.stack, 1, -1 do
    local win = state.stack[index]
    if not win.is_minimised then
      return win
    end
  end
  return nil
end

--- Bring a window to the front (and back from the taskbar if it was minimised).
-- @tparam table state
-- @tparam table win
function wm.raise(state, win)
  local at = index_of(state.stack, win)
  if not at then
    return
  end
  table.remove(state.stack, at)
  state.stack[#state.stack + 1] = win
  win.is_minimised = false
end

--- Put a window away on the taskbar.
-- @tparam table state
-- @tparam table win
function wm.minimise(state, win)
  win.is_minimised = true
  local at = index_of(state.stack, win)
  if at then
    -- To the back, so the next window comes forward.
    table.remove(state.stack, at)
    table.insert(state.stack, 1, win)
  end
end

--- Fill the area, or go back to the size before.
-- @tparam table state
-- @tparam table win
function wm.toggle_maximise(state, win)
  if win.is_maximised then
    win.is_maximised = false
    win.x, win.y, win.w, win.h = win.restore.x, win.restore.y, win.restore.w, win.restore.h
    fit(state, win)
  else
    win.restore = { x = win.x, y = win.y, w = win.w, h = win.h }
    win.is_maximised = true
    fill_area(state, win)
  end
end

--- Move a window (its title bar stays on screen).
-- @tparam table state
-- @tparam table win
-- @tparam number x
-- @tparam number y
function wm.move(state, win, x, y)
  if win.is_maximised then
    return
  end
  win.x, win.y = x, y
  fit(state, win)
  win.restore = { x = win.x, y = win.y, w = win.w, h = win.h }
end

--- Resize a window from its bottom-right corner.
-- @tparam table state
-- @tparam table win
-- @tparam number w
-- @tparam number h
function wm.resize(state, win, w, h)
  if win.is_maximised then
    return
  end
  win.w = clamp(w, math.min(wm.MIN_WIDTH, state.width), state.width - win.x + 1)
  win.h = clamp(h, math.min(wm.MIN_HEIGHT, state.height), state.height - win.y + 1)
  win.restore = { x = win.x, y = win.y, w = win.w, h = win.h }
end

--- The screen got another size: maximised windows follow, others are kept inside.
-- @tparam table state
-- @tparam number width
-- @tparam number height
function wm.set_area(state, width, height)
  state.width, state.height = width, height
  for _, win in ipairs(state.stack) do
    if win.is_maximised then
      fill_area(state, win)
    else
      fit(state, win)
    end
  end
end

--- Where a title bar button is.
-- @tparam table win
-- @tparam string button "minimise", "maximise" or "close"
-- @treturn number x of its first column
function wm.button_x(win, button)
  local at = index_of(wm.BUTTONS, button)
  local x = win.x + win.w - (#wm.BUTTONS - at + 1) * wm.BUTTON_WIDTH
  if button ~= "close" then
    x = x - wm.CLOSE_GAP
  end
  return x
end

--- Columns the title bar buttons take.
-- @treturn number
function wm.buttons_width()
  return #wm.BUTTONS * wm.BUTTON_WIDTH + wm.CLOSE_GAP
end

--- Where the resize handle is: the corner of the window's shadow, just outside its
-- bottom-right cell (so it never covers the program's screen).
-- @tparam table win
-- @treturn number x
-- @treturn number y
function wm.resize_corner(win)
  return win.x + win.w, win.y + win.h
end

--- What is at a point of the desktop area: the front-most window there and the part hit.
-- @tparam table state
-- @tparam number x
-- @tparam number y
-- @treturn[1] table win
-- @treturn[1] string part: "title", "minimise", "maximise", "close", "resize" or "content"
-- @treturn[2] nil Nothing (the desktop itself).
function wm.hit(state, x, y)
  for index = #state.stack, 1, -1 do
    local win = state.stack[index]
    local corner_x, corner_y = wm.resize_corner(win)
    if not win.is_minimised and not win.is_maximised and x == corner_x and y == corner_y then
      return win, "resize"
    end
    local is_inside = not win.is_minimised and x >= win.x and x < win.x + win.w
      and y >= win.y and y < win.y + win.h
    if is_inside then
      if y == win.y then
        for _, button in ipairs(wm.BUTTONS) do
          local left = wm.button_x(win, button)
          if x >= left and x < left + wm.BUTTON_WIDTH then
            return win, button
          end
        end
        return win, "title"
      end
      return win, "content"
    end
  end
  return nil
end

--- The next window to switch to (Ctrl+Tab): the one behind the front window.
-- @tparam table state
-- @treturn table|nil
function wm.next_window(state)
  local count = #state.order
  if count == 0 then
    return nil
  end
  local current = wm.focused(state)
  local at = current and index_of(state.order, current) or 0
  return state.order[at % count + 1]
end

return wm

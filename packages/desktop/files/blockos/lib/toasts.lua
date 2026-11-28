--- Notification toasts: a notice that appears pops up above the tray (newest at the
-- bottom). Messages stay long enough to read (longer for longer text); problems stay
-- until dismissed. A click (or Ctrl+N, which also lists every notice) dismisses one.
-- @module toasts

local ui = import("ui")

local toasts = {}

toasts.SECONDS = 8
--- Extra seconds per 10 characters of text.
toasts.SECONDS_PER_10_CHARS = 1
toasts.MAX = 3
local MIN_WIDTH = 20
local HEIGHT = 2

--- @treturn table state
function toasts.new()
  return { items = {} }
end

--- How long a toast stays (problems: until dismissed).
-- @tparam string text
-- @tparam[opt] string level
-- @treturn number seconds
function toasts.duration(text, level)
  if level then
    return math.huge
  end
  return toasts.SECONDS + math.floor(#text / 10) * toasts.SECONDS_PER_10_CHARS
end

--- Show a toast.
-- @tparam table state
-- @tparam string text
-- @tparam number now os.clock()
-- @tparam[opt] string level "warn" or "error" for a problem
function toasts.push(state, text, now, level)
  table.insert(state.items, { text = text, level = level,
    until_time = now + toasts.duration(text, level) })
  while #state.items > toasts.MAX do
    table.remove(state.items, 1)
  end
end

--- Drop toasts whose time is up.
-- @tparam table state
-- @tparam number now
-- @treturn boolean Whether any were dropped.
function toasts.expire(state, now)
  local kept = {}
  for _, item in ipairs(state.items) do
    if item.until_time > now then
      kept[#kept + 1] = item
    end
  end
  local changed = #kept ~= #state.items
  state.items = kept
  return changed
end

--- Where each toast goes: stacked upwards from the row above `bottom`.
-- @tparam table state
-- @tparam number area_w
-- @tparam number bottom The last row they may use.
-- @treturn {table...} { x, y, w, item }
function toasts.layout(state, area_w, bottom)
  local boxes = {}
  local y = bottom
  for index = #state.items, 1, -1 do
    local item = state.items[index]
    local w = math.min(area_w, math.max(MIN_WIDTH, #item.text + 2))
    y = y - HEIGHT + 1
    if y < 1 then
      break
    end
    boxes[#boxes + 1] = { x = area_w - w + 1, y = y, w = w, item = item }
    y = y - 1
  end
  return boxes
end

--- Draw the toasts on the current terminal.
-- @tparam {table...} boxes From toasts.layout.
function toasts.draw(boxes)
  for _, box in ipairs(boxes) do
    local title = box.item.level and " ! Needs attention" or " Notice"
    -- The x shows a click closes it.
    ui.text_at(box.x, box.y, ui.pad(title, box.w - 2) .. "x ", "title", "panel")
    ui.text_at(box.x, box.y + 1, ui.pad(" " .. ui.fit(box.item.text, box.w - 2), box.w),
      "panel_text", "panel")
  end
end

--- Dismiss every toast (Ctrl+N: the notices list shows them all anyway).
-- @tparam table state
-- @treturn boolean Whether there were any.
function toasts.clear(state)
  local had_any = #state.items > 0
  state.items = {}
  return had_any
end

--- The toast at a point, removed (a click dismisses it).
-- @tparam table state
-- @tparam {table...} boxes
-- @tparam number x
-- @tparam number y
-- @treturn boolean Whether one was hit.
function toasts.dismiss_at(state, boxes, x, y)
  for _, box in ipairs(boxes) do
    if x >= box.x and x < box.x + box.w and y >= box.y and y < box.y + HEIGHT then
      for index, item in ipairs(state.items) do
        if item == box.item then
          table.remove(state.items, index)
          return true
        end
      end
    end
  end
  return false
end

return toasts

--- Notification toasts: a notice that appears slides in above the tray for a few
-- seconds (newest at the bottom). A click dismisses one.
-- @module toasts

local ui = import("ui")

local toasts = {}

toasts.SECONDS = 6
toasts.MAX = 3
local MIN_WIDTH = 20
local HEIGHT = 2

--- @treturn table state
function toasts.new()
  return { items = {} }
end

--- Show a toast.
-- @tparam table state
-- @tparam string text
-- @tparam number now os.clock()
-- @tparam[opt] string level "warn" or "error" for a problem
function toasts.push(state, text, now, level)
  table.insert(state.items, { text = text, level = level, until_time = now + toasts.SECONDS })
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
    local title = box.item.level and " Needs attention" or " Notice"
    ui.text_at(box.x, box.y, ui.pad(title, box.w), box.item.level and "warn" or "title", "panel")
    ui.text_at(box.x, box.y + 1, ui.pad(" " .. ui.fit(box.item.text, box.w - 2), box.w),
      "panel_text", "panel")
  end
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

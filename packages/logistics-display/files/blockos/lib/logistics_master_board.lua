--- The master board: the whole logistics network on one monitor (`logistics board
-- <monitor> master`). Four panels, side by side on a wide monitor and stacked on a narrow
-- one:
--   Nodes     every node: what it is (storage, combined, crafting), online, its item
--             types and how much of its rounds crafting uses
--   Levels    watched items, low ones first ("!" marks them, not only the colour)
--   CraftNet  open orders, then every unit kind with busy/slots across the network
--             (cells, station groups, the ME system's "@me")
--   Alerts    the hub's latest level alerts
-- Text only, so it works on every monitor, and it reads the same ops as the tools.
-- @module logistics_master_board

local ui = import("ui")

local logistics_master_board = {}

--- Below this many columns the panels are stacked.
logistics_master_board.WIDE = 50

local ORDER_ROLES = { held = "error", blocked = "warn" }

--- A board on a monitor.
-- @tparam table monitor A wrapped monitor (or any terminal).
-- @treturn table board { set_data(data), frame(), close() }
function logistics_master_board.new(monitor)
  local board = { data = {} }

  --- New data from the hub: { status, nodes, capabilities, orders, alerts } (the ops of
  -- the same names).
  function board.set_data(data)
    board.data = data
  end

  local function line(x, y, width, text, role)
    monitor.setCursorPos(x, y)
    ui.use(role or "text")
    monitor.write(ui.fit(text, width))
  end

  -- Each panel writes rows into a box { x, y, width, height } and returns nothing.
  local function panel_nodes(box)
    line(box.x, box.y, box.width, "Nodes", "title")
    local nodes = board.data.nodes or {}
    local loads = {}
    for _, row in ipairs((board.data.capabilities or {}).nodes or {}) do
      loads[row.name] = row.load
    end
    for index = 1, box.height - 1 do
      local node = nodes[index]
      if not node then
        if index == 1 then
          line(box.x, box.y + index, box.width, "No nodes yet.", "dim")
        end
        break
      end
      local load = node.load or loads[node.name]
      -- The load right after the kind, so a narrow panel still shows it.
      local text = string.format("%s %s %s%s, %d types", node.is_stale and "x" or "*",
        node.name, node.kind or "storage",
        load and string.format(" %d%%", math.floor(load * 100 + 0.5)) or "", node.items or 0)
      line(box.x, box.y + index, box.width, text, node.is_stale and "warn" or "text")
    end
  end

  local function panel_levels(box)
    line(box.x, box.y, box.width, "Levels", "title")
    local rows = (board.data.status or {}).rows or {}
    for index = 1, box.height - 1 do
      local row = rows[index]
      if not row then
        if index == 1 then
          line(box.x, box.y + index, box.width, "No watched items.", "dim")
        end
        break
      end
      local text = string.format("%s %s %d/%d", row.is_low and "!" or " ",
        row.label or row.item or "?", row.count or 0, row.limit or 0)
      line(box.x, box.y + index, box.width, text, row.is_low and "error" or "text")
    end
  end

  local function panel_craftnet(box)
    local caps = board.data.capabilities or {}
    line(box.x, box.y, box.width, string.format("CraftNet  %d can be made",
      caps.craftable or 0), "title")
    local rows = {}
    for _, order in ipairs(board.data.orders or {}) do
      if order.state ~= "done" and order.state ~= "cancelled" then
        rows[#rows + 1] = { text = string.format("#%d %s %d/%d %s", order.id,
          order.label or order.item, order.made or 0, order.count or 0,
          order.reason or order.state), role = ORDER_ROLES[order.state] or "text" }
      end
    end
    if #rows == 0 then
      rows[1] = { text = "No open orders.", role = "dim" }
    end
    local units = {}
    for unit in pairs(caps.totals or {}) do
      units[#units + 1] = unit
    end
    table.sort(units)
    for _, unit in ipairs(units) do
      local figures = caps.totals[unit]
      rows[#rows + 1] = { text = string.format("%s %d/%d busy", unit, figures.busy or 0,
        figures.slots or 0), role = (figures.busy or 0) > 0 and "ok" or "dim" }
    end
    for index = 1, math.min(#rows, box.height - 1) do
      line(box.x, box.y + index, box.width, rows[index].text, rows[index].role)
    end
  end

  local function panel_alerts(box)
    line(box.x, box.y, box.width, "Alerts", "title")
    local alerts = board.data.alerts or {}
    local shown = 0
    for index = #alerts, 1, -1 do
      if shown >= box.height - 1 then
        break
      end
      local alert = alerts[index]
      shown = shown + 1
      local text = string.format("%s %s %d", alert.is_low and "low" or "ok ",
        alert.label or alert.item or "?", alert.count or 0)
      line(box.x, box.y + shown, box.width, text, alert.is_low and "warn" or "dim")
    end
    if shown == 0 then
      line(box.x, box.y + 1, box.width, "Nothing to report.", "dim")
    end
  end

  -- The four boxes for this monitor size.
  local function layout(width, height)
    local top = 2
    local rows = height - top + 1
    if width >= logistics_master_board.WIDE then
      local half_w = math.floor(width / 2)
      local half_h = math.floor(rows / 2)
      return {
        { x = 1, y = top, width = half_w - 1, height = half_h },
        { x = half_w + 1, y = top, width = width - half_w, height = half_h },
        { x = 1, y = top + half_h, width = half_w - 1, height = rows - half_h },
        { x = half_w + 1, y = top + half_h, width = width - half_w, height = rows - half_h },
      }
    end
    local quarter = math.max(2, math.floor(rows / 4))
    local boxes = {}
    for index = 1, 4 do
      boxes[index] = { x = 1, y = top + (index - 1) * quarter, width = width,
        height = index == 4 and (rows - 3 * quarter) or quarter }
    end
    return boxes
  end

  --- Draw the board once.
  function board.frame()
    ui.draw_on(monitor, function()
      local width, height = monitor.getSize()
      ui.use("text")
      monitor.clear()
      local status = board.data.status or {}
      line(1, 1, width, string.format("%s  %d nodes", status.title or "Logistics",
        #(board.data.nodes or {})), "title")
      local boxes = layout(width, height)
      local panels = { panel_nodes, panel_levels, panel_craftnet, panel_alerts }
      for index, box in ipairs(boxes) do
        if box.height >= 2 then
          panels[index](box)
        end
      end
    end)
    return true
  end

  --- Nothing to put back (text only).
  function board.close()
  end

  return board
end

return logistics_master_board

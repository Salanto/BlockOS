--- The CraftNet board: orders and machines on a monitor (`logistics board <monitor>
-- craftnet`).
--
-- The top shows the open orders: what, how far, and why one waits. Below, every crafting
-- node's machine units as pictures (machine-icons, when installed), moving while busy,
-- grey while their node is offline, with "busy/slots" under each. On a colour monitor the
-- board repaints four colour slots for the pictures' steel, ember and brass shades.
-- @module logistics_craftnet_board

local ui = import("ui")
local pixels = import("pixels")

local logistics_craftnet_board = {}

--- Text cells per machine tile (a 3x2-cell picture with two lines of text under it).
logistics_craftnet_board.TILE_WIDTH = 10
logistics_craftnet_board.TILE_HEIGHT = 5

local STATE_ROLES = { held = "error", blocked = "warn", done = "dim", cancelled = "dim" }

-- machine_icons is optional: without it the tiles show text only.
local function icons_module()
  local found, icons = pcall(import, "machine_icons")
  return found and icons or nil
end

--- A board on a monitor.
-- @tparam table monitor A wrapped monitor (or any terminal).
-- @treturn table board { set_data(data), frame() }
function logistics_craftnet_board.new(monitor)
  local board = { tick = 0, data = { orders = {}, capabilities = { nodes = {} } } }
  local icons = icons_module()
  local sets = icons and icons.load_sets() or {}
  local repainted = icons and monitor.isColour() and icons.repaint(monitor) or false

  --- New data from the hub: { orders = (orders op), capabilities = (capabilities op) }.
  -- @tparam table data
  function board.set_data(data)
    board.data = data
  end

  -- Every unit as a tile: { node, unit, figures, online }.
  local function tiles()
    local list = {}
    local nodes = board.data.capabilities and board.data.capabilities.nodes or {}
    table.sort(nodes, function(a, b) return a.name < b.name end)
    for _, row in ipairs(nodes) do
      local names = {}
      for unit in pairs(row.units or {}) do
        names[#names + 1] = unit
      end
      table.sort(names)
      for _, unit in ipairs(names) do
        list[#list + 1] = { node = row.name, unit = unit, figures = row.units[unit],
          online = row.online }
      end
    end
    return list
  end

  local function draw_orders(width, rows)
    local orders = {}
    for _, order in ipairs(board.data.orders or {}) do
      if order.state ~= "done" and order.state ~= "cancelled" then
        orders[#orders + 1] = order
      end
    end
    ui.use("text")
    for index = 1, rows do
      local order = orders[index]
      monitor.setCursorPos(1, index + 1)
      if order then
        local what = order.refill and ("refill " .. order.count)
          or string.format("%d/%d", order.made or 0, order.count or 0)
        local text = string.format("#%d %s %s %s", order.id, order.label or order.item, what,
          order.reason or order.state)
        ui.use(STATE_ROLES[order.state] or "text")
        monitor.write(ui.fit(text, width))
      elseif index == 1 then
        ui.use("dim")
        monitor.write(ui.fit("No open orders.", width))
      end
    end
    return #orders
  end

  --- Draw the board once; busy machines move one frame each call.
  function board.frame()
    board.tick = board.tick + 1
    ui.draw_on(monitor, function()
      local width, height = monitor.getSize()
      local tile_w, tile_h = logistics_craftnet_board.TILE_WIDTH,
        logistics_craftnet_board.TILE_HEIGHT
      ui.use("text")
      monitor.clear()
      monitor.setCursorPos(1, 1)
      local caps = board.data.capabilities or {}
      ui.use("title")
      monitor.write(ui.fit(string.format("CraftNet  %d items can be made",
        caps.craftable or 0), width))
      local order_rows = math.max(1, math.min(6, math.floor((height - 1) / 3)))
      draw_orders(width, order_rows)
      local top = order_rows + 2
      local per_row = math.max(1, math.floor(width / tile_w))
      local list = tiles()
      local rows_fit = math.max(0, math.floor((height - top + 1) / tile_h))
      if rows_fit == 0 then
        return
      end
      local canvas = pixels.new(width, rows_fit * tile_h, colours.black)
      local palette_on = icons and icons.palette({ repainted = repainted })
      local palette_off = icons and icons.palette({ dim = true })
      for index, tile in ipairs(list) do
        local column = (index - 1) % per_row
        local row = math.floor((index - 1) / per_row)
        if row < rows_fit then
          local figures = tile.figures or {}
          if icons then
            local picture = icons.pick(sets, { kind = figures.kind, block = figures.block })
            if picture then
              local state = not tile.online and "offline"
                or ((figures.busy or 0) > 0 and "busy" or "idle")
              local rows_of = icons.frame(picture, "small", state, board.tick, index)
              icons.paint(canvas, column * tile_w * 2 + 6, row * tile_h * 3,
                rows_of, tile.online and palette_on or palette_off)
            end
          end
        end
      end
      pixels.draw(canvas, nil, 1, top)
      for index, tile in ipairs(list) do
        local column = (index - 1) % per_row
        local row = math.floor((index - 1) / per_row)
        if row < rows_fit then
          local figures = tile.figures or {}
          local x, y = column * tile_w + 1, top + row * tile_h + 2
          ui.use(tile.online and "text" or "dim")
          monitor.setCursorPos(x, y)
          monitor.write(ui.fit(tile.unit, tile_w - 1))
          monitor.setCursorPos(x, y + 1)
          ui.use((figures.busy or 0) > 0 and "ok" or "dim")
          monitor.write(ui.fit(string.format("%d/%d %s", figures.busy or 0, figures.slots or 0,
            tile.online and "" or "off"), tile_w - 1))
        end
      end
    end)
    return true
  end

  --- Put the monitor's colour slots back (when the board goes away).
  function board.close()
    if icons and repainted then
      icons.restore(monitor)
    end
  end

  return board
end

return logistics_craftnet_board

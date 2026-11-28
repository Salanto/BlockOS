--- Desktop icons: the pinned apps as little pictures (6x6 dots, 3 cells by 2 rows, see
-- pixels) with their name underneath, in columns from the top-left. A click selects one,
-- a double-click (or Enter) opens it, a right-click gives its menu.
--
-- An app picks its picture with `icon` in its manifest entry; otherwise its title, then
-- its category decide, and a plain window is the fallback.
-- @module icons

local ui = import("ui")
local pixels = import("pixels")

local icons = {}

icons.CELL_WIDTH = 10
icons.CELL_HEIGHT = 4

-- Letters of the pictures -> theme roles ("." is see-through).
local PALETTE = {
  k = "icon_ink", w = "icon_paper", b = "icon_accent", y = "icon_warm",
  g = "icon_green", c = "icon_wood", r = "icon_alert",
}

--- The pictures, 6x6 dots each. A cell (2x3 dots) can show only two colours, and the
-- wallpaper behind a "." counts as one: every cell of a picture uses at most two
-- (icons_spec checks this), or CC would draw it broken.
icons.SPRITES = {
  terminal = { "kkkkkk", "kgkkkk", "kkgkkk", "kgkkkk", "kkkggk", "kkkkkk" },
  apps = { "bb.gg.", "bb.gg.", "......", "yy.rr.", "yy.rr.", "......" },
  computer = { "wwwww.", "wbbbw.", "wwwww.", "..w...", ".www..", "......" },
  mail = { "wwwwww", "kwwwwk", "wkwwkw", "wwkkww", "wwwwww", "wwwwww" },
  storage = { "cccccc", "cccccc", "kkyykk", "ccyycc", "cccccc", "cccccc" },
  people = { "..bb..", "..bb..", "......", ".bbbb.", ".bbbb.", "......" },
  bell = { "..yy..", ".yyyy.", ".yyyy.", "yyyyyy", "..yy..", "......" },
  lock = { ".kkkk.", ".k..k.", ".k..k.", "yyyyyy", "yyyyyy", "yyyyyy" },
  turtle = { "......", ".gggg.", "gggggg", "gggggg", ".g..g.", "......" },
  note = { "....k.", "....kk", "....k.", "..kkk.", ".kkkk.", "..kk.." },
  box = { "cccccc", "ckkkkc", "cccccc", "cccccc", "cccccc", "......" },
  window = { "bbbbbb", "wwwwww", "wwwwww", "wwwwww", "wwwwww", "......" },
}

--- How many colours each cell of a picture needs ("." counts as the wallpaper).
-- @tparam {string...} sprite
-- @treturn number The most any cell needs.
function icons.colours_per_cell(sprite)
  local most = 0
  for cell_y = 0, 1 do
    for cell_x = 0, 2 do
      local seen, count = {}, 0
      for dy = 1, 3 do
        for dx = 1, 2 do
          local letter = sprite[cell_y * 3 + dy]:sub(cell_x * 2 + dx, cell_x * 2 + dx)
          if not seen[letter] then
            seen[letter], count = true, count + 1
          end
        end
      end
      most = math.max(most, count)
    end
  end
  return most
end

local BY_TITLE = {
  ["Terminal"] = "terminal", ["Apps"] = "apps", ["Get apps"] = "apps",
  ["This computer"] = "computer", ["Peers"] = "computer", ["Mail"] = "mail",
  ["Messages"] = "mail", ["Logistics"] = "storage", ["Directory"] = "people",
  ["Profile"] = "people", ["Package server"] = "box", ["Alerts"] = "bell",
  ["Turtles"] = "turtle",
}

local BY_CATEGORY = {
  System = "computer", Admin = "people", Storage = "storage", Communication = "mail",
  Security = "lock", Turtles = "turtle", Fun = "note",
}

--- The picture an app gets.
-- @tparam table app { title, icon?, category? }
-- @treturn string a key of icons.SPRITES
function icons.sprite_for(app)
  if app.icon and icons.SPRITES[app.icon] then
    return app.icon
  end
  return BY_TITLE[app.title or ""] or BY_CATEGORY[app.category or ""] or "window"
end

--- Where each icon goes.
-- @tparam {table...} apps The pinned apps ({ title }).
-- @tparam number area_w
-- @tparam number area_h
-- @treturn {table...} { x, y, app }: the picture's top-left cell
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

--- Paint the pictures onto the desktop's canvas.
-- @tparam table canvas
-- @tparam {table...} items
function icons.paint(canvas, items)
  local theme = ui.theme()
  local palette = {}
  for letter, role in pairs(PALETTE) do
    palette[letter] = theme[role]
  end
  for _, item in ipairs(items) do
    local sprite = icons.SPRITES[icons.sprite_for(item.app)]
    -- The picture sits centred over the label: cells x+3 .. x+5, rows y .. y+1.
    pixels.sprite(canvas, (item.x + 2) * 2, (item.y - 1) * 3, sprite, palette)
  end
end

--- An app's name under its picture: its short title if it has one ("Computer").
-- @tparam table app
-- @treturn string
function icons.label_for(app)
  return ui.fit(app.short_title or app.title or "?", icons.CELL_WIDTH - 1)
end

--- Relative luminance of a colour in CC's standard palette (BlockOS never changes the
-- palette; headless CraftOS-PC reports odd live values), 0 .. 1.
function icons.luminance(colour)
  local r, g, b = term.nativePaletteColour(colour)
  local function channel(c)
    return c <= 0.03928 and c / 12.92 or ((c + 0.055) / 1.055) ^ 2.4
  end
  return 0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
end

--- Black or white text, whichever contrasts more with a background colour.
-- @tparam number background
-- @treturn string a theme role ("icon_ink" black or "icon_paper" white)
function icons.text_role_on(background)
  local theme = ui.theme()
  local back = icons.luminance(background)
  local function contrast(role)
    local front = icons.luminance(theme[role])
    local light, dark = math.max(front, back), math.min(front, back)
    return (light + 0.05) / (dark + 0.05)
  end
  return contrast("icon_ink") >= contrast("icon_paper") and "icon_ink" or "icon_paper"
end

--- Draw the names under the pictures on the current terminal, straight on the
-- wallpaper: each letter takes the colour behind it from the canvas and black or white
-- text, whichever reads better. The selected one is highlighted with a pointer.
-- @tparam {table...} items
-- @tparam table canvas The desktop's canvas (for the colours behind the labels).
-- @tparam[opt] number selected Index of the selected icon.
function icons.draw_labels(items, canvas, selected)
  local theme = ui.theme()
  local rows = pixels.rows(canvas)
  for index, item in ipairs(items) do
    local label = icons.label_for(item.app)
    local y = item.y + 2
    if index == selected then
      ui.text_at(item.x, y, ui.GLYPHS.pointer .. ui.fit(label, icons.CELL_WIDTH - 2),
        "menu_selected_text", "menu_selected")
    elseif rows[y] then
      local x = item.x + math.floor((icons.CELL_WIDTH - 1 - #label) / 2)
      local fg, bg = {}, {}
      for column = x, x + #label - 1 do
        local back = rows[y][3]:sub(column, column)
        bg[#bg + 1] = back
        fg[#fg + 1] = colours.toBlit(theme[icons.text_role_on(2 ^ tonumber(back, 16))])
      end
      term.setCursorPos(x, y)
      term.blit(label, table.concat(fg), table.concat(bg))
    end
  end
end

--- The icon at a point.
-- @tparam {table...} items
-- @tparam number x
-- @tparam number y
-- @treturn number|nil Its index.
function icons.index_at(items, x, y)
  for index, item in ipairs(items) do
    if x >= item.x and x < item.x + icons.CELL_WIDTH - 1 and y >= item.y and y <= item.y + 2 then
      return index
    end
  end
  return nil
end

return icons

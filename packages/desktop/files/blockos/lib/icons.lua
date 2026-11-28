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

--- The pictures, 6x6 dots each.
icons.SPRITES = {
  terminal = { "kkkkkk", "kgkkkk", "kkgkkk", "kgkkkk", "kkkggk", "kkkkkk" },
  apps = { "bb..gg", "bb..gg", "......", "yy..rr", "yy..rr", "......" },
  computer = { "wwwwww", "wbbbbw", "wbbbbw", "wwwwww", "..ww..", ".wwww." },
  mail = { "wwwwww", "kwwwwk", "wkwwkw", "wwkkww", "wwwwww", "......" },
  storage = { "cccccc", "cccccc", "kkyykk", "ccyycc", "cccccc", "cccccc" },
  people = { ".bb.gg", ".bb.gg", "......", "bbbggg", "bbbggg", "......" },
  bell = { "..yy..", ".yyyy.", ".yyyy.", "yyyyyy", "..kk..", "......" },
  lock = { ".kkkk.", ".k..k.", "yyyyyy", "yykkyy", "yyyyyy", "......" },
  turtle = { "..gg..", ".gccg.", "gccccg", ".gccg.", "g....g", "......" },
  note = { "....k.", "....kk", "....k.", "..kkk.", ".kkkk.", "..kk.." },
  box = { "cccccc", "ckkkkc", "cccccc", "cccccc", "cccccc", "......" },
  window = { "bbbbbb", "wwwwww", "wwwwww", "wwwwww", "wwwwww", "......" },
}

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

--- Draw the names under the pictures on the current terminal.
-- @tparam {table...} items
-- @tparam[opt] number selected Index of the selected icon.
function icons.draw_labels(items, selected)
  for index, item in ipairs(items) do
    local label = ui.fit(item.app.title or "?", icons.CELL_WIDTH - 1)
    local pad = math.floor((icons.CELL_WIDTH - 1 - #label) / 2)
    local role, background = "desktop_text", "desktop"
    if index == selected then
      role, background = "menu_selected_text", "menu_selected"
      label = ui.GLYPHS.pointer .. ui.fit(label, icons.CELL_WIDTH - 2)
      pad = 0
    end
    ui.text_at(item.x + pad, item.y + 2, label, role, background)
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

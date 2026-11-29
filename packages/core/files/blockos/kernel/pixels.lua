--- Drawing in dots: six per character cell, with CC's "teletext" characters.
--
-- Characters 128-159 split a cell into 2x3 blocks, each either the text or the
-- background colour, so a 51x19 screen becomes 102x57 dots. A canvas holds one colour per
-- dot; each cell is turned into the character, text and background colour that show its
-- six dots best (a cell can show at most two colours). An overlay (a few dots on top,
-- e.g. window shadows) is drawn without repainting the canvas: only the cells it touches
-- are worked out again.
--
-- Dot coordinates start at 0; cell coordinates in draw() start at 1, like the terminal.
-- Part of core so every screen can use it: the login logo, ui.meter, the desktop.
-- @module pixels

local pixels = {}

local TELETEXT = 128
-- Bit of each block: top-left, top-right, middle-left, middle-right, bottom-left. The
-- bottom-right block is always the background colour.
local BITS = { 1, 2, 4, 8, 16 }

--- One cell from its six dots (CC colour numbers).
-- @tparam {number...} dots top-left, top-right, middle-left, middle-right, bottom-left,
--   bottom-right
-- @treturn string char
-- @treturn number text colour
-- @treturn number background colour
function pixels.cell(dots)
  local background = dots[6]
  local counts = {}
  for index = 1, 5 do
    local colour = dots[index]
    if colour ~= background then
      counts[colour] = (counts[colour] or 0) + 1
    end
  end
  local text, most = background, 0
  for colour, count in pairs(counts) do
    if count > most then
      text, most = colour, count
    end
  end
  local code = TELETEXT
  for index = 1, 5 do
    if dots[index] ~= background then
      code = code + BITS[index]
    end
  end
  return string.char(code), text, background
end

--- A canvas for an area of cells.
-- @tparam number w Cells across.
-- @tparam number h Cells down.
-- @tparam number colour Every dot to start with.
-- @treturn table canvas { w, h, pw, ph, dots }
function pixels.new(w, h, colour)
  local canvas = { w = w, h = h, pw = w * 2, ph = h * 3, dots = {} }
  for index = 1, canvas.pw * canvas.ph do
    canvas.dots[index] = colour
  end
  return canvas
end

local function index_of(canvas, x, y)
  if x < 0 or y < 0 or x >= canvas.pw or y >= canvas.ph then
    return nil
  end
  return y * canvas.pw + x + 1
end

--- Set one dot (outside the canvas is ignored).
-- @tparam table canvas
-- @tparam number x
-- @tparam number y
-- @tparam number colour
function pixels.set(canvas, x, y, colour)
  local index = index_of(canvas, x, y)
  if index then
    canvas.dots[index] = colour
    canvas.rows = nil
  end
end

--- @tparam table canvas
-- @tparam number x
-- @tparam number y
-- @treturn number|nil
function pixels.get(canvas, x, y)
  local index = index_of(canvas, x, y)
  return index and canvas.dots[index]
end

--- Fill a rectangle of dots.
-- @tparam table canvas
-- @tparam number x
-- @tparam number y
-- @tparam number w
-- @tparam number h
-- @tparam number colour
function pixels.rect(canvas, x, y, w, h, colour)
  for dy = 0, h - 1 do
    for dx = 0, w - 1 do
      pixels.set(canvas, x + dx, y + dy, colour)
    end
  end
end

--- Draw a picture: rows of letters, each letter a colour from `palette` ("." and letters
-- not in the palette are see-through).
-- @tparam table canvas
-- @tparam number x
-- @tparam number y
-- @tparam {string...} rows
-- @tparam table palette [letter] = colour
function pixels.sprite(canvas, x, y, rows, palette)
  for dy, row in ipairs(rows) do
    for dx = 1, #row do
      local colour = palette[row:sub(dx, dx)]
      if colour then
        pixels.set(canvas, x + dx - 1, y + dy - 1, colour)
      end
    end
  end
end

--- How many colours the busiest cell of a picture needs ("." counts as what is behind).
-- A cell shows two at most, so a picture needing more would come out broken.
-- @tparam {string...} rows Letters, any size in whole cells (2 dots wide, 3 high).
-- @treturn number
function pixels.colours_per_cell(rows)
  local most = 0
  for cell_y = 0, math.floor(#rows / 3) - 1 do
    for cell_x = 0, math.floor(#rows[1] / 2) - 1 do
      local seen, count = {}, 0
      for dy = 1, 3 do
        for dx = 1, 2 do
          local x = cell_x * 2 + dx
          local letter = rows[cell_y * 3 + dy]:sub(x, x)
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

-- A 3x5 dot font for the large clock: digits and ":".
local DIGITS = {
  ["0"] = { "###", "#.#", "#.#", "#.#", "###" },
  ["1"] = { ".#.", "##.", ".#.", ".#.", "###" },
  ["2"] = { "###", "..#", "###", "#..", "###" },
  ["3"] = { "###", "..#", "###", "..#", "###" },
  ["4"] = { "#.#", "#.#", "###", "..#", "..#" },
  ["5"] = { "###", "#..", "###", "..#", "###" },
  ["6"] = { "###", "#..", "###", "#.#", "###" },
  ["7"] = { "###", "..#", ".#.", ".#.", ".#." },
  ["8"] = { "###", "#.#", "###", "#.#", "###" },
  ["9"] = { "###", "#.#", "###", "..#", "###" },
  [":"] = { ".", "#", ".", "#", "." },
}

--- How many dots wide large digits are (with one dot between characters).
-- @tparam string text
-- @treturn number
function pixels.digits_width(text)
  local width = 0
  for index = 1, #text do
    local glyph = DIGITS[text:sub(index, index)]
    if glyph then
      width = width + #glyph[1] + 1
    end
  end
  return math.max(0, width - 1)
end

--- Draw text in the 3x5 dot font (digits and ":" only; other characters are skipped).
-- @tparam table canvas
-- @tparam number x
-- @tparam number y
-- @tparam string text
-- @tparam number colour
-- @tparam[opt] number shadow A colour one dot below and to the right, for depth.
function pixels.digits(canvas, x, y, text, colour, shadow)
  for pass = shadow and 1 or 2, 2 do
    local at = x
    for index = 1, #text do
      local glyph = DIGITS[text:sub(index, index)]
      if glyph then
        local offset = pass == 1 and 1 or 0
        pixels.sprite(canvas, at + offset, y + offset, glyph,
          { ["#"] = pass == 1 and shadow or colour })
        at = at + #glyph[1] + 1
      end
    end
  end
end

-- The six dots of a cell (0-based cell position), with an overlay on top.
local function cell_dots(canvas, cx, cy, overlay)
  local dots = {}
  for by = 0, 2 do
    for bx = 0, 1 do
      local index = (cy * 3 + by) * canvas.pw + cx * 2 + bx + 1
      dots[#dots + 1] = (overlay and overlay[index]) or canvas.dots[index]
    end
  end
  return dots
end

local function render_row(canvas, cy, overlay)
  local text, fg, bg = {}, {}, {}
  for cx = 0, canvas.w - 1 do
    local char, text_colour, background = pixels.cell(cell_dots(canvas, cx, cy, overlay))
    text[#text + 1] = char
    fg[#fg + 1] = colours.toBlit(text_colour)
    bg[#bg + 1] = colours.toBlit(background)
  end
  return { table.concat(text), table.concat(fg), table.concat(bg) }
end

--- The canvas as blit rows (worked out once, until a dot changes).
-- @tparam table canvas
-- @treturn {table...} rows { text, fg, bg }
function pixels.rows(canvas)
  if not canvas.rows then
    local rows = {}
    for cy = 0, canvas.h - 1 do
      rows[cy + 1] = render_row(canvas, cy)
    end
    canvas.rows = rows
  end
  return canvas.rows
end

--- A new, empty overlay for a canvas.
-- @treturn table overlay
function pixels.new_overlay()
  return { dots = {}, rows = {} }
end

--- Put one dot on an overlay.
-- @tparam table canvas
-- @tparam table overlay
-- @tparam number x
-- @tparam number y
-- @tparam number colour
function pixels.overlay_set(canvas, overlay, x, y, colour)
  local index = index_of(canvas, x, y)
  if index then
    overlay.dots[index] = colour
    overlay.rows[math.floor(y / 3)] = true
  end
end

--- Draw the canvas (and an overlay) on the current terminal, its top-left at cell x, y
-- (default 1, 1). Rows the overlay does not touch come from the canvas's cache.
-- @tparam table canvas
-- @tparam[opt] table overlay
-- @tparam[opt=1] number x
-- @tparam[opt=1] number y
function pixels.draw(canvas, overlay, x, y)
  x, y = x or 1, y or 1
  local rows = pixels.rows(canvas)
  for cy = 0, canvas.h - 1 do
    local row = rows[cy + 1]
    if overlay and overlay.rows[cy] then
      row = render_row(canvas, cy, overlay.dots)
    end
    term.setCursorPos(x, y + cy)
    term.blit(row[1], row[2], row[3])
  end
end

return pixels

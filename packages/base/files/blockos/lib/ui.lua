--- Drawing helpers every BlockOS screen shares, so apps look and behave alike on every
-- device: colours come from roles (greyscale on basic computers), text is fitted to the
-- screen, nothing assumes a screen size.
-- @module ui

local ui = {}

-- Roles -> colours on advanced devices; basic ones only show black, white and greys.
local COLOUR = {
  text = colours.white, dim = colours.lightGrey, background = colours.black,
  title = colours.yellow, selected_text = colours.black, selected = colours.lightBlue,
  ok = colours.lime, error = colours.red, bar = colours.grey,
}
local GREY = {
  text = colours.white, dim = colours.lightGrey, background = colours.black,
  title = colours.white, selected_text = colours.black, selected = colours.white,
  ok = colours.white, error = colours.white, bar = colours.grey,
}

--- The colour of a role on this screen.
-- @tparam string role
-- @tparam[opt] table screen A terminal (default the current one).
-- @treturn number
function ui.colour(role, screen)
  screen = screen or term.current()
  local palette = screen.isColour() and COLOUR or GREY
  return palette[role] or palette.text
end

--- Fit text into a width: cut with "..." or padded with spaces.
-- @tparam string text
-- @tparam number width
-- @treturn string
function ui.fit(text, width)
  text = tostring(text)
  if width <= 0 then
    return ""
  end
  if #text > width then
    if width <= 3 then
      return text:sub(1, width)
    end
    return text:sub(1, width - 3) .. "..."
  end
  return text .. string.rep(" ", width - #text)
end

--- Write a whole line in a role's colours.
-- @tparam number y
-- @tparam string text
-- @tparam[opt] string role Text role (default "text").
-- @tparam[opt] string background Background role (default "background").
function ui.line(y, text, role, background)
  local width = term.getSize()
  term.setCursorPos(1, y)
  term.setTextColour(ui.colour(role or "text"))
  term.setBackgroundColour(ui.colour(background or "background"))
  term.write(ui.fit(text, width))
end

--- Two texts on one line: the first on the left, the second at the right edge.
-- @tparam string left
-- @tparam string right
-- @tparam number width
-- @treturn string
function ui.columns(left, right, width)
  right = tostring(right)
  return ui.fit(left, math.max(0, width - #right - 1)) .. " " .. right
end

return ui

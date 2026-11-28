--- Desktop wallpapers, drawn at six times the screen's resolution.
--
-- CC's font has "teletext" characters (128-159): each cell split into 2x3 blocks, every
-- block either the text or the background colour (see pixels). Picking the two colours of
-- each cell from a picture gives 102x57 dots on a 51x19 screen. Colours come from ui roles,
-- so basic computers get a greyscale version.
--
-- Meadow (the default): a green hill rolling under a blue sky with soft white clouds.
-- @module wallpaper

local ui = import("ui")

local wallpaper = {}

wallpaper.NAMES = { "meadow", "plain" }

-- Clouds: { centre x, centre y, half width, half height } as fractions of the area. Few and
-- high, well apart, so no cell has to show a cloud, the sky and a hill at once.
local CLOUDS = {
  { 0.30, 0.16, 0.12, 0.055 },
  { 0.68, 0.10, 0.14, 0.050 },
  { 0.90, 0.26, 0.07, 0.040 },
}

-- The hill behind (darker, crest on the left) and the hill in front (bright, crest on the
-- right), as the height of their top edge at u (0 .. 1 across).
local function back_hill(u)
  return 0.56 - 0.14 * math.exp(-((u - 0.22) / 0.30) ^ 2)
end

local function front_hill(u)
  return 0.70 - 0.20 * math.exp(-((u - 0.68) / 0.40) ^ 2)
end

local function is_cloud(u, v)
  for _, cloud in ipairs(CLOUDS) do
    local dx = (u - cloud[1]) / cloud[3]
    local dy = (v - cloud[2]) / cloud[4]
    -- A flat bottom and a softly lumpy top, like a fair-weather cumulus.
    local lumps = 0.2 * math.sin(u * 50 + cloud[1] * 9)
    if dy > 0 then
      dy = dy * 1.8
    end
    if dx * dx + dy * dy < 1 + (dy < 0 and lumps or 0) then
      return true
    end
  end
  return false
end

--- The Meadow scene: the role of the dot at x, y of a picture w by h dots. Four flat
-- colours and no patterns, so it stays calm behind the icons and windows.
-- @tparam number x 0 .. w-1
-- @tparam number y 0 .. h-1
-- @tparam number w
-- @tparam number h
-- @treturn string a theme role
function wallpaper.meadow(x, y, w, h)
  local u, v = (x + 0.5) / w, (y + 0.5) / h
  if v >= front_hill(u) then
    return "wallpaper_hill"
  elseif v >= back_hill(u) then
    return "wallpaper_hill_shade"
  elseif is_cloud(u, v) then
    return "wallpaper_cloud"
  end
  return "wallpaper_sky"
end
--- Paint a wallpaper onto a canvas (pixels.new) that covers the desktop area.
-- @tparam table canvas
-- @tparam string name "meadow" or "plain"
function wallpaper.paint(canvas, name)
  local theme = ui.theme()
  local dots = canvas.dots
  local pw, ph = canvas.pw, canvas.ph
  for y = 0, ph - 1 do
    for x = 0, pw - 1 do
      local role = name == "plain" and "wallpaper_sky" or wallpaper.meadow(x, y, pw, ph)
      dots[y * pw + x + 1] = theme[role]
    end
  end
  canvas.rows = nil
end

return wallpaper

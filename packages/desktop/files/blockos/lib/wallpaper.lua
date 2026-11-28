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

-- Clouds: { centre x, centre y, half width, half height } as fractions of the area.
local CLOUDS = {
  { 0.16, 0.20, 0.13, 0.055 },
  { 0.27, 0.15, 0.08, 0.050 },
  { 0.62, 0.11, 0.15, 0.050 },
  { 0.74, 0.14, 0.07, 0.040 },
  { 0.90, 0.29, 0.08, 0.045 },
}

local function hill_top(u)
  -- One broad hill whose crest sits right of centre, falling away to both sides.
  return 0.62 - 0.21 * math.exp(-((u - 0.58) / 0.42) ^ 2)
end

local function is_cloud(u, v)
  for _, cloud in ipairs(CLOUDS) do
    local dx = (u - cloud[1]) / cloud[3]
    local dy = (v - cloud[2]) / cloud[4]
    -- A flat bottom and a lumpy top, like a fair-weather cumulus.
    local lumps = 0.25 * math.sin(u * 60 + cloud[1] * 9)
    if dy > 0 then
      dy = dy * 1.6
    end
    if dx * dx + dy * dy < 1 + (dy < 0 and lumps or 0) then
      return true
    end
  end
  return false
end

--- The Meadow scene: the role of the block at x, y of a picture w by h blocks.
-- @tparam number x 0 .. w-1
-- @tparam number y 0 .. h-1
-- @tparam number w
-- @tparam number h
-- @treturn string a theme role
function wallpaper.meadow(x, y, w, h)
  local u, v = (x + 0.5) / w, (y + 0.5) / h
  local top = hill_top(u)
  if v >= top then
    local depth = v - top
    -- Wind-combed grass: darker streaks lower down, a dark fold at the bottom left.
    local streak = math.sin(u * 38 + v * 22 + math.sin(u * 7) * 2) > 0.55 and depth > 0.06
    local fold = u < 0.3 and v > 0.86 - u * 0.4
    if streak or fold then
      return "wallpaper_hill_shade"
    end
    return "wallpaper_hill"
  end
  if is_cloud(u, v) then
    return "wallpaper_cloud"
  end
  if v < 0.16 then
    return "wallpaper_sky_top"
  elseif v < 0.30 then
    -- Blend the deep blue into the light blue with a checkerboard.
    return (x + y) % 2 == 0 and "wallpaper_sky_top" or "wallpaper_sky"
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

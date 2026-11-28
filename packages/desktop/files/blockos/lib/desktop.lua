--- The desktop: a point-and-click session, a bit like Windows, on every device.
--
-- The taskbar on the bottom row has the Start button (your apps, a search, Get apps,
-- notices, shortcuts, Log out), a button per open window and the tray (! problems,
-- * messages, the clock). Apps run in windows with a title bar and a shadow: drag the
-- title to move, drag the shadow's corner to resize, double-click the title (or +) to
-- maximise, - minimises, x closes. Pinned apps are icons on the wallpaper (Meadow by
-- default, drawn at 2x3 blocks per cell). New notices pop up as toasts above the tray.
--
-- On a computer's own screen windows open maximised (too small to overlap well); on
-- monitors they cascade. The keyboard does everything too (basic computers have no
-- mouse); desktop.SHORTCUTS lists the keys, and Start shows them:
--   Ctrl+Space  Start          Ctrl+Tab  next window      Ctrl+W  close
--   Ctrl+Enter  new Terminal   Ctrl+M    minimise         Ctrl+Up maximise
--   Ctrl+N      notices, clock Ctrl+E    window menu (Move and Size with the arrows)
--   Ctrl+D      show the desktop (arrows and Enter choose an icon)
--
-- Colours follow the accessible theme roles (contrast 4.5:1 or more), and no state is
-- shown by colour alone: a pointer marks the focused window and the selected menu
-- entry, "_" a minimised window.
--
-- Everything is drawn into one off-screen buffer and shown at once, so overlapping
-- windows do not flicker. Programs see a multishell API (shell.openTab and bg open
-- new windows). Logout drops the whole desktop with every app.
-- @module desktop

local config = import("config")
local device = import("device")
local icons = import("icons")
local menus = import("menus")
local notices = import("notices")
local pixels = import("pixels")
local taskbar = import("taskbar")
local toasts = import("toasts")
local ui = import("ui")
local wallpaper = import("wallpaper")
local wm = import("wm")

local desktop = {}

desktop.ENABLED_SETTING = "blockos.desktop.enabled"
desktop.CLOCK_SETTING = "blockos.desktop.clock"
desktop.PINNED_SETTING = "blockos.desktop.pinned"
desktop.WALLPAPER_SETTING = "blockos.desktop.wallpaper"
desktop.BIG_CLOCK_SETTING = "blockos.desktop.big_clock"

config.define(desktop.ENABLED_SETTING, {
  description = "Use the desktop (taskbar, Start, windows) on this computer.",
  default = true,
  type = "boolean",
})
config.define(desktop.CLOCK_SETTING, {
  description = "Clock on the taskbar: game (Minecraft time) or real (the server's clock).",
  default = "game",
  type = "string",
  roams = true,
})
config.define(desktop.PINNED_SETTING, {
  description = "Apps shown as icons on the desktop (their titles).",
  default = { "Terminal", "Apps", "This computer" },
  type = "table",
  roams = true,
})
config.define(desktop.BIG_CLOCK_SETTING, {
  description = "Show a large clock at the top right of the desktop (the taskbar always has one).",
  default = false,
  type = "boolean",
  roams = true,
})
config.define(desktop.WALLPAPER_SETTING, {
  description = "Desktop wallpaper: meadow (a green hill under a blue sky) or plain.",
  default = "meadow",
  type = "string",
  roams = true,
})

--- Screens narrower than this open new windows maximised (a computer is 51 wide).
desktop.WINDOWED_MIN_WIDTH = 60

local SHELL_PROGRAM = "/rom/programs/shell.lua"
local TICK_SECONDS = 1
local DOUBLE_CLICK_SECONDS = 0.8
local MODIFIER_KEYS = {
  [keys.leftCtrl] = true, [keys.rightCtrl] = true,
  [keys.leftShift] = true, [keys.rightShift] = true,
  [keys.leftAlt] = true, [keys.rightAlt] = true,
}

--- Every shortcut, for the "Keyboard shortcuts" list in Start.
desktop.SHORTCUTS = {
  { "Ctrl+Space", "Start" },
  { "Ctrl+Tab", "Next window" },
  { "Ctrl+Enter", "New Terminal" },
  { "Ctrl+N", "Notices and the clock" },
  { "Ctrl+E", "Window menu (move, size)" },
  { "Ctrl+W", "Close the window" },
  { "Ctrl+M", "Minimise" },
  { "Ctrl+Up", "Maximise or restore" },
  { "Ctrl+D", "Show the desktop" },
  { "Arrows, Enter", "Choose in menus" },
  { "Backspace", "Close a menu" },
}

local running = nil -- the desktop of the current session (for desktop.open)

--- Is the desktop switched on for this computer?
-- @treturn boolean
function desktop.is_enabled()
  return config.get_system(desktop.ENABLED_SETTING) ~= false
end

--- Is a desktop running in this session?
-- @treturn boolean
function desktop.is_running()
  return running ~= nil
end

--- Open an app in a new window (the apps launcher uses this).
-- @tparam[opt] string command nil opens a Terminal.
-- @tparam[opt] string title
-- @tparam[opt] boolean keep_open Leave the output until a key (commands that only print).
-- @treturn boolean false when no desktop is running.
function desktop.open(command, title, keep_open)
  if not running then
    return false
  end
  running.open(command, title, keep_open)
  return true
end

--- Is this terminal the inside of a desktop window? Full-screen tools then leave out
-- their own header: the window's title bar already says what they are.
-- @tparam table terminal e.g. term.current()
-- @treturn boolean
function desktop.owns(terminal)
  return running ~= nil and running.owns(terminal)
end

--- Pop up a toast on the desktop (e.g. an app that stopped).
-- @tparam string text
-- @tparam[opt] string level "warn" or "error": stays until dismissed
-- @treturn boolean false when no desktop is running.
function desktop.notify(text, level)
  if not running then
    return false
  end
  running.notify(text, level)
  return true
end

--- Where desktop_app.lua (the app runner) is installed (tests point it at the repository).
-- @treturn string
function desktop.runner_path()
  return "/" .. fs.combine(import("paths").root(), "lib/desktop_app.lua")
end

--- A window title not used yet: "Terminal", then "Terminal 2"...
-- @tparam string title
-- @tparam {table...} windows
-- @treturn string
function desktop.unique_title(title, windows)
  local used = {}
  for _, win in ipairs(windows) do
    used[win.title] = true
  end
  if not used[title] then
    return title
  end
  local number = 2
  while used[title .. " " .. number] do
    number = number + 1
  end
  return title .. " " .. number
end

--- The hint on an empty desktop, for this device, cut at a word to fit.
-- @tparam boolean has_mouse
-- @tparam number width
-- @treturn string
function desktop.hint_text(has_mouse, width)
  local text = has_mouse and "Start or Ctrl+Space: your apps. Right-click for more."
    or "Ctrl+Space: Start. Ctrl+D: desktop. Ctrl+N: notices."
  if #text <= width then
    return text
  end
  local cut = text:sub(1, width):match("^(.*)%s") or text:sub(1, width)
  return cut
end

--- The pinned apps among the installed ones, in the pinned order.
-- @tparam {table...} apps
-- @tparam {string...} pinned Titles.
-- @treturn {table...}
function desktop.pinned_apps(apps, pinned)
  local by_title = {}
  for _, app in ipairs(apps) do
    by_title[app.title] = by_title[app.title] or app
  end
  local list = {}
  for _, title in ipairs(type(pinned) == "table" and pinned or {}) do
    if by_title[title] then
      list[#list + 1] = by_title[title]
    end
  end
  return list
end

-- Event names that go to the window in front, never to the others.
local INPUT_EVENTS = { key = true, key_up = true, char = true, paste = true, terminate = true }
local MOUSE_EVENTS = { mouse_click = true, mouse_drag = true, mouse_up = true,
  mouse_scroll = true }

--- Run the desktop until the session ends (logout drops it).
-- @tparam table parent_shell The shell the session started from (its path and aliases are
--   copied into every app's shell).
-- @tparam[opt] {string...} start_apps Commands to open at the start (roaming profile).
function desktop.run(parent_shell, start_apps)
  local session = import("session")
  local app_catalog = import("app_catalog")
  local native = term.current()
  local width, height = native.getSize()
  local screen = window.create(native, 1, 1, width, height, true)
  -- A computer's own screen (51x19) is too small for overlapping windows: apps there
  -- open maximised (+ still makes them smaller). Big screens (monitors) get windows.
  local is_small = not device.is_advanced() or width < desktop.WINDOWED_MIN_WIDTH
  local state = wm.new(width, height - 1, is_small)
  local toast_state = toasts.new()
  local api = {}
  local menu = nil -- the open menu (Start or a popup)
  local bar_items, toast_boxes, icon_items = {}, {}, {}
  local selected_icon = nil
  local drag = nil -- { win, kind = "move" | "resize", dx, dy }
  local mouse_owner = nil -- the window a click went to (its drags and release follow)
  local last_click = { time = -1 }
  local is_ctrl_down = false
  local swallow_char = nil -- the char a shortcut key also produces
  local current_win = nil -- the window being resumed (multishell.getCurrent)
  local known_notices = {}
  local needs_redraw = true
  local installed_apps = {}
  local has_mouse = device.is_advanced()
  local backdrop = nil -- { key, rows }: the rendered wallpaper for the current size
  local key_mode = nil -- { win, kind = "move" | "size" }: arrows move or size a window

  local function user_name()
    return blockos and blockos.user and blockos.user.name or "?"
  end

  local function with_screen(fn)
    local previous = term.redirect(screen)
    fn()
    term.redirect(previous)
  end

  -- Apps --------------------------------------------------------------------

  local function load_apps()
    installed_apps = app_catalog.installed_apps(import("pkg").installed())
    for _, app in ipairs(installed_apps) do
      app.action = function() api.open(app.command, app.title, app.keep_open) end
    end
    local pinned = desktop.pinned_apps(installed_apps, config.get(desktop.PINNED_SETTING))
    icon_items = icons.layout(pinned, width, height - 1)
  end

  local function set_pinned(title, is_pinned)
    local list = {}
    for _, existing in ipairs(config.get(desktop.PINNED_SETTING) or {}) do
      if existing ~= title then
        list[#list + 1] = existing
      end
    end
    if is_pinned then
      list[#list + 1] = title
    end
    config.set(desktop.PINNED_SETTING, list)
    load_apps()
  end

  -- Drawing -----------------------------------------------------------------

  -- Is a cell covered by a window below this one (whose colours we do not know)?
  local function is_covered_below(win, x, y)
    for _, other in ipairs(state.stack) do
      if other == win then
        return false
      end
      local is_inside = not other.is_minimised and x >= other.x and x < other.x + other.w
        and y >= other.y and y < other.y + other.h
      if is_inside then
        return true
      end
    end
    return false
  end

  -- Round a title bar corner: its outer dot (1 top-left, 2 top-right) shows the wallpaper
  -- behind, the rest the title bar's colour. Skipped over another window.
  local function round_corner(win, x, dot, role)
    local canvas = backdrop and backdrop.canvas
    -- A maximised window meets the screen's edges: a rounded corner there would only
    -- show a stray dot of wallpaper (e.g. in the red close button).
    if not canvas or win.is_maximised or is_covered_below(win, x, win.y) then
      return
    end
    local colour = ui.theme()[role]
    local dots = { colour, colour, colour, colour, colour, colour }
    local dot_x = (x - 1) * 2 + (dot == 2 and 1 or 0)
    dots[dot] = pixels.get(canvas, dot_x, (win.y - 1) * 3) or colour
    local char, fg, bg = pixels.cell(dots)
    term.setCursorPos(x, win.y)
    term.blit(char, colours.toBlit(fg), colours.toBlit(bg))
  end

  local function draw_frame(win, is_focused)
    local role, background = "window_inactive_text", "window_inactive"
    local close_role, close_background = role, background
    if is_focused then
      role, background = "window_title_text", "window_title"
      close_role, close_background = "window_close_text", "window_close"
    end
    -- A pointer marks the window in front (not colour alone); a status shows key modes.
    -- The first cell stays empty: it is a rounded corner.
    local mark = is_focused and (ui.GLYPHS.pointer .. " ") or "  "
    local title = win.status or win.title
    local room = win.w - wm.buttons_width() - 3
    ui.text_at(win.x, win.y, ui.pad(" " .. mark .. ui.fit(title, room), win.w), role,
      background)
    ui.text_at(wm.button_x(win, "minimise"), win.y, " - ", role, background)
    ui.text_at(wm.button_x(win, "maximise"), win.y, win.is_maximised and " = " or " + ", role,
      background)
    ui.text_at(wm.button_x(win, "close"), win.y, " x ", close_role, close_background)
    round_corner(win, win.x, 1, background)
    round_corner(win, win.x + win.w - 1, 2, close_background)
  end

  local function big_clock_text()
    if config.get(desktop.BIG_CLOCK_SETTING) == false then
      return ""
    end
    local is_real = config.get(desktop.CLOCK_SETTING) == "real"
    return textutils.formatTime(is_real and os.time("local") or os.time(), true)
  end

  -- The wallpaper, the icon pictures and the large clock, painted in dots once and kept
  -- until one of them changes (the clock: once a minute).
  local function backdrop_canvas()
    local name = config.get(desktop.WALLPAPER_SETTING) or "meadow"
    local clock = big_clock_text()
    local titles = {}
    for _, item in ipairs(icon_items) do
      titles[#titles + 1] = item.app.title
    end
    local key = table.concat({ name, width, height, clock, table.concat(titles, ",") }, "|")
    if not backdrop or backdrop.key ~= key then
      local canvas = pixels.new(width, height - 1, colours.black)
      wallpaper.paint(canvas, name)
      icons.paint(canvas, icon_items)
      if clock ~= "" then
        local theme = ui.theme()
        local x = canvas.pw - pixels.digits_width(clock) - 4
        pixels.digits(canvas, x, 2, clock, theme.desktop_clock) -- no shadow: 2 colours a cell
      end
      backdrop = { key = key, canvas = canvas, clock = clock }
    end
    return backdrop.canvas
  end

  -- One dot wide on top of the backdrop: a thin outline left of and above each window, a
  -- soft shadow right of and below it with a grip in the corner (the resize handle), and
  -- a light edge above the taskbar.
  local function frame_overlay(canvas)
    local theme = ui.theme()
    local overlay = pixels.new_overlay()
    local function dot(x, y, colour)
      pixels.overlay_set(canvas, overlay, x, y, colour)
    end
    for _, win in ipairs(state.stack) do
      if not win.is_minimised and not win.is_maximised then
        local left, top = (win.x - 1) * 2, (win.y - 1) * 3
        local right, bottom = (win.x + win.w - 1) * 2, (win.y + win.h - 1) * 3
        -- The outline stops short of the rounded corners.
        for x = left + 1, right - 2 do
          dot(x, top - 1, theme.window_outline)
        end
        for y = top + 1, bottom - 1 do
          dot(left - 1, y, theme.window_outline)
        end
        for y = top + 1, bottom do
          dot(right, y, theme.window_shadow)
        end
        for x = left + 1, right do
          dot(x, bottom, theme.window_shadow)
        end
        dot(right + 1, bottom + 1, theme.window_outline)
        dot(right, bottom + 2, theme.window_outline)
        dot(right + 1, bottom + 2, theme.window_outline)
      end
    end
    for x = 0, canvas.pw - 1 do
      dot(x, canvas.ph - 1, theme.taskbar_edge)
    end
    return overlay
  end

  local function draw_backdrop()
    local canvas = backdrop_canvas()
    pixels.draw(canvas, frame_overlay(canvas))
    icons.draw_labels(icon_items, canvas, selected_icon)
  end

  local function tray()
    local problems = #notices.problems()
    return { problems = problems, messages = #notices.list() - problems,
      clock = taskbar.clock_text(config.get(desktop.CLOCK_SETTING)) }
  end

  local function draw_taskbar()
    bar_items = taskbar.layout(width, state.order, tray())
    taskbar.draw(bar_items, height, width, wm.focused(state), menu ~= nil and menu.is_start)
    -- Without a mouse the Start button can't be clicked: the empty taskbar says how to
    -- open it (quietly, where window buttons would be).
    if not has_mouse and #state.order == 0 then
      local x = #taskbar.START_LABEL + 2
      local tray_x = width
      for _, item in ipairs(bar_items) do
        if item.target == "clock" or item.target == "notices" then
          tray_x = math.min(tray_x, item.x)
        end
      end
      local room = tray_x - x - 1
      if room >= 8 then
        ui.text_at(x, height, ui.fit(desktop.hint_text(false, room), room), "taskbar_text",
          "taskbar")
      end
    end
  end

  local function draw_toasts()
    toast_boxes = toasts.layout(toast_state, width, height - 1)
    toasts.draw(toast_boxes)
  end

  local function redraw()
    screen.setVisible(false)
    with_screen(function()
      draw_backdrop()
      local focused = wm.focused(state)
      for _, win in ipairs(state.stack) do
        if win.is_minimised then
          win.content.setVisible(false)
        else
          draw_frame(win, win == focused)
          -- Copy its buffer into the screen. setVisible(true) alone does nothing for the
          -- window in front (already visible), which the wallpaper just painted over.
          win.content.setVisible(true)
          win.content.redraw()
          win.content.setVisible(win == focused and menu == nil)
        end
      end
      draw_taskbar()
      if menu then
        menus.draw(menu) -- toasts wait while a menu is open, so nothing overlaps it
      else
        draw_toasts()
      end
    end)
    screen.setVisible(true)
    needs_redraw = false
  end

  local function place_cursor()
    local focused = wm.focused(state)
    if focused and not menu then
      focused.content.restoreCursor()
    else
      screen.setCursorBlink(false)
    end
  end

  -- Windows and their programs ---------------------------------------------

  local function resume(win, event)
    if win.is_dead or win.wait_for_key then
      return
    end
    if win.filter and event[1] ~= win.filter and event[1] ~= "terminate" then
      return
    end
    local previous_win = current_win
    current_win = win
    local previous = term.redirect(win.terminal)
    local ok, result = coroutine.resume(win.co, table.unpack(event, 1, event.n))
    win.terminal = term.current()
    term.redirect(previous)
    current_win = previous_win
    if not ok then
      -- Keep the error on screen until a key or click, so a crash can be read.
      local before = term.redirect(win.terminal)
      ui.print("")
      ui.print(win.title .. " crashed: " .. tostring(result), "error")
      ui.print("Press a key to close", "dim")
      term.redirect(before)
      win.wait_for_key = true
      toasts.push(toast_state, win.title .. " crashed", os.clock(), "error")
      needs_redraw = true
    elseif coroutine.status(win.co) == "dead" then
      win.is_dead = true
    else
      win.filter = result
    end
  end

  -- Put the program's screen where the window is now; tell it when its size changed.
  local function apply_geometry(win)
    local old_w, old_h = win.content.getSize()
    win.content.reposition(win.x, win.y + 1, win.w, win.h - 1)
    if old_w ~= win.w or old_h ~= win.h - 1 then
      resume(win, table.pack("term_resize"))
    end
    needs_redraw = true
  end

  local function new_window(title, run, is_background)
    local before = wm.focused(state)
    local win = wm.add(state, { title = title })
    win.content = window.create(screen, win.x, win.y + 1, win.w, win.h - 1, false)
    win.terminal = win.content
    win.co = coroutine.create(run)
    if is_background and before then
      wm.raise(state, before)
    end
    needs_redraw = true
    resume(win, table.pack())
    return win
  end

  local function shell_env()
    return setmetatable({ shell = parent_shell, multishell = api.multishell },
      { __index = _G })
  end

  -- Apps start through desktop_app.lua (in the shell, so they get its path): a failing
  -- app keeps its error on screen instead of the window vanishing.
  local runner = desktop.runner_path()

  --- Open a command (nil: a Terminal) in a new window in front.
  function api.open(command, title, keep_open)
    local words = command and app_catalog.words(command) or {}
    title = desktop.unique_title(title or words[1] or "Terminal", state.order)
    local win = new_window(title, function()
      if not command then
        os.run(shell_env(), SHELL_PROGRAM)
        return
      end
      local run_args = { runner }
      if keep_open then
        run_args[#run_args + 1] = "--keep"
      end
      -- The shell joins its arguments and splits them at spaces again: quote the title,
      -- or "This computer" turns into the title "This" and a command "computer ...".
      run_args[#run_args + 1] = '"' .. title:gsub('"', "'") .. '"'
      for _, word in ipairs(words) do
        run_args[#run_args + 1] = word
      end
      os.run(shell_env(), SHELL_PROGRAM, table.unpack(run_args))
    end)
    win.is_title_fixed = command ~= nil
    win.title = title -- the shell may have renamed it while starting
  end

  --- Is a terminal the inside of one of our windows?
  function api.owns(terminal)
    for _, win in ipairs(state.order) do
      if win.content == terminal or win.terminal == terminal then
        return true
      end
    end
    return false
  end

  --- Pop up a toast.
  function api.notify(text, level)
    toasts.push(toast_state, text, os.clock(), level)
    needs_redraw = true
  end

  local function close(win)
    if win then
      win.is_dead = true
    end
  end

  local function toggle_maximise(win)
    wm.toggle_maximise(state, win)
    apply_geometry(win)
  end

  -- Drop finished windows.
  local function tidy()
    for index = #state.order, 1, -1 do
      local win = state.order[index]
      if win.is_dead then
        wm.remove(state, win)
        if mouse_owner == win then
          mouse_owner = nil
        end
        needs_redraw = true
      end
    end
  end

  -- What programs see as `multishell` (rom shell.openTab, bg and fg use it).
  api.multishell = {
    getCurrent = function()
      for index, win in ipairs(state.order) do
        if win == current_win then
          return index
        end
      end
      return 0
    end,
    getCount = function() return #state.order end,
    launch = function(env, path, ...)
      local launch_args = table.pack(...)
      local title = fs.getName(path):gsub("%.lua$", "")
      new_window(title, function()
        os.run(env, path, table.unpack(launch_args, 1, launch_args.n))
      end, true)
      return #state.order
    end,
    setFocus = function(index)
      local win = state.order[index]
      if win then
        wm.raise(state, win)
        needs_redraw = true
        return true
      end
      return false
    end,
    getFocus = function()
      local focused = wm.focused(state)
      for index, win in ipairs(state.order) do
        if win == focused then
          return index
        end
      end
      return 0
    end,
    -- The rom shell names its window after the program it runs: app windows keep their
    -- own title, a Terminal shows what runs in it ("Terminal" while it waits).
    setTitle = function(index, title)
      local win = state.order[index]
      if win and not win.is_title_fixed then
        win.base_title = win.base_title or win.title -- e.g. "Terminal 2"
        win.title = title == "shell" and win.base_title or title
        needs_redraw = true
      end
    end,
    getTitle = function(index) return state.order[index] and state.order[index].title end,
  }

  -- Menus -------------------------------------------------------------------

  local function open_popup(items, x, y)
    menu = menus.popup(items, x, y, width, height - 1)
    needs_redraw = true
  end

  local function confirm(question, yes_label, action)
    open_popup({
      { label = question, is_header = true },
      { label = yes_label, action = action },
      { label = "No", action = function() end },
    }, 1, height - 1)
  end

  local open_notices -- defined with the other popups below

  local function shortcut_items()
    local items = {}
    for _, line in ipairs(desktop.SHORTCUTS) do
      items[#items + 1] = { label = line[2], shortcut = line[1], is_disabled = true }
    end
    return items
  end

  local function open_start()
    load_apps()
    local count = #notices.list()
    local footer = {
      { label = "All apps", action = function() api.open("apps", "Apps") end },
      { label = "Get apps", action = function() api.open("apps get", "Get apps") end },
      { label = "Notices (" .. count .. ")", shortcut = "^N",
        action = function() open_notices() end },
      { label = "Keyboard shortcuts", action = function()
        open_popup(shortcut_items(), 1, height - 1)
      end },
      { is_separator = true },
      { label = "Log out", action = function() os.queueEvent(session.LOGOUT_EVENT) end },
      { label = "Restart", action = function()
        confirm("Restart now?", "Yes, restart", os.reboot)
      end },
      { label = "Shut down", action = function()
        confirm("Shut down now?", "Yes, shut down", os.shutdown)
      end },
    }
    menu = menus.start(installed_apps, footer, user_name(), width, height - 1)
    needs_redraw = true
  end

  local function choose(item)
    menu = nil
    needs_redraw = true
    if item and item.action then
      item.action()
    end
  end

  -- Move or size a window with the arrow keys until Enter (keyboard-only players).
  local function start_key_mode(win, kind)
    if win.is_maximised then
      toggle_maximise(win)
    end
    wm.raise(state, win)
    key_mode = { win = win, kind = kind }
    win.status = (kind == "move" and "Moving" or "Sizing") .. ": arrows, Enter when done"
    needs_redraw = true
  end

  local function window_items(win)
    return {
      { label = win.is_minimised and "Restore" or "Minimise", shortcut = "^M",
        action = function()
          if win.is_minimised then
            wm.raise(state, win)
          else
            wm.minimise(state, win)
          end
          needs_redraw = true
        end },
      { label = win.is_maximised and "Restore size" or "Maximise", shortcut = "^Up",
        action = function() toggle_maximise(win) end },
      { label = "Move", action = function() start_key_mode(win, "move") end },
      { label = "Size", action = function() start_key_mode(win, "size") end },
      { is_separator = true },
      { label = "Close", shortcut = "^W", action = function() close(win) end },
    }
  end

  local function desktop_items()
    return {
      { label = "New Terminal", shortcut = "^Enter",
        action = function() api.open(nil, "Terminal") end },
      { label = "Apps", action = function() api.open("apps", "Apps") end },
      { label = "Get apps", action = function() api.open("apps get", "Get apps") end },
      { is_separator = true },
      { label = "Log out", action = function() os.queueEvent(session.LOGOUT_EVENT) end },
    }
  end

  local function clock_items()
    local function set_clock(kind)
      return function()
        config.set(desktop.CLOCK_SETTING, kind)
        needs_redraw = true
      end
    end
    return {
      { label = "Minecraft time " .. taskbar.clock_text("game"), action = set_clock("game") },
      { label = "Server time    " .. taskbar.clock_text("real"), action = set_clock("real") },
    }
  end

  -- The notices with the clock choice on top: one list that works from the keyboard
  -- (Ctrl+N) as well as from the tray.
  local function notice_items()
    local items = clock_items()
    items[#items + 1] = { is_separator = true }
    local problems = {}
    for _, problem in ipairs(notices.problems()) do
      problems[problem.text] = true
    end
    local count = 0
    for _, text in ipairs(notices.list()) do
      items[#items + 1] = { label = (problems[text] and "! " or "* ") .. text,
        is_disabled = true }
      count = count + 1
    end
    if count == 0 then
      items[#items + 1] = { label = "No notices", is_disabled = true }
    end
    return items
  end

  function open_notices()
    toasts.clear(toast_state)
    open_popup(notice_items(), width, height - 1)
  end

  local function hidden_window_items()
    local items = {}
    for _, win in ipairs(state.order) do
      items[#items + 1] = { label = win.title, action = function()
        wm.raise(state, win)
        needs_redraw = true
      end }
    end
    return items
  end

  -- Notices become toasts ------------------------------------------------------

  local function check_notices(is_quiet)
    local now = {}
    local levels = {}
    for _, problem in ipairs(notices.problems()) do
      levels[problem.text] = problem.level
    end
    for _, text in ipairs(notices.list()) do
      now[text] = true
      if not known_notices[text] and not is_quiet then
        toasts.push(toast_state, text, os.clock(), levels[text])
        needs_redraw = true
      end
    end
    known_notices = now
  end

  -- Mouse ---------------------------------------------------------------------

  local function is_double_click(target)
    local now = os.clock()
    local is_double = last_click.target == target and now - last_click.time < DOUBLE_CLICK_SECONDS
    last_click = { target = target, time = is_double and -1 or now }
    return is_double
  end

  local function forward_mouse(win, event, x, y)
    resume(win, table.pack(event[1], event[2], x - win.x + 1, y - win.y))
  end

  local function click_taskbar(button, x)
    local item = taskbar.item_at(bar_items, x)
    if not item then
      return
    end
    if item.target == "start" then
      open_start()
    elseif item.target == "notices" then
      open_notices()
    elseif item.target == "clock" then
      open_popup(clock_items(), item.x, height - 1)
    elseif item.target == "more" then
      open_popup(hidden_window_items(), item.x, height - 1)
    elseif type(item.target) == "table" then
      local win = item.target
      if button == 2 then
        open_popup(window_items(win), item.x, height - 1)
      elseif win == wm.focused(state) then
        wm.minimise(state, win)
      else
        wm.raise(state, win)
      end
    end
    needs_redraw = true
  end

  local function click_window(win, part, button, event, x, y)
    if wm.focused(state) ~= win then
      wm.raise(state, win)
      needs_redraw = true
    end
    if part == "content" then
      mouse_owner = win
      if win.wait_for_key then
        win.is_dead = true
      else
        forward_mouse(win, event, x, y)
      end
    elseif part == "close" then
      close(win)
    elseif part == "minimise" then
      wm.minimise(state, win)
    elseif part == "maximise" then
      toggle_maximise(win)
    elseif part == "resize" then
      drag = { win = win, kind = "resize" }
    elseif button == 2 then
      open_popup(window_items(win), x, y + 1)
    elseif is_double_click(win) then
      toggle_maximise(win)
    else
      drag = { win = win, kind = "move", dx = x - win.x, dy = y - win.y }
    end
    needs_redraw = true
  end

  local function click_desktop(button, x, y)
    local index = icons.index_at(icon_items, x, y)
    needs_redraw = true
    if not index then
      selected_icon = nil
      if button == 2 then
        open_popup(desktop_items(), x, y)
      end
      return
    end
    local app = icon_items[index].app
    selected_icon = index
    if button == 2 then
      open_popup({
        { label = "Open", action = app.action },
        { label = "Remove from desktop", action = function() set_pinned(app.title, false) end },
      }, x, y)
    elseif is_double_click(app) then
      app.action()
    end
  end

  local function click_menu(button, x, y)
    local item = menus.item_at(menu, x, y)
    if item and button == 2 and item.app then
      local app = item.app
      open_popup({
        { label = "Open", action = app.action },
        { label = "Show on the desktop", action = function() set_pinned(app.title, true) end },
      }, x, y)
    elseif item then
      choose(item)
    end
    needs_redraw = true
  end

  local function handle_click(event)
    local button, x, y = event[2], event[3], event[4]
    if menu then
      if menus.contains(menu, x, y) then
        click_menu(button, x, y)
        return
      end
      local was_start = menu.is_start
      menu = nil
      needs_redraw = true
      -- A click outside only closes the menu (the Start button toggles it).
      local item = y == height and taskbar.item_at(bar_items, x)
      if not item or (was_start and item.target == "start") then
        return
      end
    end
    if y == height then
      click_taskbar(button, x)
      return
    end
    if toasts.dismiss_at(toast_state, toast_boxes, x, y) then
      needs_redraw = true
      return
    end
    local win, part = wm.hit(state, x, y)
    if win then
      click_window(win, part, button, event, x, y)
    else
      click_desktop(button, x, y)
    end
  end

  local function handle_mouse(event)
    local name, x, y = event[1], event[3], event[4]
    if name == "mouse_click" then
      handle_click(event)
    elseif name == "mouse_drag" and drag then
      if drag.kind == "move" then
        wm.move(state, drag.win, x - drag.dx, y - drag.dy)
        drag.win.content.reposition(drag.win.x, drag.win.y + 1)
      else
        wm.resize(state, drag.win, x - drag.win.x + 1, y - drag.win.y + 1)
      end
      needs_redraw = true
    elseif name == "mouse_up" and drag then
      apply_geometry(drag.win)
      drag = nil
    elseif name == "mouse_scroll" then
      local win, part = wm.hit(state, x, y)
      if win and part == "content" then
        forward_mouse(win, event, x, y)
      end
    elseif mouse_owner and not mouse_owner.is_dead then
      forward_mouse(mouse_owner, event, x, y)
      if name == "mouse_up" then
        mouse_owner = nil
      end
    end
  end

  -- Keyboard ------------------------------------------------------------------

  -- Ctrl shortcuts; true when the key was one (it then goes to no window).
  local function shortcut(key)
    local focused = wm.focused(state)
    if key == keys.space then
      swallow_char = " "
      if menu and menu.is_start then
        menu = nil
      else
        open_start()
      end
    elseif key == keys.tab then
      local next_win = wm.next_window(state)
      if next_win then
        wm.raise(state, next_win)
      end
    elseif key == keys.enter then
      api.open(nil, "Terminal")
    elseif key == keys.n then
      swallow_char = "n"
      open_notices()
    elseif key == keys.e and focused then
      swallow_char = "e"
      open_popup(window_items(focused), focused.x, focused.y + 1)
    elseif key == keys.w and focused then
      swallow_char = "w"
      close(focused)
    elseif key == keys.m and focused then
      swallow_char = "m"
      wm.minimise(state, focused)
    elseif key == keys.up and focused then
      toggle_maximise(focused)
    elseif key == keys.d then
      swallow_char = "d"
      for _, win in ipairs(state.order) do
        wm.minimise(state, win)
      end
      selected_icon = selected_icon or (#icon_items > 0 and 1 or nil)
    else
      return false
    end
    needs_redraw = true
    return true
  end

  -- Keys on the desktop itself (no window in front): choose an icon.
  local function desktop_key(event)
    if event[1] ~= "key" or #icon_items == 0 then
      return
    end
    local key = event[2]
    if key == keys.down or key == keys.right then
      selected_icon = (selected_icon or 0) % #icon_items + 1
    elseif key == keys.up or key == keys.left then
      selected_icon = ((selected_icon or 1) - 2) % #icon_items + 1
    elseif (key == keys.enter or key == keys.numPadEnter) and selected_icon then
      icon_items[selected_icon].app.action()
    end
    needs_redraw = true
  end

  -- Arrow keys while moving or sizing a window; Enter (or Backspace) finishes.
  local function key_mode_input(event)
    if event[1] ~= "key" then
      return
    end
    local key, win = event[2], key_mode.win
    local dx = (key == keys.right and 1) or (key == keys.left and -1) or 0
    local dy = (key == keys.down and 1) or (key == keys.up and -1) or 0
    if dx ~= 0 or dy ~= 0 then
      if key_mode.kind == "move" then
        wm.move(state, win, win.x + dx, win.y + dy)
        win.content.reposition(win.x, win.y + 1)
      else
        wm.resize(state, win, win.w + dx, win.h + dy)
      end
      needs_redraw = true
    elseif key == keys.enter or key == keys.numPadEnter or key == keys.backspace then
      win.status = nil
      key_mode = nil
      apply_geometry(win)
    end
  end

  local function menu_input(event)
    if event[1] == "key" then
      local result = menus.key(menu, event[2])
      if result == "close" then
        menu = nil
      elseif type(result) == "table" then
        choose(result)
      end
      needs_redraw = true
    elseif event[1] == "char" then
      menus.char(menu, event[2])
      needs_redraw = true
    end
  end

  local function handle_key(event)
    local name, value = event[1], event[2]
    if name == "key" and (value == keys.leftCtrl or value == keys.rightCtrl) then
      is_ctrl_down = true
    elseif name == "key_up" and (value == keys.leftCtrl or value == keys.rightCtrl) then
      is_ctrl_down = false
    elseif name == "key" and is_ctrl_down and shortcut(value) then
      return
    elseif name == "char" then
      is_ctrl_down = false -- chars do not come while Ctrl is held: it was let go unseen
      if swallow_char == value then
        swallow_char = nil
        return
      end
    end
    if name == "key" then
      swallow_char = nil
    end
    if menu then
      menu_input(event)
      return
    end
    if key_mode then
      if key_mode.win.is_dead then
        key_mode = nil
      else
        key_mode_input(event)
        return
      end
    end
    local win = wm.focused(state)
    if not win then
      desktop_key(event)
    elseif win.wait_for_key then
      -- A crashed window closes on a real key, never on Ctrl, Shift or Alt alone.
      if name == "key" and not MODIFIER_KEYS[value] then
        win.is_dead = true
      end
    else
      resume(win, event)
      if #toast_state.items > 0 then
        with_screen(draw_toasts) -- keep toasts on top of what the app drew
      end
    end
  end

  local function handle_resize()
    width, height = native.getSize()
    screen.reposition(1, 1, width, height)
    wm.set_area(state, width, height - 1)
    for _, win in ipairs(state.stack) do
      apply_geometry(win)
    end
    load_apps()
    menu = nil
    needs_redraw = true
  end

  local function tick()
    if toasts.expire(toast_state, os.clock()) then
      needs_redraw = true
    end
    check_notices(false)
    -- Windows behind the front one only show their latest output on a full redraw.
    local visible = 0
    for _, win in ipairs(state.stack) do
      if not win.is_minimised then
        visible = visible + 1
      end
    end
    -- The large clock is part of the backdrop: a new minute repaints it.
    local is_new_minute = backdrop ~= nil and backdrop.clock ~= big_clock_text()
    if visible > 1 or is_new_minute then
      needs_redraw = true
    elseif not needs_redraw then
      with_screen(draw_taskbar) -- just the clock
    end
  end

  -- The loop ------------------------------------------------------------------

  local started = os.epoch("utc")
  running = api
  term.redirect(screen)
  -- Something on screen at once; the apps list and the profile's apps follow.
  redraw()
  load_apps()
  check_notices(true)
  for _, app in ipairs(start_apps or {}) do
    if parent_shell.resolveProgram(app) then
      api.open(app, app)
    end
  end
  needs_redraw = true
  import("log").info("desktop", "ready in %d ms (%d apps opened)", os.epoch("utc") - started,
    #state.order)
  local tick_timer = os.startTimer(TICK_SECONDS)
  local ok, err = pcall(function()
    while true do
      if needs_redraw then
        redraw()
      end
      place_cursor()
      local event = table.pack(os.pullEventRaw())
      local name = event[1]
      if name == "timer" and event[2] == tick_timer then
        tick_timer = os.startTimer(TICK_SECONDS)
        tick()
      elseif INPUT_EVENTS[name] then
        handle_key(event)
      elseif MOUSE_EVENTS[name] then
        handle_mouse(event)
      elseif name == "term_resize" then
        handle_resize() -- each window whose size changed gets its own term_resize
      else
        if name == notices.PROBLEMS_EVENT or name == session.NOTICE_EVENT then
          check_notices(false)
          needs_redraw = true
        end
        -- Everything else (timers, rednet, disks...) goes to every window.
        for _, win in ipairs(state.order) do
          resume(win, event)
        end
      end
      tidy()
    end
  end)
  running = nil
  term.redirect(native)
  if not ok then
    error(err, 0)
  end
end

return desktop

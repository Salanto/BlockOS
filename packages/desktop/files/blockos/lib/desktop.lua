--- The desktop: what a session looks like with the desktop package, on every device.
--
-- A top bar is always on screen: an Apps button, a tab for Home and for each open app,
-- the notice count and the clock. Each app runs in its own window below the bar and
-- keeps running while another is shown. Home greets the user, shows the notices and
-- the shortcuts. Everything works from the keyboard; the mouse is optional:
--
--   Ctrl+Space  Apps (the launcher)      Ctrl+Tab / Ctrl+Right  next tab
--   Ctrl+Enter  new Terminal             Ctrl+Left              previous tab
--   Ctrl+H      Home                     Ctrl+W                 close the app shown
--
-- Programs see a multishell API, so shell.openTab (and `bg`) open new desktop tabs.
-- Logout drops the whole desktop with every app, as before.
-- @module desktop

local config = import("config")
local notices = import("notices")
local ui = import("ui")

local desktop = {}

desktop.ENABLED_SETTING = "blockos.desktop.enabled"
desktop.CLOCK_SETTING = "blockos.desktop.clock"

config.define(desktop.ENABLED_SETTING, {
  description = "Use the desktop (top bar, apps launcher, app switching) on this computer.",
  default = true,
  type = "boolean",
})
config.define(desktop.CLOCK_SETTING, {
  description = "Clock in the top bar: game (Minecraft time) or real (the server's clock).",
  default = "game",
  type = "string",
  roams = true,
})

local SHELL_PROGRAM = "/rom/programs/shell.lua"
local CLOCK_SECONDS = 1
local MAX_TAB_WIDTH = 12
local APPS_LABEL = " Apps "
local HOME_TITLE = "Home"
local APPS_COMMAND = "apps"

local running = nil -- the desktop of the current session (for desktop.open)

-- The session module (loaded when needed: it loads this module itself).
local function session_module()
  return import("session")
end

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

--- Open an app in a new desktop tab (the launcher uses this).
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

--- The clock text for the top bar.
-- @tparam[opt] string kind "game" or "real"
-- @treturn string e.g. "14:05"
function desktop.clock_text(kind)
  local time = kind == "real" and os.time("local") or os.time()
  return textutils.formatTime(time, true)
end

--- Where everything goes on the top bar.
-- @tparam number width
-- @tparam {string...} titles Home first, then each open app.
-- @tparam number right_width Columns kept for the notices and the clock.
-- @treturn {table...} { x, text, target } with target "apps", a tab index (1 = Home)
--   or "more" (tabs that did not fit).
function desktop.bar_layout(width, titles, right_width)
  local items = { { x = 1, text = APPS_LABEL, target = "apps" } }
  local x = #APPS_LABEL + 2
  local limit = width - right_width - 1
  for index, title in ipairs(titles) do
    local text = " " .. ui.fit(title, MAX_TAB_WIDTH) .. " "
    local left = #titles - index
    -- Keep room for "+N" when more tabs follow.
    local reserve = left > 0 and (#tostring(left) + 2) or 0
    if x + #text - 1 > limit - reserve then
      items[#items + 1] = { x = x, text = "+" .. (#titles - index + 1), target = "more" }
      return items
    end
    items[#items + 1] = { x = x, text = text, target = index }
    x = x + #text
  end
  return items
end

-- Event names that go to the app shown, never to the others.
local INPUT_EVENTS = { key = true, key_up = true, char = true, paste = true, terminate = true }
local MOUSE_EVENTS = { mouse_click = true, mouse_drag = true, mouse_up = true,
  mouse_scroll = true }

--- Run the desktop until the session ends (logout drops it).
-- @tparam table parent_shell The shell the session was started from (its path and aliases
--   are copied into every app's shell).
-- @tparam[opt] {string...} start_apps Commands to open at the start (roaming profile).
function desktop.run(parent_shell, start_apps)
  local native = term.current()
  local width, height = native.getSize()
  local tasks = {}
  local shown = 0 -- 0: Home, else an index into tasks
  local current_task = nil -- the task being resumed (multishell.getCurrent)
  local is_ctrl_down = false
  local swallow_char = nil -- the char a shortcut key also produces
  local is_bar_dirty = true
  local bar_items = {}
  local api = {}

  -- Draw on the real screen with the ui helpers (they draw on term.current()).
  local function on_screen(fn)
    local previous = term.redirect(native)
    fn()
    term.redirect(previous)
  end

  local function titles()
    local list = { HOME_TITLE }
    for _, task in ipairs(tasks) do
      list[#list + 1] = task.title
    end
    return list
  end

  local function right_text()
    local count = #notices.list()
    local mark = count > 0 and ("!" .. count .. " ") or ""
    return mark .. desktop.clock_text(config.get(desktop.CLOCK_SETTING)) .. " "
  end

  local function draw_bar()
    on_screen(function()
      local right = right_text()
      ui.fill(1, 1, width, 1, "bar")
      bar_items = desktop.bar_layout(width, titles(), #right)
      for _, item in ipairs(bar_items) do
        local is_shown = item.target == shown + 1
        if item.target == "apps" then
          ui.text_at(item.x, 1, item.text, "selected_text", "selected")
        elseif is_shown then
          ui.text_at(item.x, 1, item.text, "bar", "bar_text")
        else
          ui.text_at(item.x, 1, item.text, "bar_text", "bar")
        end
      end
      local has_problems = #notices.problems() > 0
      local count = #notices.list()
      local x = width - #right + 1
      if count > 0 then
        local mark = "!" .. count
        ui.text_at(x, 1, mark, has_problems and "warn" or "bar_text", "bar")
        x = x + #mark + 1
      end
      ui.text_at(x, 1, desktop.clock_text(config.get(desktop.CLOCK_SETTING)), "bar_text", "bar")
    end)
    is_bar_dirty = false
  end

  local function user_name()
    return blockos and blockos.user and blockos.user.name or "?"
  end

  local HOME_LINES = {
    { "Enter / a", "Apps: everything you can open, and Get apps" },
    { "t", "A Terminal for typing commands" },
    { "Ctrl+Space", "Apps, from anywhere" },
    { "Ctrl+Tab", "Next tab (Ctrl+Left: previous)" },
    { "Ctrl+H", "Back to Home" },
    { "Ctrl+W", "Close the app shown" },
    { "l", "Log out" },
  }

  local function draw_home()
    on_screen(function()
      ui.fill(1, 2, width, height - 1, "bg")
      local name = os.getComputerLabel() or ("Computer #" .. os.getComputerID())
      ui.text_at(2, 3, "Hello, " .. user_name(), "title")
      ui.text_at(2, 4, ui.fit(name, width - 2), "dim")
      local y = 6
      local list = notices.list()
      if #list > 0 then
        ui.text_at(2, y, "Notices", "title")
        y = y + 1
        for _, text in ipairs(list) do
          if y >= height - #HOME_LINES - 1 then
            break
          end
          ui.text_at(2, y, ui.fit(ui.GLYPHS.bullet .. " " .. text, width - 2), "warn")
          y = y + 1
        end
        y = y + 1
      end
      if y + #HOME_LINES <= height then
        for _, line in ipairs(HOME_LINES) do
          ui.text_at(2, y, ui.pad(line[1], 11), "key")
          ui.text_at(14, y, ui.fit(line[2], width - 14), "text")
          y = y + 1
        end
      else
        ui.text_at(2, height, ui.fit("Enter: Apps  t: Terminal  l: Log out", width - 2), "dim")
      end
    end)
  end

  -- Show Home (0) or a task; only the shown task's window is visible.
  local function show(index)
    if index ~= 0 and not tasks[index] then
      index = 0
    end
    for i, task in ipairs(tasks) do
      task.window.setVisible(i == index)
    end
    shown = index
    if index == 0 then
      draw_home()
    end
    is_bar_dirty = true
  end

  local function resume(task, event)
    if task.is_dead then
      return
    end
    if task.filter and event[1] ~= task.filter and event[1] ~= "terminate" then
      return
    end
    local previous_task = current_task
    current_task = task
    local previous = term.redirect(task.terminal)
    local ok, result = coroutine.resume(task.co, table.unpack(event, 1, event.n))
    task.terminal = term.current()
    term.redirect(previous)
    current_task = previous_task
    if not ok then
      -- Keep the error on screen until a key, so a crash can be read.
      task.terminal.setTextColour(colours.red)
      task.terminal.write(" " .. tostring(result))
      task.wait_for_key = true
    elseif coroutine.status(task.co) == "dead" then
      task.is_dead = true
    else
      task.filter = result
    end
  end

  -- Start a task; it is shown when `focus` is true.
  local function start(title, run, focus)
    local window_handle = window.create(native, 1, 2, width, height - 1, false)
    local task = { title = title, window = window_handle, terminal = window_handle }
    task.co = coroutine.create(run)
    tasks[#tasks + 1] = task
    if focus then
      show(#tasks)
    end
    is_bar_dirty = true
    resume(task, table.pack())
    return task
  end

  local function shell_env()
    return setmetatable({ shell = parent_shell, multishell = api.multishell },
      { __index = _G })
  end

  --- Open a command (nil: a Terminal) in a new tab and show it.
  function api.open(command, title, keep_open)
    local words = command and import("app_catalog").words(command) or {}
    title = title or words[1] or "Terminal"
    local task = start(title, function()
      local env = shell_env()
      os.run(env, SHELL_PROGRAM, table.unpack(words))
      if keep_open then
        ui.print("")
        ui.print("Press any key to close", "dim")
        os.pullEvent("key")
      end
    end, true)
    task.is_title_fixed = command ~= nil
    if command then
      task.title = title -- the shell may have renamed it while starting
      is_bar_dirty = true
    end
  end

  local function find_task(title)
    for index, task in ipairs(tasks) do
      if task.title == title and not task.is_dead then
        return index
      end
    end
    return nil
  end

  local function open_apps()
    local index = find_task("Apps")
    if index then
      show(index)
    else
      api.open(APPS_COMMAND, "Apps")
    end
  end

  local function close(index)
    local task = tasks[index]
    if task then
      task.is_dead = true
    end
  end

  -- Drop finished tasks; Home shows when the shown one went.
  local function tidy()
    local kept, new_shown = {}, 0
    for index, task in ipairs(tasks) do
      if not task.is_dead then
        kept[#kept + 1] = task
        if index == shown then
          new_shown = #kept
        end
      end
    end
    if #kept ~= #tasks then
      tasks = kept
      show(new_shown)
    end
  end

  -- What programs see as `multishell` (rom shell.openTab, bg and fg use it).
  api.multishell = {
    getCurrent = function()
      for index, task in ipairs(tasks) do
        if task == current_task then
          return index
        end
      end
      return 0
    end,
    getCount = function() return #tasks end,
    launch = function(env, path, ...)
      local launch_args = table.pack(...)
      local title = fs.getName(path):gsub("%.lua$", "")
      start(title, function()
        os.run(env, path, table.unpack(launch_args, 1, launch_args.n))
      end, false)
      return #tasks
    end,
    setFocus = function(index)
      if tasks[index] then
        show(index)
        return true
      end
      return false
    end,
    getFocus = function() return shown end,
    -- The rom shell names its tab after the program it runs: app tabs keep their own
    -- title, a Terminal shows what runs in it ("Terminal" while it waits).
    setTitle = function(index, title)
      local task = tasks[index]
      if task and not task.is_title_fixed then
        task.title = title == "shell" and "Terminal" or title
        is_bar_dirty = true
      end
    end,
    getTitle = function(index) return tasks[index] and tasks[index].title end,
  }

  local function step(offset)
    local count = #tasks + 1 -- Home counts as a tab
    show((shown + offset) % count)
  end

  -- Ctrl shortcuts; true when the key was one (it then goes to no app).
  local function shortcut(key)
    if not is_ctrl_down then
      return false
    end
    if key == keys.space then
      swallow_char = " "
      open_apps()
    elseif key == keys.tab or key == keys.right then
      step(1)
    elseif key == keys.left then
      step(-1)
    elseif key == keys.enter then
      api.open(nil, "Terminal")
    elseif key == keys.h then
      swallow_char = "h"
      show(0)
    elseif key == keys.w then
      swallow_char = "w"
      close(shown)
    else
      return false
    end
    return true
  end

  local function home_key(event)
    if event[1] == "char" then
      local char = event[2]
      if char == "a" then
        open_apps()
      elseif char == "t" then
        api.open(nil, "Terminal")
      elseif char == "l" then
        os.queueEvent(session_module().LOGOUT_EVENT)
      end
    elseif event[1] == "key" and (event[2] == keys.enter or event[2] == keys.numPadEnter) then
      open_apps()
    end
  end

  local function click_bar(x)
    for _, item in ipairs(bar_items) do
      if x >= item.x and x < item.x + #item.text then
        if item.target == "apps" then
          open_apps()
        elseif item.target == "more" then
          step(1)
        else
          show(item.target - 1)
        end
        return
      end
    end
    if x > width - #right_text() then
      show(0) -- the notices and the clock: Home lists the notices
    end
  end

  local function to_shown(event)
    local task = tasks[shown]
    if not task then
      home_key(event)
      return
    end
    if task.wait_for_key and (event[1] == "key" or event[1] == "mouse_click") then
      task.is_dead = true
      return
    end
    resume(task, event)
  end

  local function handle_mouse(event)
    local y = event[4]
    if y == 1 then
      if event[1] == "mouse_click" then
        click_bar(event[3])
      end
      return
    end
    local moved = table.pack(event[1], event[2], event[3], y - 1)
    if tasks[shown] then
      resume(tasks[shown], moved)
    end
  end

  local function handle_key(event)
    local name = event[1]
    if name == "key" and (event[2] == keys.leftCtrl or event[2] == keys.rightCtrl) then
      is_ctrl_down = true
    elseif name == "key_up" and (event[2] == keys.leftCtrl or event[2] == keys.rightCtrl) then
      is_ctrl_down = false
    elseif name == "key" and shortcut(event[2]) then
      return
    elseif name == "char" then
      is_ctrl_down = false -- chars do not come while Ctrl is held: it was let go unseen
      if swallow_char == event[2] then
        swallow_char = nil
        return
      end
    end
    if name == "key" then
      swallow_char = nil
    end
    to_shown(event)
  end

  local function handle_resize()
    width, height = native.getSize()
    for _, task in ipairs(tasks) do
      task.window.reposition(1, 2, width, height - 1)
    end
    if shown == 0 then
      draw_home()
    end
    is_bar_dirty = true
  end

  local session = import("session")
  running = api
  term.redirect(native)
  show(0)
  for _, app in ipairs(start_apps or {}) do
    if parent_shell.resolveProgram(app) then
      api.open(app, app)
    end
  end
  show(0)
  local clock_timer = os.startTimer(CLOCK_SECONDS)
  local ok, err = pcall(function()
    while true do
      if is_bar_dirty then
        draw_bar()
      end
      if tasks[shown] then
        tasks[shown].window.restoreCursor()
      else
        native.setCursorBlink(false)
      end
      local event = table.pack(os.pullEventRaw())
      local name = event[1]
      if name == "timer" and event[2] == clock_timer then
        clock_timer = os.startTimer(CLOCK_SECONDS)
        is_bar_dirty = true
      elseif INPUT_EVENTS[name] then
        handle_key(event)
      elseif MOUSE_EVENTS[name] then
        handle_mouse(event)
      else
        if name == "term_resize" then
          handle_resize()
        elseif name == notices.PROBLEMS_EVENT or name == session.NOTICE_EVENT then
          is_bar_dirty = true
          if shown == 0 then
            draw_home()
          end
        end
        -- Everything else (timers, rednet, disks...) goes to every app.
        for _, task in ipairs(tasks) do
          resume(task, event)
        end
      end
      tidy()
    end
  end)
  running = nil
  if not ok then
    error(err, 0)
  end
end

return desktop

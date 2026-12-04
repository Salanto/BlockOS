-- Startup of the second emulated computer (#1) in multi-computer specs. Specs start it
-- with `periphemu.create(1, "computer")` (see t.peer in tests/run.lua) and send it Lua
-- source over rednet (protocol "blockos.test.run"); it runs the newest script, with
-- `import` loading modules from the repository copy. A new script replaces the old one.

periphemu.create("top", "modem")
rednet.open("top")

local REPO = "/repo"
local PREFIX = "/peer-sandbox"

local function new_import()
  local loaded = {}
  local function import(name)
    if loaded[name] ~= nil then
      return loaded[name]
    end
    for _, package_name in ipairs(fs.list(REPO .. "/packages")) do
      local path = REPO .. "/packages/" .. package_name .. "/files/blockos/lib/" .. name .. ".lua"
      if fs.exists(path) then
        local env = setmetatable({ import = import }, { __index = _G })
        loaded[name] = assert(loadfile(path, "t", env))()
        if name == "paths" then
          loaded[name].prefix = PREFIX
        end
        return loaded[name]
      end
    end
    error("module not found: " .. name, 2)
  end
  return import
end

local current, filter, owner = nil, nil, nil
while true do
  local event = table.pack(os.pullEventRaw())
  if event[1] == "rednet_message" and event[4] == "blockos.test.run" then
    if fs.exists(PREFIX) then
      fs.delete(PREFIX)
    end
    local env = setmetatable({ import = new_import() }, { __index = _G })
    local chunk, load_error = load(event[3], "=peer script", "t", env)
    current, filter, owner = nil, nil, event[2]
    local answer = tostring(load_error)
    if chunk then
      -- Run the script up to its first wait before saying it started, so whatever it
      -- sets up (a server, a hosted name) is there when the spec goes on.
      current = coroutine.create(chunk)
      local ok, result = coroutine.resume(current)
      if not ok then
        answer, current = tostring(result), nil
      else
        answer, filter = "started", result
        if coroutine.status(current) == "dead" then
          current = nil
        end
      end
    end
    rednet.send(owner, answer, "blockos.test.ack")
    event = nil
  end
  if event and current and (filter == nil or filter == event[1]) then
    local ok, result = coroutine.resume(current, table.unpack(event, 1, event.n))
    if not ok then
      -- The spec that sent the script can read this with t.peer_error().
      rednet.send(owner, tostring(result), "blockos.test.error")
      current = nil
    elseif coroutine.status(current) == "dead" then
      current = nil
    else
      filter = result
    end
  end
end

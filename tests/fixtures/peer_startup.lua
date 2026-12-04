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

local current, filter = nil, nil
while true do
  local event = table.pack(os.pullEventRaw())
  if event[1] == "rednet_message" and event[4] == "blockos.test.run" then
    if fs.exists(PREFIX) then
      fs.delete(PREFIX)
    end
    local env = setmetatable({ import = new_import() }, { __index = _G })
    local chunk, load_error = load(event[3], "=peer script", "t", env)
    current, filter = chunk and coroutine.create(chunk) or nil, nil
    rednet.send(event[2], chunk and "started" or tostring(load_error), "blockos.test.ack")
    event = { n = 0 }
  end
  if current and (filter == nil or filter == event[1]) then
    local ok, result = coroutine.resume(current, table.unpack(event, 1, event.n))
    if not ok or coroutine.status(current) == "dead" then
      current = nil
    else
      filter = result
    end
  end
end

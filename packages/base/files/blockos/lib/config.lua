--- Settings: CC's `settings` API under `blockos.*` names, with defaults defined in code.
-- @module config

local paths = import("paths")

local config = {}

--- Declare a setting and its default (CC shows the description in `set`).
-- @tparam string name e.g. "blockos.log.max_size"
-- @tparam table options { description, default?, type? }
function config.define(name, options)
  settings.define(name, {
    description = options.description,
    default = options.default,
    type = options.type,
  })
end

--- @tparam string name
-- @return The value, or the default.
function config.get(name)
  return settings.get(name)
end

--- Set and save a setting.
-- @tparam string name
-- @param value
-- @treturn[1] true
-- @treturn[2] nil
-- @treturn[2] string error message
function config.set(name, value)
  settings.set(name, value)
  if not settings.save(paths.top(".settings")) then
    return nil, "could not save the settings (is the disk full?)"
  end
  return true
end

return config

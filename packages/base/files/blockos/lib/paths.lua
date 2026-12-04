--- Where BlockOS keeps its files. Every path goes through here, so tests can move the
-- whole tree into a sandbox by setting `paths.prefix`.
-- @module paths

local paths = {}

--- Put in front of every path ("" on a real computer, the sandbox in tests).
paths.prefix = ""

--- A path below the prefix.
-- @tparam string relative e.g. "etc/blockos/crashes"
-- @treturn string
function paths.top(relative)
  return fs.combine(paths.prefix, relative)
end

--- The installed tree.
function paths.root()
  return paths.top("blockos")
end

--- Where services are defined.
function paths.services()
  return paths.top("blockos/services")
end

--- BlockOS's own state (small files, written atomically).
function paths.state(name)
  return paths.top("etc/blockos/" .. name)
end

--- The system log.
function paths.log()
  return paths.top("var/log/blockos.log")
end

return paths

--- Package source backed by a BlockOS package server (protocol "blockos.pkg").
--
-- Implements the same interface as the sources in pkg.lua (describe, index,
-- fetch), so `pkg` can install and update from a server like from a disk.
-- @module pkg_remote

local config = import("config")
local rpc = import("rpc")

local pkg_remote = {}

pkg_remote.PROTOCOL = "blockos.pkg"
pkg_remote.SERVICE_TYPE = "pkg"

local FETCH_TIMEOUT = 10

--- Managing a package server from anywhere (pkgserver, pkg-server-tools): the
-- arguments of each operation. overview and label take none. Changes need a domain
-- admin in a domain; without one the server is open.
pkg_remote.MANAGE_ARGS = {
  rule_set = {
    name = { type = "string", max = 32 },
    groups = { type = "table", optional = true }, -- none or empty: public
  },
  remove = { name = { type = "string", max = 32 } },
  move = { name = { type = "string", max = 32 }, place = { type = "string", max = 32 } },
  storage_set = { storage = { type = "string", max = 16 } }, -- "computer" or "disks"
  import = { from = { type = "string", max = 16 }, tag = { type = "string", optional = true,
    max = 32 } }, -- from: "latest", "tag" or "disk" (a package disk in the server's drive)
}
-- Only programs use this module, so an expired login may ask for the password.

config.define("blockos.pkg.server", {
  description = "Package server to use by default (hostname). Empty: GitHub releases.",
  type = "string",
})

--- A source reading from the package server with this computer ID.
-- @tparam number server_id
-- @tparam[opt] string label Name shown to the user.
-- @treturn table
function pkg_remote.source(server_id, label)
  local source = {}

  function source.describe()
    return "package server " .. (label or ("#" .. server_id))
  end

  function source.index()
    return rpc.call(server_id, pkg_remote.PROTOCOL, "index", nil, { relogin = true })
  end

  function source.fetch(name)
    return rpc.call(server_id, pkg_remote.PROTOCOL, "fetch", { name = name },
      { timeout = FETCH_TIMEOUT, relogin = true })
  end

  return source
end

--- Find a package server.
--
-- With a name, it is resolved like any hostname. Without one: the
-- blockos.pkg.server setting, then the domain's "pkg" service record, then any
-- server answering rednet.lookup (computers without a domain; costs a
-- broadcast and about two seconds, only when nothing else is configured).
-- @tparam[opt] string name
-- @treturn[1] number Computer ID.
-- @treturn[1] string Label for messages.
-- @treturn[2] nil
-- @treturn[2] string error message
function pkg_remote.find_server(name)
  local net = blockos and blockos.net
  if not net then
    return nil, "the net service is not running"
  end
  name = name or config.get("blockos.pkg.server")
  if name and name ~= "" then
    local id = net.resolve(name)
    if not id then
      return nil, "cannot find package server " .. name
    end
    return id, name
  end

  local found, label = import("discovery").find(pkg_remote.SERVICE_TYPE, pkg_remote.PROTOCOL)
  if found then
    return found, label
  end
  return nil, "no package server found: register one with 'domain dns add pkg <host>' "
    .. "or set blockos.pkg.server"
end

local function is_joined()
  local found, domain = pcall(import, "domain")
  return found and domain.is_joined()
end

--- The source to use when nobody asked for one (pkg, computer roles, the apps launcher).
--
-- In a domain that is the domain's package server and nothing else: what computers
-- install is what the admins put on it, and GitHub is only used on request (pkg
-- --github or --tag). Without a domain: a package server if one is found, else GitHub.
-- @treturn[1] table A source (describe, index, fetch).
-- @treturn[2] nil
-- @treturn[2] string error message
function pkg_remote.default_source()
  local id, label = pkg_remote.find_server()
  if id then
    return pkg_remote.source(id, label)
  end
  if is_joined() then
    return nil, "no package server found in the domain (install pkg-server on a computer); "
      .. "GitHub only on request: --github"
  end
  return import("pkg").github_source()
end

--- Upload a package file to a server (needs a domain admin login).
-- @tparam number server_id
-- @tparam string raw The .pkg file contents.
function pkg_remote.publish(server_id, raw)
  return rpc.call(server_id, pkg_remote.PROTOCOL, "publish", { raw = raw },
    { timeout = FETCH_TIMEOUT, relogin = true })
end

return pkg_remote

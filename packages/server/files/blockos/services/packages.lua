-- packages service: serves the server's package store (blockos.pkg) to every computer.
local domain = import("domain")
local pkg = import("pkg")
local pkg_store = import("pkg_store")
local rpc = import("rpc")

-- Admins only: the caller's token is checked with the domain, like any other service.
local function require_admin(ctx)
  local user, err = domain.validate(ctx.token)
  if not user then
    return nil, err
  end
  if not user.is_admin then
    return nil, "only admins may do that"
  end
  return true
end

return {
  name = "packages",
  description = "Serves the package store to the domain's computers",
  run = function(ctx)
    local index = pkg_store.index()
    local count = 0
    for _ in pairs(index.packages) do
      count = count + 1
    end
    ctx.log.info("serving %d packages (release %s)", count, tostring(index.version))
    rpc.serve(pkg.PROTOCOL, pkg_store.handlers(require_admin))
  end,
}

-- pkg-server service: serves the packages stored on this computer's drives
-- (protocol "blockos.pkg"). It registers itself as the domain's "pkg" service
-- record at start, so other computers find it. With disks preferred
-- (`blockos.pkg_server.storage`) it also moves packages off the computer whenever a
-- disk has room, and warns while it cannot.

--- Seconds between storage checks when no drive event comes (a disk may also fill up
-- through another program, e.g. pkgserver import).
local STORAGE_CHECK_SECONDS = 60

-- Drives and disks coming and going (wired-modem drives raise peripheral events).
local DRIVE_EVENTS = {
  disk = true,
  disk_eject = true,
  peripheral = true,
  peripheral_detach = true,
}

local function watch_storage(ctx, repo)
  local said = nil
  while true do
    local moved, problem = repo.check_storage()
    if moved > 0 then
      ctx.log.info("moved %d package(s) from the computer to disks", moved)
    end
    if problem and problem ~= said then
      ctx.log.warn("%s", problem)
    end
    said = problem
    local timer = os.startTimer(STORAGE_CHECK_SECONDS)
    local event, value
    repeat
      event, value = os.pullEvent()
    until DRIVE_EVENTS[event] or (event == "timer" and value == timer)
  end
end

local function run(ctx)
  local repo = import("repo")
  local rpc = import("rpc")
  local count = 0
  for _ in pairs(repo.scan()) do
    count = count + 1
  end
  ctx.log.info("serving %d packages from %d drives (%s first)", count, #repo.roots(),
    repo.prefers_disks() and "disks" or "computer")

  -- Findable as the domain's "pkg" record, and by rednet name without a domain
  -- (several package servers may run: each hosts its own hostname).
  local pkg_remote = import("pkg_remote")
  local hostname = import("net").self_name()
  local ok, err = import("discovery").advertise(pkg_remote.SERVICE_TYPE, pkg_remote.PROTOCOL,
    hostname)
  if not ok then
    ctx.log.warn("could not register the pkg service record: %s", tostring(err))
  end
  parallel.waitForAny(
    function() rpc.serve(pkg_remote.PROTOCOL, repo.handlers()) end,
    function() watch_storage(ctx, repo) end
  )
end

return {
  name = "pkg-server",
  description = "Serves packages to other computers",
  after = { "net", "domain-client" },
  restart = "on-failure",
  run = run,
}

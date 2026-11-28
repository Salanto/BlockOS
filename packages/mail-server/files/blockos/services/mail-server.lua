-- mail-server service: keeps the domain's mailboxes on attached disk drives and serves
-- the mail protocol (see mail_protocol, mail_server). The disks are its own: every
-- blank floppy (no label, no files) is claimed at start and whenever one is put in,
-- labelled MAIL-1, MAIL-2, ..., and disks with anything else on them are left alone.
-- A full disk spills over to the next one.

-- How often to look again for a domain or a disk (a disk being put in is an event).
local RECHECK_SECONDS = 30

-- Drives and disks coming and going (wired-modem drives raise peripheral events).
local DRIVE_EVENTS = {
  disk = true,
  peripheral = true,
}

local function wait_for_drive_event()
  local timer = os.startTimer(RECHECK_SECONDS)
  local event, value
  repeat
    event, value = os.pullEvent()
  until DRIVE_EVENTS[event] or (event == "timer" and value == timer)
end

local function claim(ctx, store)
  local claimed = store.claim()
  if claimed > 0 then
    ctx.log.info("claimed %d blank disk(s) for mail", claimed)
  end
end

-- Wait until the computer is in a domain and has a mail disk, with a notice saying
-- what is missing (installs by computer roles can't ask anyone).
local function wait_until_ready(ctx, store)
  local requirements = import("requirements")
  local notices = import("notices")
  local said = nil
  while true do
    claim(ctx, store)
    local missing = nil
    if not requirements.is_met("domain") then
      missing = "The mail server needs a domain: join one or run dcpromo"
    elseif not store.has_place() then
      missing = "The mail server needs an empty floppy disk in a disk drive"
    end
    if not missing then
      notices.clear("mail_server")
      return
    end
    if missing ~= said then
      ctx.log.warn("%s", missing)
      notices.set("mail_server", missing, "warn")
      said = missing
    end
    wait_for_drive_event()
  end
end

-- Claim blank disks put in while the server runs.
local function keep_claiming(ctx, store)
  while true do
    wait_for_drive_event()
    claim(ctx, store)
  end
end

local function run(ctx)
  local rpc = import("rpc")
  local mail_protocol = import("mail_protocol")
  local mail_server = import("mail_server")
  local store = import("diskstore").open(mail_server.FOLDER,
    { prefixes = { mail_server.LABEL_PREFIX } })

  wait_until_ready(ctx, store)
  local ok, err = import("discovery").advertise(mail_protocol.SERVICE_TYPE, mail_protocol.PROTOCOL)
  if not ok then
    ctx.log.warn("could not register the mail service record: %s", tostring(err))
  end
  local free, places = store.free()
  ctx.log.info("mailboxes on %d disk(s), %d bytes free", places, free)
  parallel.waitForAny(
    function() rpc.serve(mail_protocol.PROTOCOL, mail_server.handlers(store)) end,
    function() keep_claiming(ctx, store) end
  )
end

return {
  name = "mail-server",
  description = "Keeps the domain's mailboxes on disk drives",
  after = { "net", "domain-client" },
  restart = "on-failure",
  run = run,
}

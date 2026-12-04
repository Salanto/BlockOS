-- alerts service: the alerts hub. Takes alerts from every computer of the domain,
-- delivers them to the channels (Discord) and answers the admins' channel settings.
-- What it knows (channels, active alerts, history, the delivery queue) is saved, so a
-- restart forgets neither open problems nor alerts waiting to go out.
local alerts = import("alerts")
local alerts_hub = import("alerts_hub")
local domain = import("domain")
local fsx = import("fsx")
local paths = import("paths")
local rpc = import("rpc")

local WAKE = "blockos_alerts_wake"

local function handlers(hub, save)
  local function admin(ctx)
    local user, err = domain.validate(ctx.token)
    if not user then
      return nil, err
    end
    if not user.is_admin then
      return nil, "only admins may change the alert channels"
    end
    return user
  end
  local function admin_op(name, fn)
    return rpc.handler(alerts.OPS[name], function(ctx, args)
      local ok, err = admin(ctx)
      if not ok then
        return nil, err
      end
      local result, fn_error = fn(args)
      if result then
        save()
      end
      return result, fn_error
    end)
  end
  return {
    list = rpc.handler(alerts.OPS.list, function(ctx)
      local user, err = domain.validate(ctx.token)
      if not user then
        return nil, err
      end
      local channels = {}
      for name, channel in pairs(hub.channels) do
        -- Webhook addresses are secrets of a sort: never handed out.
        channels[#channels + 1] = { name = name, kind = channel.kind,
          min_level = channel.min_level or "warn", sources = channel.sources }
      end
      table.sort(channels, function(a, b) return a.name < b.name end)
      return { channels = channels, active = hub.active_list(), history = hub.history }
    end),
    channel_set = admin_op("channel_set", function(args)
      return hub.channel_set(args.name, args)
    end),
    channel_del = admin_op("channel_del", function(args)
      return hub.channel_del(args.name)
    end),
    test = admin_op("test", function(args)
      return hub.test(args.name)
    end),
  }
end

return {
  name = "alerts",
  description = "Sends the domain's alerts to Discord and other channels",
  run = function(ctx)
    local state_path = paths.state("alerts")
    local hub = alerts_hub.new(fsx.read_table(state_path))
    local function save()
      if not pcall(fsx.write_table, state_path, hub.state()) then
        ctx.log.error("could not save the alerts (is the disk full?)")
      end
    end
    blockos.spawn("alerts requests", function()
      rpc.serve(alerts.PROTOCOL, handlers(hub, save))
    end)
    blockos.spawn("alerts delivery", function()
      while true do
        if #hub.queue > 0 then
          local before = #hub.queue
          local sent = hub.deliver()
          if sent > 0 or #hub.queue ~= before then
            save()
          end
        end
        local timer = os.startTimer(#hub.queue > 0 and 5 or 60)
        repeat
          local event, id = os.pullEvent()
        until event == WAKE or (event == "timer" and id == timer)
      end
    end)
    while true do
      local _, _, message, protocol = os.pullEvent("rednet_message")
      local alert = protocol == alerts.PROTOCOL and alerts.parse(message)
      if alert and hub.raise(alert) then
        save()
        os.queueEvent(WAKE)
      end
    end
  end,
}

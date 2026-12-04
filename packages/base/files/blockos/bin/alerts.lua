-- alerts: what needs attention, and where alerts go.
--
--   alerts                                   open problems and recent alerts
--   alerts channels                          where alerts go (no webhook addresses)
--   alerts channel add <name> <webhook url> [info|warn|error] [source...]
--                                            a Discord channel (admins); default warn
--   alerts channel remove <name>             (admins)
--   alerts test <name>                       send a test alert to a channel (admins)
--   alerts send <level> <title...>           raise an alert yourself (source "manual")

local args = { ... }
local alerts = import("alerts")
local domain = import("domain")
local rpc = import("rpc")

local function fail(message)
  printError(tostring(message))
end

local function call(op, call_args)
  local membership = domain.membership()
  if not membership then
    return nil, "this computer is not in a domain"
  end
  return rpc.call(membership.server_id, alerts.PROTOCOL, op, call_args or {}, { timeout = 10 })
end

local function line(alert)
  local when = alert.time and os.date("!%m-%d %H:%M", math.floor(alert.time)) or ""
  return string.format("%s %-5s %s%s", when, alert.level, alert.title,
    alert.host and (" (" .. alert.host .. ")") or "")
end

local command = args[1]
if command == nil then
  local result, err = call("list")
  if not result then
    return fail(err)
  end
  print("Open problems:")
  if #result.active == 0 then
    print("  none")
  end
  for _, alert in ipairs(result.active) do
    print("  " .. line(alert))
  end
  print("Recent alerts:")
  for index = #result.history, math.max(1, #result.history - 9), -1 do
    print("  " .. line(result.history[index]))
  end
elseif command == "channels" then
  local result, err = call("list")
  if not result then
    return fail(err)
  end
  for _, channel in ipairs(result.channels) do
    print(string.format("%-12s %-8s from %s%s", channel.name, channel.kind, channel.min_level,
      channel.sources and (", only " .. table.concat(channel.sources, " ")) or ""))
  end
elseif command == "channel" and args[2] == "add" and args[3] and args[4] then
  local level, sources = args[5], nil
  if args[6] then
    sources = { table.unpack(args, 6) }
  end
  local ok, err = call("channel_set", { name = args[3], kind = "discord", url = args[4],
    min_level = level, sources = sources })
  if not ok then
    return fail(err)
  end
  print("Channel " .. args[3] .. " added. Try it: alerts test " .. args[3])
elseif command == "channel" and args[2] == "remove" and args[3] then
  local ok, err = call("channel_del", { name = args[3] })
  if not ok then
    return fail(err)
  end
  print("Channel " .. args[3] .. " removed.")
elseif command == "test" and args[2] then
  local ok, err = call("test", { name = args[2] })
  if not ok then
    return fail(err)
  end
  print("Sent. Check the channel.")
elseif command == "send" and args[2] and args[3] then
  local ok, err = alerts.raise({ source = "manual", level = args[2],
    title = table.concat(args, " ", 3) })
  if not ok then
    return fail(err)
  end
  print("Raised.")
else
  print("Usage: alerts [channels | channel add <name> <url> [level] [source...]")
  print("  | channel remove <name> | test <name> | send <level> <title...>]")
end

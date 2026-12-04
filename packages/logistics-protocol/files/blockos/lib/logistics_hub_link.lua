--- HubLink: how a node reaches its hub, wherever it is. One place decides between the
-- controller on this computer (called directly) and the controller on another computer
-- (rpc, protocol logistics_client.PROTOCOL). Without a controller there are no other
-- nodes to send items to, so there is nothing to ask.
-- Callers use the same operation names and arguments as the rpc handlers.
-- @module logistics_hub_link

local logistics_client = import("logistics_client")

local logistics_hub_link = {}

--- What the link looks up and calls; tests replace these.
logistics_hub_link.env = {
  service = function(name)
    return import("services").get(name)
  end,
  rpc_call = function(id, op, args, options)
    return import("rpc").call(id, logistics_client.PROTOCOL, op, args, options)
  end,
}

-- Direct calls on a hub in this computer, by operation (the handlers' arguments).
local DIRECT = {
  deposit = function(hub, args)
    return hub.deposit(args.node, args.items)
  end,
}

--- Create the link of a node.
-- @tparam table node The logistics node (its controller_id says where a remote controller is).
-- @treturn table link { call(op, args, options) -> result | nil, err, has_controller() }
function logistics_hub_link.new(node)
  local env = logistics_hub_link.env
  local link = {}

  --- Is there a controller to ask (here or elsewhere)?
  function link.has_controller()
    return env.service("logistics.controller") ~= nil or node.controller_id ~= nil
  end

  --- Call an operation of the hub.
  -- @tparam string op
  -- @tparam table args
  -- @tparam[opt] table options rpc options (retries, timeout) for a remote controller
  function link.call(op, args, options)
    local direct = DIRECT[op]
    if not direct then
      error("the hub link has no operation " .. tostring(op), 2)
    end
    local controller = env.service("logistics.controller")
    if controller then
      return direct(controller, args)
    end
    if node.controller_id then
      return env.rpc_call(node.controller_id, op, args, options)
    end
    return nil, "no controller to ask"
  end

  return link
end

return logistics_hub_link

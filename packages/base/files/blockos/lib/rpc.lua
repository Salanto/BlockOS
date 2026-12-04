--- Request/response calls between computers, on rednet.
--
-- Rednet carries the messages (wire envelopes) but has no request/response, so this adds
-- only what is missing: matching an answer to its request, timeouts and retries, and a
-- server that handles each request in its own task.
--
-- Every request runs once. A retry resends the same request id; the server remembers
-- what it ran for a while, so a repeat that arrives while the first copy runs is dropped
-- (its answer is on the way) and a repeat of a finished one gets the same answer again.
-- A lost answer never makes anything happen twice.
--
-- Waiting for an answer is like `sleep`: other events that reach the calling coroutine
-- meanwhile are not seen by it. A service that must not miss events makes its calls
-- from a task of its own (blockos.spawn).
-- @module rpc

local wire = import("wire")

local rpc = {}

rpc.DEFAULT_TIMEOUT = 3
rpc.DEFAULT_RETRIES = 1
--- How long a server remembers a request it ran, and how many it keeps.
rpc.REMEMBER_SECONDS = 120
rpc.MAX_REMEMBERED = 200

--- Credentials sent with every call: function() -> token?, computer_token?. The domain
-- client sets it (the logged-in user's session, this computer's token).
rpc.credentials = function()
  return nil, nil
end

local request_counter = 0

local function new_request_id()
  request_counter = request_counter + 1
  return string.format("%d-%d-%d", os.getComputerID(), request_counter,
    math.random(0, 999999))
end

--- A handler with an argument schema: its args are checked before it runs.
-- @tparam table schema A wire schema for the args.
-- @tparam function fn function(ctx, args) -> result | nil, err
-- @treturn table handler
function rpc.handler(schema, fn)
  return { schema = schema, run = fn }
end

local function wait_for_answer(request_id, protocol, timeout)
  local timer = os.startTimer(timeout)
  while true do
    local event, a, b, c = os.pullEvent()
    if event == "timer" and a == timer then
      return nil
    end
    if event == "rednet_message" and c == protocol then
      local response = wire.parse(b, "response")
      if response and response.reply_to == request_id then
        os.cancelTimer(timer)
        return response
      end
    end
  end
end

--- Call an operation on another computer and wait for the answer.
-- @tparam number id The server's computer ID.
-- @tparam string protocol e.g. "blockos.domain"
-- @tparam string op
-- @param[opt] args Any serialisable value.
-- @tparam[opt] table options { timeout, retries, token }
-- @return[1] The result (true when the handler returned nothing).
-- @treturn[2] nil
-- @treturn[2] string error message
function rpc.call(id, protocol, op, args, options)
  options = options or {}
  local timeout = options.timeout or rpc.DEFAULT_TIMEOUT
  local attempts = 1 + (options.retries or rpc.DEFAULT_RETRIES)
  local token, computer_token = rpc.credentials()
  local request = wire.request(new_request_id(), op, args, options.token or token,
    computer_token)
  for _ = 1, attempts do
    rednet.send(id, request, protocol)
    local response = wait_for_answer(request.id, protocol, timeout)
    if response then
      if not response.ok then
        return nil, tostring(response.error)
      end
      if response.result == nil then
        return true
      end
      return response.result
    end
  end
  return nil, "no answer from computer #" .. tostring(id)
end

-- Run one request's handler and build its response.
local function answer(handlers, ctx, request)
  local handler = handlers[request.op]
  if not handler then
    return wire.response(request.id, false, "unknown operation: " .. tostring(request.op))
  end
  local run = handler
  if type(handler) == "table" then
    local ok, problem = wire.validate(request.args or {}, handler.schema)
    if not ok then
      return wire.response(request.id, false, "bad request: " .. problem)
    end
    run = handler.run
  end
  local ok, result, err = pcall(run, ctx, request.args or {})
  if not ok then
    return wire.response(request.id, false, "the server failed: " .. tostring(result))
  end
  if result == nil then
    return wire.response(request.id, false, tostring(err or "failed"))
  end
  return wire.response(request.id, true, result)
end

--- Serve a protocol until the task is stopped.
-- @tparam string protocol
-- @tparam table handlers [op] = function(ctx, args) | rpc.handler(schema, fn). ctx is
--   { sender, op, token?, computer_token? }.
-- @tparam[opt] table options { spawn = function(name, fn) } (default blockos.spawn)
function rpc.serve(protocol, handlers, options)
  options = options or {}
  local spawn = options.spawn or (blockos and blockos.spawn)
  if not spawn then
    error("rpc.serve needs a scheduler (blockos.spawn)", 2)
  end
  local remembered, order = {}, {}

  local function forget_old()
    local now = os.clock()
    while #order > 0 do
      local oldest = remembered[order[1]]
      local is_old = oldest and oldest.response and now - oldest.time > rpc.REMEMBER_SECONDS
      if not (is_old or #order > rpc.MAX_REMEMBERED) then
        break
      end
      remembered[table.remove(order, 1)] = nil
    end
  end

  while true do
    local _, sender, message, received_protocol = os.pullEvent("rednet_message")
    local request = received_protocol == protocol and wire.parse(message, "request")
    if request then
      local key = sender .. "/" .. request.id
      local seen = remembered[key]
      if seen and seen.response then
        rednet.send(sender, seen.response, protocol) -- a repeat of a finished request
      elseif not seen then
        local entry = { time = os.clock() }
        remembered[key] = entry
        order[#order + 1] = key
        forget_old()
        local ctx = { sender = sender, op = request.op, token = request.token,
          computer_token = request.computer_token }
        spawn(protocol .. " " .. tostring(request.op), function()
          entry.response = answer(handlers, ctx, request)
          entry.time = os.clock()
          rednet.send(sender, entry.response, protocol)
        end)
      end
    end
  end
end

return rpc

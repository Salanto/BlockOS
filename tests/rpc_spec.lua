-- Messages and calls between computers.
return function(t)
  t.it("messages are checked against their envelope and schema", function()
    local wire = t.fresh_import()("wire")
    local schema = { item = { type = "string", max = 8 }, count = { type = "number", min = 0 } }
    t.ok(wire.parse(wire.event("changed", { item = "iron", count = 3 }), "event", schema))
    local _, err = wire.parse(wire.event("changed", { item = "iron" }), "event", schema)
    t.eq(err, "count is missing")
    _, err = wire.parse(wire.event("changed", { item = "a long name", count = 1 }), "event",
      schema)
    t.eq(err, "item is longer than 8")
    t.ok(not wire.parse({ v = 99, kind = "event", topic = "x" }, "event"), "newer versions drop")
    t.ok(not wire.parse("hello", "event"))
  end)

  -- A server and a client on this computer, in one scheduler (rednet delivers a message
  -- sent to this computer's own ID locally).
  local function with_server(import, handlers, client)
    local tasks = import("scheduler").new()
    local rpc = import("rpc")
    local server = tasks.spawn("server", function()
      rpc.serve("blockos.test", handlers, { spawn = tasks.spawn })
    end)
    local results
    tasks.spawn("client", function()
      results = table.pack(client(rpc, os.getComputerID()))
      tasks.stop(server)
    end)
    tasks.run()
    return table.unpack(results, 1, results.n)
  end

  t.it("a call gets the handler's result, error or a schema complaint", function()
    local import = t.fresh_import()
    local rpc = import("rpc")
    local handlers = {
      add = rpc.handler({ a = "number", b = "number" }, function(_, args)
        return args.a + args.b
      end),
      fail = function() return nil, "not today" end,
      crash = function() error("boom", 0) end,
      whoami = function(ctx) return { sender = ctx.sender, token = ctx.token } end,
    }
    local results = with_server(import, handlers, function(client, id)
      local list = {}
      list.sum = client.call(id, "blockos.test", "add", { a = 2, b = 3 })
      list.fail = select(2, client.call(id, "blockos.test", "fail"))
      list.crash = select(2, client.call(id, "blockos.test", "crash"))
      list.bad = select(2, client.call(id, "blockos.test", "add", { a = 1 }))
      list.unknown = select(2, client.call(id, "blockos.test", "nope"))
      list.who = client.call(id, "blockos.test", "whoami", nil, { token = "abc" })
      return list
    end)
    t.eq(results.sum, 5)
    t.eq(results.fail, "not today")
    t.ok(results.crash:find("boom"), results.crash)
    t.eq(results.bad, "bad request: b is missing")
    t.eq(results.unknown, "unknown operation: nope")
    t.eq(results.who.sender, os.getComputerID())
    t.eq(results.who.token, "abc")
  end)

  t.it("a request retried after a lost answer runs only once", function()
    local import = t.fresh_import()
    local runs = 0
    local handlers = {
      slow = function()
        runs = runs + 1
        sleep(0.5) -- longer than the first wait: the client sends the request again
        return runs
      end,
    }
    local answer = with_server(import, handlers, function(client, id)
      return client.call(id, "blockos.test", "slow", nil, { timeout = 0.3, retries = 2 })
    end)
    t.eq(answer, 1)
    t.eq(runs, 1, "the retry did not run the handler again")
  end)

  t.it("a repeat of a finished request gets the same answer", function()
    local import = t.fresh_import()
    local wire = import("wire")
    local runs = 0
    local answers = with_server(import, { count = function()
      runs = runs + 1
      return runs
    end }, function(_, id)
      local request = wire.request("same-id", "count")
      local list = {}
      for index = 1, 2 do
        rednet.send(id, request, "blockos.test")
        repeat
          local _, _, message = os.pullEvent("rednet_message")
          local response = wire.parse(message, "response")
          if response then
            list[index] = response.result
          end
        until list[index]
      end
      return list
    end)
    t.eq(runs, 1)
    t.eq(answers[1], 1)
    t.eq(answers[2], 1)
  end)

  t.it("two computers call each other over a modem", function()
    t.peer([[
      local tasks = import("scheduler").new()
      local rpc = import("rpc")
      tasks.spawn("server", function()
        rpc.serve("blockos.test.peer", {
          echo = function(ctx, args) return { text = args.text, from = os.getComputerID() } end,
        }, { spawn = tasks.spawn })
      end)
      tasks.run()
    ]])
    local rpc = t.fresh_import()("rpc")
    local big = string.rep("0123456789", 5000) -- a package-sized message
    local answer, err = rpc.call(1, "blockos.test.peer", "echo", { text = big }, { timeout = 5 })
    t.ok(answer, err)
    t.eq(answer.from, 1)
    t.eq(#answer.text, #big)
  end)
end

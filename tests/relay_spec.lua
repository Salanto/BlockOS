-- The rednet relay: which messages go on, to which channel, once.
return function(t)
  t.it("a message on the repeat channel goes on to its recipient's channel, once", function()
    local relay = t.fresh_import()("relay")
    local seen = {}
    local message = { nMessageID = 42, nRecipient = 70005, nSender = 3, message = "hi" }
    t.eq(relay.route(65533, message, seen, 0), 70005 % 65500, "the id channel, as rednet")
    t.eq(relay.route(65533, message, seen, 1), nil, "seen: not again")
    t.eq(relay.route(65533, message, seen, 31), 5, "after 30 s it may pass again")
    local broadcast = { nMessageID = 7, nRecipient = 65535, message = "all" }
    t.eq(relay.route(65533, broadcast, seen, 0), 65535, "broadcasts stay broadcasts")
    t.eq(relay.route(12, { nMessageID = 8, nRecipient = 1 }, seen, 0), nil,
      "only the repeat channel")
    t.eq(relay.route(65533, "not rednet", seen, 0), nil)
    t.eq(relay.route(65533, { nMessageID = 0 / 0, nRecipient = 1 }, seen, 0), nil, "NaN ids")
    relay.prune(seen, 100)
    t.eq(next(seen), nil, "old ids are forgotten")
  end)

  t.it("it relays between modems open for rednet and says whether that connects anything",
    function()
      local relay = t.fresh_import()("relay")
      local wireless = { top = true }
      local api = {
        getNames = function() return { "top", "back", "left" } end,
        getType = function(name)
          return (name == "top" or name == "back") and "modem" or "drive"
        end,
        call = function(name) return wireless[name] == true end,
      }
      local open = rednet.isOpen
      rednet.isOpen = function(name) return name == "top" or name == "back" end
      local modems, is_useful = relay.modems(api)
      rednet.isOpen = function(name) return name == "top" end
      local alone, alone_useful = relay.modems(api)
      rednet.isOpen = open
      t.eq(table.concat(modems, ","), "back,top")
      t.ok(is_useful, "wired and wireless")
      t.eq(#alone, 1, "a closed modem (a storage cable) is left out")
      t.ok(not alone_useful)
    end)
end

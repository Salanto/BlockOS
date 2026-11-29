-- The gps-host package: positions, the modem it answers from, and the GPS answer itself.
return function(t)
  t.it("positions are three numbers, typed with spaces or commas", function()
    local gps_host = t.fresh_import()("gps_host")
    local pos = assert(gps_host.parse("120 64 -340"))
    t.eq(pos.x, 120)
    t.eq(pos.z, -340)
    t.eq(gps_host.format(assert(gps_host.parse("1, 2.5, 3"))), "1 2.5 3")
    t.ok(not gps_host.parse("1 2"), "two numbers are not a position")
    t.ok(not gps_host.parse("a b c"))
    local config = { get = function() return "5 6 7" end }
    t.eq(gps_host.position(config).y, 6)
    t.eq(gps_host.position({ get = function() return nil end }), nil)
  end)

  t.it("only a wireless modem on the computer answers (a wired one has no distance)",
    function()
      local gps_host = t.fresh_import()("gps_host")
      local api = {
        getType = function(side) return (side == "left" or side == "top") and "modem" or nil end,
        call = function(side, method)
          assert(method == "isWireless")
          return side == "top"
        end,
      }
      t.eq(gps_host.find_modem(api), "top")
      t.eq(gps_host.find_modem({ getType = function() return nil end }), nil)
    end)

  t.it("a PING heard on our modem gets { x, y, z } on its reply channel", function()
    local gps_host = t.fresh_import()("gps_host")
    local sent = {}
    local function transmit(side, channel, reply, payload)
      sent[#sent + 1] = { side = side, channel = channel, reply = reply, payload = payload }
    end
    local pos = { x = 1, y = 70, z = -3 }
    local ping = { side = "top", channel = 65534, reply_channel = 65534, body = "PING",
      distance = 12 }
    t.ok(gps_host.answer(ping, "top", pos, transmit))
    t.eq(sent[1].channel, 65534, "on the requester's reply channel")
    t.eq(sent[1].reply, 65534, "from the GPS channel")
    t.eq(table.concat(sent[1].payload, ","), "1,70,-3")
    t.eq(#sent[1].payload, 3, "exactly three numbers, as gps.locate checks")
    local wired = { side = "top", channel = 65534, reply_channel = 65534, body = "PING" }
    t.ok(not gps_host.answer(wired, "top", pos, transmit), "no distance: not answered")
    local other = { side = "top", channel = 1, reply_channel = 1, body = "PING", distance = 3 }
    t.ok(not gps_host.answer(other, "top", pos, transmit), "another channel")
    t.eq(#sent, 1)
  end)
  t.it("the self-check: every answer's distance against the settings, one host is enough",
    function()
      local gps_host = t.fresh_import()("gps_host")
      local set = { x = -91, y = 65, z = 59 }
      -- The four hosts of the cluster, gps01 with its height mistyped (57, not 67).
      local right = { { x = -94, y = 65, z = 59, distance = 3 },
        { x = -94, y = 65, z = 62, distance = math.sqrt(18) } }
      local result, rows = gps_host.check(set, right)
      t.eq(result, "ok", "measured distances fit the settings")
      t.eq(#rows, 2)
      t.eq((gps_host.check(set, { right[1] })), "ok", "one other host is enough")
      t.eq((gps_host.check(set, {})), "unchecked", "nobody answered")
      -- gps01 says -91 57 62 but really stands at -91 67 62: measured sqrt(4 + 9).
      local typo = { x = -91, y = 57, z = 62, distance = math.sqrt(13) }
      local with_typo = { right[1], right[2], typo }
      result, rows = gps_host.check(set, with_typo)
      t.eq(result, "off")
      local text = gps_host.off_text(set, rows)
      t.ok(text:find("1 of 3", 1, true), text)
      t.ok(text:find("set to -91 57 62", 1, true), "names the wrong host: " .. text)
      local all_off = { { x = 0, y = 65, z = 59, distance = 50 }, { x = 5, y = 65, z = 59,
        distance = 60 } }
      rows = select(2, gps_host.check(set, all_off))
      t.ok(gps_host.off_text(set, rows):find("This host's setting is probably wrong", 1, true))
    end)

  t.it("check: every answer against the distance it should have, worst first", function()
    local gps_host = t.fresh_import()("gps_host")
    local set = { x = 0, y = 64, z = 0 }
    local rows = gps_host.compare(set, {
      { x = 3, y = 64, z = 4, distance = 5 },       -- right
      { x = 0, y = 70, z = 0, distance = 9 },       -- says 6 away, the modem measured 9
    })
    t.eq(rows[1].y, 70, "the one that is off comes first")
    t.eq(rows[1].expected, 6)
    t.eq(rows[1].gap, 3)
    t.eq(rows[2].gap, 0)
  end)
end

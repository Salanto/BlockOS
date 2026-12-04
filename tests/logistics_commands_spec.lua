-- The logistics tool's helpers: inventory cards, the move log, the Storage list.
return function(t)
  local IRON = "minecraft:iron_ingot"

  t.it("an inventory card suggests a label and builds a filter from the contents", function()
    local tool = t.fresh_import()("logistics_tool")
    local mostly_iron = { total = 100, kinds = 2, items = {
      { item = IRON, label = "Iron Ingot", count = 90 },
      { item = "minecraft:gold_ingot", label = "Gold Ingot", count = 10 } } }
    t.eq(tool.suggest_label(mostly_iron), "Iron Ingot", "the main item")
    local create = { total = 30, kinds = 3, items = {
      { item = "create:zinc_ingot", label = "Zinc Ingot", count = 10 },
      { item = "create:brass_ingot", label = "Brass Ingot", count = 10 },
      { item = "create:andesite_alloy", label = "Andesite Alloy", count = 10 } } }
    t.eq(tool.suggest_label(create), "create items", "one mod")
    t.eq(tool.suggest_label({ total = 0, items = {} }), nil)
    t.ok(tool.describe_contents(mostly_iron):find("90 Iron Ingot, 10 Gold Ingot", 1, true))
    t.eq(tool.describe_contents({ items = {} }), "Empty.")
    t.ok(tool.describe_contents(create, 1):find("+2 more", 1, true))
    local filter = tool.filter_from({ { item = IRON }, { item = "minecraft:gold_ingot" },
      { mod = "create" } }, { [1] = true, [3] = true })
    t.eq(table.concat(filter, " "), IRON .. " create:*")
  end)
  t.it("the move log says when, where and why", function()
    local import = t.fresh_import()
    import("roles").env.is_joined = function() return false end
    import("logistics_alarms").env.broadcast = function() end
    local hub = import("logistics_hub").new({ config = {}, save = function() return true end })
    local PINK = "minecraft:pink_dye"
    hub.update("storage-color", { totals = { [PINK] = { count = 5, label = "Pink Dye" } },
      poll_seconds = 1000, blocks = {
        { handle = "chest_1", label = "Pink Dye", role = "storage" },
        { handle = "chest_2", label = "spare", role = "storage", filter = { PINK } },
        { handle = "chest_3", label = "input", role = "input" } },
      moves = {
        { from = "chest_1", to = "chest_2", item = PINK, count = 5 },
        { from = "chest_3", to = "chest_2", item = PINK, count = 2 } } }, {})
    t.eq(hub.moves[1].why, "into its filtered chest")
    t.eq(hub.moves[2].why, "sorted from an input")
    t.ok(hub.moves[1].at, "with the time")
    local line = import("logistics_tool").describe_move(hub.moves[1])
    t.ok(line:find("5 Pink Dye  storage-color: Pink Dye -> spare (into its filtered chest)",
      1, true), line)
  end)
  t.it("the Storage list says what a chest is in 8 characters, pairing included", function()
    local tool = t.fresh_import()("logistics_tool")
    t.eq(tool.role_text({ role = "port", port = "paired" }), "port ok")
    t.eq(tool.role_text({ role = "port", port = "pairing" }), "pairing")
    t.eq(tool.role_text({ role = "output", pos = { x = 1, y = 2, z = 3 } }), "depot")
    t.eq(tool.role_text({ role = "storage" }), "storage")
    for _, text in ipairs({ "port ok", "pairing", "depot", "storage", "input", "output", "ignore" }) do
      t.ok(#text <= 8, text)
    end
  end)
end

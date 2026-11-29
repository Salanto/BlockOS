-- logistics-agent service: the workbench (see logistics_bench). A crafty turtle with a
-- chest above (inbox) and below (outbox), both on its logistics node's storage network
-- with the role "machine": whenever the inbox holds a complete set for a taught pattern,
-- the turtle crafts it into the outbox. The node's crafter does the rest.

-- Seconds between looks into the inbox.
local ROUND_SECONDS = 1

local function run(ctx)
  local fsx = import("fsx")
  local notices = import("notices")
  local logistics_bench = import("logistics_bench")
  local path = import("paths").top(logistics_bench.FILE)

  local recipes, read_at = {}, nil
  -- Read the patterns again whenever `bench teach` or `bench forget` changed them.
  local function load()
    local modified = fs.exists(path) and fs.attributes(path).modified or 0
    if modified ~= read_at then
      recipes = fs.exists(path) and fsx.read_table(path) or {}
      read_at = modified
    end
  end

  while true do
    load()
    local inbox = peripheral.wrap("top")
    if not (inbox and inbox.list) then
      notices.set("bench", "Workbench: no chest above this turtle (its inbox)", "warn")
    elseif next(recipes) == nil then
      notices.set("bench", "Workbench: no patterns yet (lay one out and run 'bench teach')")
    else
      notices.clear("bench")
      local ok, output, made = pcall(logistics_bench.round, turtle, inbox, recipes)
      if not ok then
        ctx.log.warn("workbench: %s", tostring(output))
      elseif output then
        ctx.log.info("crafted %d %s", made, output)
      elseif made then
        ctx.log.warn("workbench: %s", tostring(made))
      end
    end
    sleep(ROUND_SECONDS)
  end
end

return {
  name = "logistics-agent",
  description = "Workbench: crafts grid recipes from the chest above into the chest below",
  after = {},
  restart = "on-failure",
  -- Only crafty turtles can craft.
  condition = function()
    return blockos.device.kind() == "turtle" and turtle ~= nil and turtle.craft ~= nil
  end,
  run = run,
}

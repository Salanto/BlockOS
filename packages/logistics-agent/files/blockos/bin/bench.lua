-- bench: the workbench's grid recipes (package logistics-agent, on a crafty turtle).
--
--   bench list            the patterns this turtle crafts
--   bench teach           lay one set out on the 3x3 grid (slots 1-3, 5-7, 9-11), then run
--                         this: the turtle crafts it once, keeps the pattern and drops the
--                         result into the chest below
--   bench forget <item>   drop a pattern
--
-- Then teach the node the recipe by example (logistics recipe <item> teach on the node),
-- putting the ingredients into the chest above this turtle.

local args = { ... }
local ui = blockos.ui
local fsx = import("fsx")
local logistics_bench = import("logistics_bench")
local path = import("paths").top(logistics_bench.FILE)

local function load()
  return fs.exists(path) and fsx.read_table(path) or {}
end

local function save(recipes)
  local ok, err = pcall(fsx.write_table, path, recipes)
  if not ok then
    ui.print("Could not save the patterns: " .. tostring(err), "error")
  end
  return ok
end

local function usage()
  print("Usage: bench list | teach | forget <item>")
end

local command = args[1] or "list"
if command == "list" then
  local recipes = load()
  ui.title("Workbench patterns")
  local outputs = {}
  for output in pairs(recipes) do
    outputs[#outputs + 1] = output
  end
  table.sort(outputs)
  if #outputs == 0 then
    ui.print("None yet: lay out one set on the grid and run 'bench teach'.", "dim")
  end
  for _, output in ipairs(outputs) do
    local recipe = recipes[output]
    local parts = {}
    for item, count in pairs(logistics_bench.needs(recipe.pattern)) do
      parts[#parts + 1] = count .. " " .. (item:match(":(.*)") or item)
    end
    table.sort(parts)
    ui.print(string.format("%d %s <- %s", recipe.makes or 1, recipe.label or output,
      table.concat(parts, ", ")))
  end
elseif command == "teach" then
  if not (turtle and turtle.craft) then
    ui.print("This needs a crafty turtle (a turtle with a crafting table).", "error")
    return
  end
  local recipe, err = logistics_bench.teach(turtle)
  if not recipe then
    ui.print(err, "error")
    return
  end
  local recipes = load()
  recipes[recipe.output] = { pattern = recipe.pattern, makes = recipe.makes,
    label = recipe.label }
  if save(recipes) then
    ui.print(string.format("Learned: %d %s. The result went into the chest below.",
      recipe.makes, recipe.label or recipe.output), "ok")
  end
elseif command == "forget" and args[2] then
  local recipes = load()
  local found = nil
  for output, recipe in pairs(recipes) do
    local name = (recipe.label or output):lower()
    if output == args[2] or name:find(args[2]:lower(), 1, true) then
      found = output
    end
  end
  if not found then
    ui.print("No pattern for " .. args[2] .. ".", "error")
    return
  end
  recipes[found] = nil
  if save(recipes) then
    ui.print("Forgot " .. found .. ".", "ok")
  end
else
  usage()
end

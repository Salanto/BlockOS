--- Recipes known machines make without any setup: the built-in part of the recipe library.
--
-- A group of furnaces, blast furnaces or smokers (logistics_scan.LAYOUTS gives their kind and
-- slots) makes these at once. The hub's library may add more for a kind or replace one, and a
-- recipe taught on the node wins over both. One run is a batch of 8: one coal smelts 8 items in
-- all three machines (a furnace takes 10 s an item, the other two 5 s).
--
-- Checked against the Minecraft wiki (Java 1.20.1: Smelting, Blast Furnace, Smoker). A
-- result made from several inputs (glass from sand or red sand, ingots from ores or raw ores)
-- is listed once, from its most common input: recipes are kept by the item they make.
-- @module logistics_known

local logistics_known = {}

--- The fuel every built-in recipe burns, and how many items one smelts.
logistics_known.FUEL = "minecraft:coal"
logistics_known.PER_FUEL = 8

-- Seconds one item takes, by kind.
local SECONDS = { ["@smelt"] = 10, ["@blast"] = 5, ["@smoke"] = 5 }

-- Input -> result.
local ORES = {
  ["minecraft:raw_iron"] = "minecraft:iron_ingot",
  ["minecraft:raw_copper"] = "minecraft:copper_ingot",
  ["minecraft:raw_gold"] = "minecraft:gold_ingot",
  ["minecraft:ancient_debris"] = "minecraft:netherite_scrap",
}
local FOOD = {
  ["minecraft:beef"] = "minecraft:cooked_beef",
  ["minecraft:porkchop"] = "minecraft:cooked_porkchop",
  ["minecraft:chicken"] = "minecraft:cooked_chicken",
  ["minecraft:mutton"] = "minecraft:cooked_mutton",
  ["minecraft:rabbit"] = "minecraft:cooked_rabbit",
  ["minecraft:cod"] = "minecraft:cooked_cod",
  ["minecraft:salmon"] = "minecraft:cooked_salmon",
  ["minecraft:potato"] = "minecraft:baked_potato",
  ["minecraft:kelp"] = "minecraft:dried_kelp",
}
local FURNACE_ONLY = {
  ["minecraft:sand"] = "minecraft:glass",
  ["minecraft:cobblestone"] = "minecraft:stone",
  ["minecraft:stone"] = "minecraft:smooth_stone",
  ["minecraft:clay_ball"] = "minecraft:brick",
  ["minecraft:netherrack"] = "minecraft:nether_brick",
  ["minecraft:cactus"] = "minecraft:green_dye",
  ["minecraft:wet_sponge"] = "minecraft:sponge",
}

-- Which tables each kind smelts: a blast furnace only ores, a smoker only food.
local KINDS = {
  ["@smelt"] = { ORES, FOOD, FURNACE_ONLY },
  ["@blast"] = { ORES },
  ["@smoke"] = { FOOD },
}

--- The built-in recipes of a kind, in library form.
-- @tparam string kind e.g. "@smelt"
-- @treturn {table...} { item, makes, kind, inputs = { [item] = count }, timeout }, by item
function logistics_known.recipes(kind)
  local list = {}
  local per = logistics_known.PER_FUEL
  for _, tbl in ipairs(KINDS[kind] or {}) do
    for input, result in pairs(tbl) do
      list[#list + 1] = { item = result, makes = per, kind = kind,
        inputs = { [input] = per, [logistics_known.FUEL] = 1 },
        -- Room for a slow round: three times what a batch takes.
        timeout = 3 * per * SECONDS[kind] }
    end
  end
  table.sort(list, function(a, b) return a.item < b.item end)
  return list
end

return logistics_known

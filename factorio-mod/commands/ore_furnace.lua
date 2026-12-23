-- Where an ore she holds is smelted (factorio-ai docs/game_principles.md P16: "Ore a helper
-- holds as surplus goes where that ore is smelted"). The surplus put-away
-- (upkeep_surplus.lua) puts an ore she keeps none of into its store or surplus chest; with
-- neither within reach it goes into the nearest furnace that smelts that ore now -- its
-- recipe (the one it runs, else the one it ran last) takes the ore, or its input already
-- holds it -- and whose input takes some more (never a furnace that never ran: the other
-- ore in a drill-fed furnace standing empty would stop its drill), not a controller-owned
-- one and not held off.
local base_map = require("commands.base_map")
local Regs = require("commands.upkeep_feed_regs")
local Need = require("commands.upkeep_feed_need")

local M = {}

-- Whether furnace `e` smelts `item`: its input holds it, or its recipe takes it -- the one
-- it runs, else the one it ran last (upkeep_feed_need.recipe_of: an idle furnace starving
-- for this ore is its best target, a furnace that never ran is none).
local function smelts(e, item)
  local input = e.get_inventory(defines.inventory.crafter_input)
  if input and input.get_item_count(item) > 0 then
    return true
  end
  local recipe = Need.recipe_of(e)
  if not recipe then
    return false
  end
  for _, ingredient in pairs(recipe.ingredients) do
    if ingredient.name == item then
      return true
    end
  end
  return false
end

-- How many of `item` the input of furnace `e` takes now (0 when it has none).
function M.room(e, item)
  local input = e.get_inventory(defines.inventory.crafter_input)
  return input and input.get_insertable_count(item) or 0
end

-- The nearest furnace of c's force within `radius` of `pos` that smelts the ore `item`
-- now and takes some of it (module header); `skip(e)` true leaves a furnace out (the
-- caller's back-off). Returns the furnace or nil.
function M.nearest(c, item, pos, radius, skip)
  return base_map.nearest(c.entity.surface, pos, radius, "furnace", c.entity.force, function(e)
    return not Regs.own(e) and not skip(e) and M.room(e, item) > 0 and smelts(e, item)
  end)
end

return M

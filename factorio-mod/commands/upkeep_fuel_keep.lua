-- How much coal and wood she keeps (factorio-ai P4, P8, P14); above it her surplus put-away
-- (commands/upkeep_surplus.lua) takes them to their chests at the coal belt's start.
-- - Coal: while any burner is fed by hand (commands/upkeep_hand.lua lists one served within
--   its KEEP_TICKS) she carries as much as the fetch brings (upkeep_fetch.CARRY_SHARE) and
--   none of it is put away; once every burner is fed by belt she keeps COAL_KEEP_STACKS.
-- - Wood: WOOD_KEEP (for the wooden chests and small poles she crafts) until the base map
--   shows a production of both -- an assembler making each --, then none: her wood rides the
--   coal belts.
local base_map = require("commands.base_map")
local Hand = require("commands.upkeep_hand")

local M = {}

M.COAL_KEEP_STACKS = 2
-- wood she keeps for her own crafts while no production makes the chests and small poles
-- (factorio-ai carry_limits mirrors it)
M.WOOD_KEEP = 200
M.WOOD_PRODUCTS = { "wooden-chest", "small-electric-pole" }

-- Whether an assembler of her force on her surface makes every one of `products`.
local function made_by_assemblers(c, products)
  local made = {}
  local mine = { surface = c.entity.surface, force = c.entity.force, type = "assembling-machine" }
  for _, e in ipairs(base_map.find(mine)) do
    local recipe = e.get_recipe()
    if recipe then
      made[recipe.name] = true
    end
  end
  for _, p in ipairs(products) do
    if not made[p] then
      return false
    end
  end
  return true
end

-- The wood she keeps (module header).
function M.wood_keep(c)
  return made_by_assemblers(c, M.WOOD_PRODUCTS) and 0 or M.WOOD_KEEP
end

-- The coal she keeps, or nil while she feeds burners by hand (none put away then).
function M.coal_keep(cid)
  if #Hand.status(cid) > 0 then
    return nil
  end
  return M.COAL_KEEP_STACKS * prototypes.item.coal.stack_size
end

-- The keep of the fuel `item` (coal or wood) in items, or nil while none of it is put away.
function M.keep(cid, c, item)
  if item == "wood" then
    return M.wood_keep(c)
  end
  return M.coal_keep(cid)
end

return M

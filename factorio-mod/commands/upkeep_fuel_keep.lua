-- How much coal and wood she keeps (factorio-ai P4, P8, P14); above it her surplus put-away
-- (commands/upkeep_surplus.lua) takes them to their chests at the coal belt's start.
-- - Coal: while any burner is fed by hand (commands/upkeep_hand.lua lists one served within
--   its KEEP_TICKS) she carries as much as the fetch brings (upkeep_fetch.CARRY_SHARE) and
--   none of it is put away; once every burner is fed by belt she keeps COAL_KEEP_STACKS.
-- - Neither while her base is started again by hand (upkeep_dark_book.restarting).
-- - Wood: WOOD_STOCK in her stock and WOOD_KEEP as the put-away's ceiling (below) -- for the
--   small poles she crafts -- until the mall makes them -- an assembler of
--   her force on her surface set to the small pole's recipe that has made one or stands on the
--   electric network (a recipe set on an unpowered machine makes nothing) --, then none
--   (Zdendys's answer B: the stock is for the poles; once the mall makes them, no stock): the
--   wood she clears while building goes into the pole cell's wood chest, else a surplus chest
--   of fuel (surplus_target.wood_rank), and she fells trees on purpose only for that chest
--   (upkeep_side_feed).
local base_map = require("commands.base_map")
local Hand = require("commands.upkeep_hand")
local Dark = require("commands.upkeep_dark_book")

local M = {}

M.COAL_KEEP_STACKS = 2
-- her wood stock for the small poles while the mall makes none (upkeep_carry tops it up to this;
-- factorio-ai carry_limits mirrors it), and the put-away's ceiling: only wood above WOOD_KEEP is
-- put away (upkeep_surplus, down to 70 % of a stack below it) -- the band between the two keeps
-- her from fetching and putting away the same wood (the wood she clears while building)
M.WOOD_STOCK = 100
M.WOOD_KEEP = 2 * M.WOOD_STOCK
M.POLE_RECIPE = "small-electric-pole"

-- Whether an assembler of her force on her surface makes the small poles (module header).
function M.mall_makes_poles(c)
  local mine = { surface = c.entity.surface, force = c.entity.force, type = "assembling-machine" }
  for _, e in ipairs(base_map.find(mine)) do
    local recipe = e.get_recipe()
    if
      recipe
      and recipe.name == M.POLE_RECIPE
      and (e.products_finished > 0 or e.is_connected_to_electric_network())
    then
      return true
    end
  end
  return false
end

-- The wood she keeps (module header); a companion gone or not yet valid keeps WOOD_KEEP.
function M.wood_keep(c)
  if not (c and c.entity and c.entity.valid) then
    return M.WOOD_KEEP
  end
  return M.mall_makes_poles(c) and 0 or M.WOOD_KEEP
end

-- The coal she keeps, or nil while she feeds burners by hand (none put away then).
function M.coal_keep(cid)
  if #Hand.status(cid) > 0 then
    return nil
  end
  return M.COAL_KEEP_STACKS * prototypes.item.coal.stack_size
end

-- The keep of the fuel `item` (coal or wood) in items, or nil while none of it is put away --
-- none while her base is started again by hand (upkeep_dark_book.restarting: its boilers and coal
-- drills need what she holds).
function M.keep(cid, c, item)
  if c and c.entity and c.entity.valid and Dark.restarting(c.entity.surface.index) then
    return nil
  end
  if item == "wood" then
    return M.wood_keep(c)
  end
  return M.coal_keep(cid)
end

return M

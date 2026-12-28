-- How much coal and wood she keeps (factorio-ai P4, P8, P14); above it her surplus put-away
-- (commands/upkeep_surplus.lua) takes them to their chests at the coal belt's start.
-- - Coal: while the base is fed by hand (upkeep_hand.hand_mode) she carries as much as the fetch
--   brings (upkeep_fetch.CARRY_SHARE) and none of it is put away; once every burner is fed by
--   belt she keeps as much as of any material (upkeep_need.MATERIAL_STACKS).
-- - Neither while her base is started again by hand (upkeep_dark_book.restarting).
-- - Wood: one stack (WOOD_STOCK) is carried before a walk to put it away (`keep`). Her own stock of it
--   (`wood_keep`) is the same, for the small poles she crafts, until the mall makes them -- an assembler of
--   her force on her surface set to the small pole's recipe that has made one or stands on the
--   electric network (a recipe set on an unpowered machine makes nothing) --, then none
--   (Zdendys's answer B: the stock is for the poles; once the mall makes them, no stock): the
--   wood she clears while building goes into the pole cell's wood chest, else a surplus chest
--   of fuel (surplus_target.wood_rank), and she fells trees on purpose only for that chest
--   (upkeep_side_feed).
local base_map = require("commands.base_map")
local Hand = require("commands.upkeep_hand")
local Dark = require("commands.upkeep_dark_book")
local Need = require("commands.upkeep_need")

local M = {}

-- her wood stock for the small poles while the mall makes none: upkeep_carry tops it up to this from
-- below half of it, only wood above it is put away (upkeep_surplus, down to 70) -- a deposit ends
-- above the top-up's start, so the same wood is never fetched and put away in turn
M.WOOD_STOCK = 100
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

-- The wood she keeps (module header); a companion gone or not yet valid keeps WOOD_STOCK.
function M.wood_keep(c)
  if not (c and c.entity and c.entity.valid) then
    return M.WOOD_STOCK
  end
  return M.mall_makes_poles(c) and 0 or M.WOOD_STOCK
end

-- The coal she keeps, or nil while the base is fed by hand (none put away then).
function M.coal_keep(c)
  if Hand.hand_mode(c.entity.surface) then
    return nil
  end
  return Need.MATERIAL_STACKS * prototypes.item.coal.stack_size
end

-- The keep of the fuel `item` (coal or wood) in items, or nil while none of it is put away --
-- none while her base is started again by hand (upkeep_dark_book.restarting: its boilers and coal
-- drills need what she holds).
function M.keep(c, item)
  if c and c.entity and c.entity.valid and Dark.restarting(c.entity.surface.index) then
    return nil
  end
  if item == "wood" then
    return M.WOOD_STOCK
  end
  return M.coal_keep(c)
end

return M

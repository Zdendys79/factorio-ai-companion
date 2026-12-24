-- Items on the ground picked up as she passes (Zdendys: "nothing may lie on the ground,
-- everything is stored in chests or inventories; tidying is like felling trees -- when
-- I walk past an item on the ground, I pick it up").
--
-- M.take is the one way a lying item gets into her inventory: what lies near her as she
-- walks (commands/walk_tick.lua) or clears a backline's spot (commands/nest_backline_fell.lua), both
-- by M.pick_near, a clearing's loose item (commands/clearing.lua) and what /fac_item_pick asks for
-- (commands/item.lua). Each caller reports the gain itself (commands/inventory_watch.lua).
--
-- The game's own picking (picking_state) reaches only item_pickup_distance (1 tile) and
-- picks nothing 1 tile off her walk, so the walk picks what lies within PICK_R of her itself.
-- Everything that fits, whatever she holds or lacks and over any stock limit (Zdendys:
-- a full inventory then makes new requests to free it, and those may take precedence --
-- her surplus goes into stores: commands/upkeep_surplus.lua, factorio-ai's overflow
-- relief).
local M = {}

M.PICK_R = 2 -- tiles round her: the same reach as the walk's tree clearing
M.PICK_MAX = 8 -- item-entities picked per pass at most (a big spill: over passes)

-- The lying `item_entity` taken into `inventory`: what does not fit stays on the ground.
-- @return number, boolean how many pieces went in, whether nothing of it lies there any more
function M.take(inventory, item_entity)
  local stack = item_entity.stack
  local lying = stack.count
  local moved = inventory.insert(stack)
  if moved >= lying then
    item_entity.destroy()
    return moved, true
  end
  if moved > 0 then
    stack.count = lying - moved
  end
  return moved, false
end

-- Pick up to PICK_MAX item-entities within PICK_R of character `e`; returns how many
-- items went into her inventory.
function M.pick_near(e)
  local inv = e.get_main_inventory()
  if not inv then
    return 0
  end
  local moved_total, seen = 0, 0
  local items = e.surface.find_entities_filtered {
    position = e.position,
    radius = M.PICK_R,
    type = "item-entity",
  }
  for _, it in ipairs(items) do
    if seen >= M.PICK_MAX then
      break
    end
    if it.valid and it.stack and it.stack.valid_for_read then
      seen = seen + 1
      moved_total = moved_total + M.take(inv, it)
    end
  end
  return moved_total
end

return M

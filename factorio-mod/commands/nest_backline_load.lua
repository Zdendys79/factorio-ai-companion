-- The magazines a clearing's backline still takes (factorio-ai docs/combat.md 3.5; P28).
--
-- Why: the lure waits until every turret of the backline holds its magazines, and a backline that is to fire
-- more than it was planned for is loaded with more while its members carry them.
-- What:
-- - lacks(order, rec, each): the magazines the standing backline turret `rec` of order.placed lacks of `each`
--   (none: one inside the nest, one to be moved, one left where it stands, one gone);
-- - left(order, each): member -> the magazines she still loads until every backline turret of hers holds
--   `each`: those not placed yet, and what the placed ones lack.
-- - held(e, ammo): the magazines `ammo` a member's body `e` holds: her main inventory and her ammo slots.
local M = {}

function M.held(e, ammo)
  local slots = e.get_inventory(defines.inventory.character_ammo)
  return e.get_main_inventory().get_item_count(ammo) + (slots and slots.get_item_count(ammo) or 0)
end

function M.lacks(order, rec, each)
  local spot = rec.spot and order.backline.spots[rec.spot]
  if not rec.turret.valid or (spot and spot.forward) or rec.move or rec.left then
    return 0
  end
  return math.max(0, each - rec.turret.get_item_count(order.backline.ammo))
end

function M.left(order, each)
  local magazines, placed = {}, {}
  local function add(cid, count)
    magazines[cid] = (magazines[cid] or 0) + count
  end
  for _, rec in ipairs(order.placed or {}) do
    placed[rec.spot or 0] = true
    add(rec.placer, M.lacks(order, rec, each))
  end
  for i, spot in ipairs(order.backline.spots) do
    if not (placed[i] or spot.forward) then
      add(spot.placer, each)
    end
  end
  return magazines
end

return M

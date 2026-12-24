-- The magazines a clearing's backline still takes (factorio-ai docs/combat.md 3.5; P28).
--
-- Why: the lure waits until every turret of the backline holds its magazines, and a backline that is to fire
-- more than it was planned for is loaded with more while its members carry them.
-- What:
-- - stands(order, rec, also): whether the record `rec` of order.placed is a standing backline turret: none is
--   one gone, one to be moved, one left where it stands nearer the nest (counted too with `also` "left"),
--   one inside the nest (with `also` "forward");
-- - lacks(order, rec, each): the magazines the standing backline turret `rec` of order.placed lacks of `each`
--   (any other record: none);
-- - left(order, each): member -> the magazines she still loads until every backline turret of hers holds
--   `each`: those not placed yet, and what the placed ones lack.
local M = {}

-- Whether the placed record `rec` of `order` is a standing backline turret; `also`, a field of a record's or
-- a spot's: one the caller counts beside them.
function M.stands(order, rec, also)
  local spot = rec.spot and order.backline and order.backline.spots[rec.spot] -- (none: one adopted)
  local forward = spot ~= nil and spot.forward == true
  return rec.turret.valid
    and not rec.move
    and (not rec.left or also == "left")
    and (not forward or also == "forward")
end

function M.lacks(order, rec, each)
  if not M.stands(order, rec) then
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

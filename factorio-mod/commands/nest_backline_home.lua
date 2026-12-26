-- Where the members of a clearing's fight come back to while a worm reaches the home behind their backline
-- (factorio-ai docs/combat.md 3.5; P28: a worm is fought on the move or by grenades, never stood under).
--
-- Why: the home is chosen off the worms known when the backline is set. One that joins the nest later may
-- reach it: every rest there is then a flight, and the members go to and fro between the two.
-- What:
-- - keep(order, e): the home of `order`'s fight looked at anew (`e`: a member's body): the line's own where
--   no standing worm of the nest reaches it, else the point the order would gather at now
--   (nest_gather.order_point), until that worm has fallen -- where there is such a point;
-- - order.home_off = {line = the line's own home, at = the point kept instead, worm = that worm's unit
--   number}.
local threat = require("commands.combat_threat")
local gathering = require("commands.nest_gather")
local way = require("commands.nest_backline_way")

local M = {}

-- The first standing worm of `order` that reaches point `p` for her body `e`, by its unit number, or nil.
local function reached_by(order, e, p)
  for _, worm in ipairs(way.standing_worms(order)) do
    if not threat.off_worms(e, p, { worm }) then
      return worm.unit
    end
  end
  return nil
end

function M.keep(order, e)
  local backline, off = order.backline, order.home_off
  if not backline then
    return
  elseif off and backline.home == off.at then
    if order.units[off.worm] then
      return
    end
    backline.home = off.line
  end
  order.home_off = nil
  local worm = reached_by(order, e, backline.home)
  local point = worm and gathering.order_point(order, e)
  if point then
    order.home_off = { line = backline.home, at = point, worm = worm }
    backline.home = point
  end
end

return M

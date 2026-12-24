-- The record of each member's lure in a clearing's fight (factorio-ai docs/combat.md 3.5; P28).
--
-- Why: what she did in one round -- she set out, she shot -- must not count for the next: a shot kept
-- from a lure that was broken off sent her back from the units without one, round after round.
-- What (order.lure: member -> {look = the tick of her last look at it, out, shot, none = no unit she can
--   lure}):
-- - under_way(order, cid): her record while she goes on with it at every look, else nil: a look passed
--   without it -- she fled, or fought what came -- ends it, wherever she then stands;
-- - look(order, cid): her record, this look booked, a new one when none is under way; second, whether it is
--   new: she fought or fled since;
-- - has_shot(order, cid): whether she shot in the lure under way.
local threat = require("commands.combat_threat")

local M = {}

function M.under_way(order, cid)
  local rec = order.lure and order.lure[cid]
  return rec and game.tick - rec.look < 2 * threat.LOOK_TICKS and rec or nil
end

function M.look(order, cid)
  local rec = M.under_way(order, cid)
  local new = rec == nil
  rec = rec or {}
  rec.look = game.tick
  order.lure = order.lure or {}
  order.lure[cid] = rec
  return rec, new
end

function M.has_shot(order, cid)
  local rec = M.under_way(order, cid)
  return rec ~= nil and rec.shot == true
end

return M

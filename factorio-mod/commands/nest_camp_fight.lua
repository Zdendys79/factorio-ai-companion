-- A member's move in the fight of a camp's order (factorio-ai docs/combat.md 3.5; P28: units camped on one
-- place are cleared by the group as a nest is) -- for commands/nest_fight.lua.
--
-- Why: a camp has no structure to go at and no backline: her own loop fights its units, the order only leads
-- her to them.
-- What:
-- - move(order, cid, e): fled from below the reserve; her turrets of its last fight taken back first, for the
--   next one may need them -- one member alone does while the others come to her (nest_together.sets): two
--   whose turrets lie far apart parted for them and were called together again without end; then to its
--   centre (the loop engages its units as the order's expected fight), or -- none left there and none of them
--   seen elsewhere (order.seen: base_defence.follow) -- to where her watch holds the last place of a unit the
--   camp still books (roam_book.last_place): seen gone from there too, it is the camp's no more.
local u = require("commands.init")
local place = require("commands.nest_backline_place")
local roam_book = require("commands.roam_book")
local roam_members = require("commands.roam_members")
local threat = require("commands.combat_threat")
local together = require("commands.nest_together")

local M = {}

-- Her move back to a turret her stands in this camp's fight left behind, or nil: none, or one that does not
-- come down (told by its pick-up; after the order it is her pick-up task's).
local function take_back(order, cid, e)
  local stuck = order.waits and order.waits[cid]
  local move = not stuck and place.pickup(order, cid, e) or nil
  if move then
    together.sets(order, cid)
  end
  return move
end

function M.move(order, cid, e)
  local centre = { x = order.camp.x, y = order.camp.y }
  if e.health < threat.RESERVE_SHARE * e.max_health then
    return { flee = centre }
  end
  local back = take_back(order, cid, e)
  if back then
    return back
  end
  local last = not order.seen and roam_book.last_place(game.surfaces[order.si], order.camp)
  if last then
    local off = threat.WATCH - roam_members.MILLS
    return u.distance(e.position, last) <= off and { stand = true }
      or { walk = u.toward(last, e.position, off - u.ARRIVE) }
  end
  return u.distance(e.position, centre) <= u.ARRIVE and { stand = true } or { walk = centre }
end

return M

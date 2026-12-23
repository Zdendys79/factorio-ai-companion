-- A member's way and stand while she places a nest clearing's backline (factorio-ai docs/combat.md
-- 3.5; P28, his words: the backline stands far enough from the nest that its units are not
-- triggered, every turret placed and filled before anything rouses the nest).
--
-- Why: the arc's spots lie out of the units' sight and the worms' reach, but a stand placing a
-- spot from its nest side, or a walk straight from one place to another across the arc's inside,
-- comes nearer the nest than the arc -- into the units' sight -- and wakes them before a turret
-- stands.
-- What:
-- - stand(backline, e, spot, reach): where she stands to place or fill at `spot`: behind it, away
--   from the arc's centre, `reach` less ARRIVE off it, moved to the nearest place her body stands
--   (the point itself when the surface finds none);
-- - toward(backline, from, target): her next waypoint from `from` to `target`, never nearer the
--   arc's centre than its radius less ARRIVE: `target` when the straight leg keeps that far; else
--   out to the arc along her own bearing when she stands inside it (by half of ARRIVE), else
--   round the centre at her distance toward
--   `target`'s bearing by the longest turn whose straight leg keeps that far (at most to its
--   bearing).
local u = require("commands.init")
local geometry = require("commands.geometry")

local M = {}

function M.stand(backline, e, spot, reach)
  local p = u.toward(spot, backline.centre, -(reach - u.ARRIVE))
  return e.surface.find_non_colliding_position("character", p, u.ARRIVE, 0.5) or p
end

function M.toward(backline, from, target)
  local centre, keep = backline.centre, backline.radius - u.ARRIVE
  local _, nearest2 = geometry.leg_share(centre.x, centre.y, from.x, from.y, target.x, target.y)
  if math.sqrt(nearest2) >= keep then
    return target
  end
  local here = u.distance(centre, from)
  local mine = math.atan2(from.y - centre.y, from.x - centre.x)
  if here < backline.radius - u.ARRIVE / 2 then
    return geometry.at_bearing(centre, backline.radius, mine) -- (out first: on the arc a turn moves her on)
  end
  local goal = math.atan2(target.y - centre.y, target.x - centre.x)
  local turn = (goal - mine + math.pi) % (2 * math.pi) - math.pi
  local most = 2 * math.acos(math.min(1, keep / here))
  local step = math.max(-most, math.min(most, turn))
  return geometry.at_bearing(centre, here, mine + step)
end

return M

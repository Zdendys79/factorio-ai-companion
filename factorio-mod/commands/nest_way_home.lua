-- The way of a clearing's member to its backline's home before a round of the lure (factorio-ai
-- docs/combat.md 3.5; P28).
-- Why: the arc round the nest keeps off its units' sight, not off its worms' reach: from the nest's
-- far side a walk along it entered that reach, her rest off the worms took her out again, and she
-- went to and fro at its edge while the other member waited at the home.
-- What:
-- - move(order, cid, e, worms, clear): her walk home. With no `worms` round the arc
--   (nest_backline_way.go); else straight, where that keeps off the arc's inside and comes into no
--   worm's reach (entities; `clear`(worm): the tiles she keeps off one) nor nearer to one than she or
--   the home is; else along the circle round the nest with all those reaches in it, from the place on
--   it at her own bearing to the one at the home's, the shorter way first. Nil when there is no way:
--   both ways enter another danger, her walk there failed, or its time is over (order.home_by[cid],
--   once round the arc's circle and back in, kept through her flights until `done`). Her place on the
--   circle is kept until she is there, she fought or fled, or it leads across the circle
--   (order.home_leg[cid] = {point, look});
-- - off_others(order, cid, e, move, worms): her walk `move` as it stands where it keeps off every nest but
--   the order's own (its spawners and `worms`), else her walk round the first in its way (nest_gather's
--   detour_off), kept until she is there (order.round_other[cid]); with no way round `move` itself: her loop
--   fled that nest at every look and the order sent her back;
-- - straight(from, home, worms, clear): whether the straight way `from` -> `home` keeps off every worm so;
-- - done(order, cid): she is home, or sets out without: the round of that way is over, her next way home has
--   its own time.
local u = require("commands.init")
local geometry = require("commands.geometry")
local threat = require("commands.combat_threat")
local arrival = require("commands.nest_arrival")
local backline_way = require("commands.nest_backline_way")
local flight_way = require("commands.combat_flight")
local gathering = require("commands.nest_gather")

local M = {}

function M.straight(from, home, worms, clear)
  for _, worm in ipairs(worms) do
    local at = worm.position
    local _, near2 = geometry.leg_share(at.x, at.y, from.x, from.y, home.x, home.y)
    local keep = math.min(clear(worm), u.distance(at, from), u.distance(at, home))
    if math.sqrt(near2) < keep - u.ARRIVE then
      return false
    end
  end
  return true
end

-- The dangers of the order itself, which a leg of her way does not count: its spawners and `worms`.
local function own_parts(order, worms)
  local skip = backline_way.own_spawners(order)
  for _, worm in ipairs(worms) do
    skip[worm.unit_number] = true
  end
  return skip
end

function M.off_others(order, cid, e, move, worms)
  local skip = own_parts(order, worms)
  local kept = order.round_other and order.round_other[cid]
  local function bar(from, to)
    return flight_way.nest_on_leg(e, from, to, skip)
  end
  if kept and not arrival.reached(cid, e, kept) and not bar(e.position, kept) then
    return { walk = kept }
  end
  local other = move.walk and bar(e.position, move.walk)
  local point = other and gathering.detour_off(e, e.position, move.walk, other, function(from, to)
    return not bar(from, to)
  end)
  order.round_other = order.round_other or {}
  order.round_other[cid] = point or nil
  return point and { walk = point } or move
end

-- The circle round the nest with every worm's reach in it, as an arc of her way (nest_backline_way).
local function wide_circle(order, worms, clear)
  local centre = order.backline.centre
  local radius = backline_way.walked(order.backline, order.backline.home).radius
  for _, worm in ipairs(worms) do
    radius = math.max(radius, u.distance(centre, worm.position) + clear(worm))
  end
  return { centre = centre, radius = radius }
end

-- Her next place along the wide `circle`, of the first way round off every danger but the order's own.
local function round_point(order, e, worms, circle)
  local from, centre = e.position, circle.centre
  local skip = own_parts(order, worms)
  local function on_circle(p)
    return geometry.at_bearing(centre, circle.radius + u.ARRIVE, math.atan2(p.y - centre.y, p.x - centre.x))
  end
  local gate = on_circle(order.backline.home)
  local out = u.distance(centre, from) < circle.radius and on_circle(from) or nil
  for _, side in ipairs({ 0, 1, -1 }) do
    local route = backline_way.route(circle, out or from, gate, side ~= 0 and side or nil)
    if out then
      table.insert(route, 1, from)
    end
    if not backline_way.enters(e, route, skip) then
      return route[2]
    end
  end
  return nil
end

-- Her place on the circle walked to before, until she is there (a walk asked anew stands her still till its
-- route is found), a look passed without it, or it leads into the circle or another danger; else nil.
local function kept_leg(order, cid, e, worms, circle)
  local leg = order.home_leg[cid]
  if not leg or game.tick - leg.look >= 2 * threat.LOOK_TICKS or arrival.reached(cid, e, leg.point) then
    return nil
  end
  local keeps = backline_way.under_way(circle, leg, e, leg.point)
    and not backline_way.enters(e, { e.position, leg.point }, own_parts(order, worms))
  return keeps and leg.point or nil
end

-- Her walk along the wide circle, or nil with no way round or once her walk there ended short of it.
local function circle_walk(order, cid, e, worms, clear)
  local circle = wide_circle(order, worms, clear)
  local point = kept_leg(order, cid, e, worms, circle) or round_point(order, e, worms, circle)
  order.home_leg[cid] = point and { point = point, look = game.tick }
  local ended = point and arrival.ended_at(cid, point)
  return point and (not ended or arrival.reached(cid, e, point)) and { walk = point } or nil
end

function M.move(order, cid, e, worms, clear)
  local backline, from = order.backline, e.position
  local home = backline.home
  order.home_by, order.home_leg = order.home_by or {}, order.home_leg or {}
  if not order.home_by[cid] then
    local run = 2 * math.pi * backline.radius + u.distance(from, home)
    order.home_by[cid] = game.tick + math.ceil(threat.WALK_SLACK * run / threat.run_speed(e))
  end
  if game.tick > order.home_by[cid] then
    return nil
  end
  local direct = #worms == 0
    or backline_way.toward(backline, from, home) == home and M.straight(from, home, worms, clear)
  if direct then
    local go = backline_way.go(order, cid, e, home)
    return go and M.off_others(order, cid, e, go, worms) or nil
  end
  return circle_walk(order, cid, e, worms, clear)
end

function M.done(order, cid)
  if order.home_by then
    order.home_by[cid], order.home_leg[cid] = nil, nil
  end
end

return M

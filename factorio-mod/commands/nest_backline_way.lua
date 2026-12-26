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
-- - place_stand(backline, e, spot): ... where she places or fills a turret from, in her reach of it even
--   where her walk ends its arrival short of a stand moved as far;
-- - toward(backline, from, target): her next waypoint from `from` to `target`: `target` when the
--   straight leg keeps off the arc's inside -- its radius, `target`'s own distance where it
--   lies nearer --, else a point ARRIVE outside the arc, as far round toward `target` as a leg that
--   comes no nearer than that, or than where she stands inside it, leads: always farther from her than
--   her walk's arrival, so no waypoint is reached before it is walked to; then the sense it leads round
--   the centre (1 or -1) and whether that is the long way: `side` asks for one sense, the shorter way
--   taken once it leads in that sense too;
-- - walked(backline, target): the circle a walk to `target` keeps off: the arc, or -- `target` behind it, as
--   every stand is -- as much farther out as leaves `target` her arrival outside: her way to a stand comes no
--   nearer the units' sight than she then stands; of a nest of several parts the circle off every one of them
--   (backline.wide: nest_backline_line.site), left only for a last leg that keeps off them all;
-- - route(backline, from, target, side): the places of that whole walk, `from` and `target` with them;
-- - enters(e, route, skip): the first seen structure whose keep-off a leg of `route` enters for her body
--   `e`, those of `skip` (unit -> true) aside, or nil; own_spawners(order): the order's own spawners as
--   such a `skip` -- its backline stands inside their danger by design;
-- - standing_worms(order): the records of the order's worms still standing;
-- - crosses(order, e, goal): whether her straight walk to `goal` enters the keep-off of a danger in her sight
--   but the order's own spawners': begun, her loop flees it at its next look;
-- - safe_walk(order, e, goal): {walk = goal} where it enters none and she stands in no worm's reach now -- no
--   work of hers but the worm's own fight goes on there --, else nil;
-- - under_way(backline, leg, e, stand): whether her leg to leg.point, on her way to `stand`, goes on;
-- - walk_to(order, cid, e, stand): her walk to `stand` by those waypoints, each kept until her walk to
--   it ended or the leg to it would take her inside the arc (order.walking[cid]: one asked anew at every
--   look drops its route each time). A waypoint or stand her walk to gave up, or ended short of, sends
--   her the other way round, and no such waypoint is walked to again in the order; false and the walks'
--   own ends once both ways failed; third, as she turns, the other way's points. A walk that has
--   brought her no nearer along her way for STALL_TICKS of looks at it without a break has failed too, told
--   with its own state: to and fro at one place is no way;
-- - go(order, cid, e, stand): walk_to as the order's: the other way round refused where it enters
--   a danger;
-- - waits(order, cid, e, why): her stand while she waits for `why` (B1: every hold of the placing
--   named), told once a cause (order.waits[cid], ended once she walks on);
-- - held(order): what holds a member now, as nest_arrival.each's teller: for the order's end.
local u = require("commands.init")
local command_args = require("commands.command_args")
local flight_way = require("commands.combat_flight")
local arrival = require("commands.nest_arrival")
local geometry = require("commands.geometry")
local nest_book = require("commands.nest_book")
local still_line = require("commands.combat_still_line")
local threat = require("commands.combat_threat")
local walks = require("commands.walk")

local NEARER = 0.5 -- tiles: her way left grown shorter by less is no progress
local STALL_TICKS = 600 -- ticks: a walk that has brought her no nearer this long has failed
local SWERVE = 1 -- tiles: her walk's own steps aside bring a kept leg no nearer the nest than this
local ROUNDING = 0.01 -- tiles: a leg that ends at the distance kept comes no nearer than it
local ROUTE_LEGS = 16 -- the most legs of a walk round an arc (a whole circle takes fewer)

local M = {}

function M.stand(backline, e, spot, reach)
  local p = u.toward(spot, backline.centre, -(reach - u.ARRIVE))
  return e.surface.find_non_colliding_position("character", p, u.ARRIVE, 0.5) or p
end

function M.place_stand(backline, e, spot)
  return M.stand(backline, e, spot, command_args.reach(e) - 0.5 - u.ARRIVE)
end

-- Whether the leg `from` -> `to` comes no nearer to any part of the nest than the units' sight asks (`wide`:
-- nest_backline_line's), or than one of its ends stands; true with no parts told.
local function off_parts(wide, from, to)
  for _, part in ipairs(wide and wide.parts or {}) do
    local keep = math.min(wide.clear, u.distance(part, from), u.distance(part, to))
    local _, near2 = geometry.leg_share(part.x, part.y, from.x, from.y, to.x, to.y)
    if math.sqrt(near2) < keep - ROUNDING then
      return false
    end
  end
  return true
end

-- The angle at `centre` between a place `distance` off it and where a line from there touches the
-- circle `keep` round it; 0 from inside the circle.
local function tangent(keep, distance)
  return distance > keep and math.acos(keep / distance) or 0
end

-- How far off the arc's centre a walk to `target` keeps.
local function keep_of(backline, target)
  return math.min(backline.radius, u.distance(backline.centre, target))
end

-- How near the leg `from` -> `to` comes to `centre`.
local function nearest(centre, from, to)
  local _, nearest2 = geometry.leg_share(centre.x, centre.y, from.x, from.y, to.x, to.y)
  return math.sqrt(nearest2)
end

function M.toward(backline, from, target, side)
  local centre, keep = backline.centre, keep_of(backline, target)
  local out = backline.radius + u.ARRIVE
  local mine = math.atan2(from.y - centre.y, from.x - centre.x)
  local goal = math.atan2(target.y - centre.y, target.x - centre.x)
  local turn = (goal - mine + math.pi) % (2 * math.pi) - math.pi
  local sense = turn < 0 and -1 or 1
  local long = side ~= nil and side ~= sense
  if long then
    turn, sense = turn + side * 2 * math.pi, side
  elseif nearest(centre, from, target) >= keep - ROUNDING and off_parts(backline.wide, from, target) then
    return target, sense, false
  end
  local rim = backline.wide and backline.radius or keep -- (between two places on the circle: all of it)
  local most = tangent(rim, u.distance(centre, from)) + tangent(rim, out)
  return geometry.at_bearing(centre, out, mine + math.max(-most, math.min(most, turn))), sense, long
end

function M.walked(backline, target)
  local centre, wide = backline.centre, backline.wide
  local radius = math.max(backline.radius, u.distance(centre, target) - u.ARRIVE, wide and wide.radius or 0)
  return { centre = centre, radius = radius, wide = wide }
end

function M.route(backline, from, target, side)
  local route, circle = { from }, M.walked(backline, target)
  repeat
    local point, _, long = M.toward(circle, route[#route], target, side)
    side = long and side or nil
    route[#route + 1] = point
  until point == target or #route > ROUTE_LEGS
  return route
end

function M.enters(e, route, skip)
  for i = 2, #route do
    local rec = flight_way.nest_on_leg(e, route[i - 1], route[i], skip)
    if rec then
      return rec
    end
  end
  return nil
end

function M.own_spawners(order)
  local out = {}
  for _, rec in ipairs(order.parts or {}) do
    out[rec.unit] = rec.type ~= "turret" or nil
  end
  return out
end

function M.standing_worms(order)
  local out = {}
  for _, rec in ipairs(nest_book.worms_of(order.parts or {})) do
    out[#out + 1] = order.units[rec.unit] and rec or nil
  end
  return out
end

function M.crosses(order, e, goal)
  return flight_way.nest_on_leg(e, e.position, goal, M.own_spawners(order), true) ~= nil
end

function M.safe_walk(order, e, goal)
  local stands_off = threat.off_worms(e, e.position, M.standing_worms(order))
  return stands_off and not M.crosses(order, e, goal) and { walk = goal } or nil
end

-- Why the leg under way is over for good, `point` her next one: her walk to it was given up, or ended
-- where the same place is asked for again; nil while it goes on or once it was reached.
local function in_vain(leg, cid, e, point)
  local ended = leg and arrival.ended_at(cid, leg.point)
  if not ended or (arrival.reached(cid, e, leg.point) and u.distance(point, leg.point) >= u.ARRIVE) then
    return nil
  end
  return string.format("her walk to (%.0f,%.0f) %s", leg.point.x, leg.point.y, ended)
end

-- The waypoint of her leg kept as one no walk leads to in this order (walking.dead) when her walk to it
-- was in vain (`why`; nil: it was not).
local function bury(walking, why)
  local leg = walking.leg
  if why and not leg.last then
    walking.dead = walking.dead or {}
    table.insert(walking.dead, { x = leg.point.x, y = leg.point.y, why = why })
  end
end

-- Why `point`, her next one, is not walked to, or nil: her leg to it was in vain, or it is a waypoint a walk
-- was in vain to before in this order. Second: the sense that failed, `sense` the point's own.
local function barred(walking, cid, e, point, sense)
  local leg = walking.leg
  local why = in_vain(leg, cid, e, point)
  bury(walking, why)
  if why or point == walking.stand then
    return why, why and leg.sense
  end
  for _, dead in ipairs(walking.dead or {}) do
    if u.distance(dead, point) < u.ARRIVE then
      return dead.why, sense
    end
  end
  return nil
end

-- Whether her leg goes on as it was set: she is not there yet, and from where she stands now it still
-- keeps off the arc's inside (from inside it: comes no nearer the nest than she is).
function M.under_way(backline, leg, e, stand)
  local centre, from = backline.centre, e.position
  local keep = math.min(keep_of(backline, stand), u.distance(centre, from)) - SWERVE
  return u.distance(from, leg.point) > u.ARRIVE and nearest(centre, from, leg.point) >= keep
end

-- Her walk to `stand` begun: the shorter way first, no way failed yet; the one under way goes on.
local function begin(walking, cid, e, stand)
  local same = walking.stand and u.distance(walking.stand, stand) < u.ARRIVE
  if not same or walking.refused and u.distance(walking.refused, e.position) > u.ARRIVE then
    bury(walking, in_vain(walking.leg, cid, e, stand))
    walking.leg, walking.side, walking.failed, walking.refused, walking.left = nil, nil, nil, nil, nil
  end
  walking.stand = stand
end

-- Why the walk under way leads nowhere, or nil: at every look since walking.since no shorter way was left to
-- its stand than walking.left. A look missed (she fought, fled or waited) starts the time anew.
local function stalled(backline, walking, cid, e)
  local left = walks.way_length(e.position, M.route(backline, e.position, walking.stand, walking.side))
  local broken = not walking.look or game.tick - walking.look >= 2 * threat.LOOK_TICKS
  walking.look = game.tick
  if broken or not walking.left or left < walking.left - NEARER then
    walking.left, walking.since = left, game.tick
    return nil
  elseif game.tick - walking.since < STALL_TICKS then
    return nil
  end
  local stand = walking.stand
  local text = "her walk to (%.1f,%.1f) has brought her no nearer than %.0f tiles since tick %d: %s"
  return string.format(text, stand.x, stand.y, walking.left, walking.since, still_line.walk_of(cid))
end

-- Her next point on the way to walking.stand (module header: walk_to), kept as walking.leg = {point,
-- sense, last (it is the stand), since}; or nil and why both ways round failed.
local function leg_to(backline, walking, cid, e)
  local stand, leg = walking.stand, walking.leg
  local circle = M.walked(backline, stand)
  local point, sense, long = M.toward(circle, e.position, stand, walking.side)
  walking.side = long and walking.side or nil
  local why, failed_sense = barred(walking, cid, e, point, sense)
  if not why then
    why, failed_sense = stalled(backline, walking, cid, e), sense
  end
  if why and walking.failed then
    walking.refused = { x = e.position.x, y = e.position.y }
    return nil, walking.failed .. "; the other way round: " .. why
  elseif why then
    walking.failed, walking.side, walking.leg, walking.left = why, -failed_sense, nil, nil
    return leg_to(backline, walking, cid, e)
  end
  local last = point == stand
  if not last and leg and not leg.last and M.under_way(circle, leg, e, stand) then
    return leg.point
  end
  walking.leg = { point = point, sense = sense, last = last }
  return point
end

-- The walk refused for a danger on its other way: asked for again that danger is looked at again (the
-- waypoints no walk leads to stay known; a walk both ways of which failed stays refused where she stands).
local function forget(walking)
  walking.stand, walking.leg, walking.side, walking.failed, walking.left = nil, nil, nil, nil, nil
end

function M.waits(order, cid, e, why)
  order.waits = order.waits or {}
  if order.waits[cid] ~= why then
    order.waits[cid] = why
    local p = e.position
    log(string.format("[ai-companion] backline: #%d at (%.1f,%.1f) waits: %s", cid, p.x, p.y, why))
  end
  return { stand = true }
end

function M.walk_to(order, cid, e, stand)
  order.walking = order.walking or {}
  order.walking[cid] = order.walking[cid] or {}
  local last = order.walking[cid]
  if order.waits then
    order.waits[cid] = nil -- (she walks on)
  end
  begin(last, cid, e, { x = stand.x, y = stand.y })
  local tried = last.failed
  local point, why = leg_to(order.backline, last, cid, e)
  if not point then
    return false, why
  elseif last.failed == tried then
    return { walk = point }
  end
  local other = M.route(order.backline, e.position, last.stand, last.side)
  return { walk = point }, nil, other
end

function M.go(order, cid, e, stand)
  local move, why, other = M.walk_to(order, cid, e, stand)
  if not other then
    return move, why
  end
  local failed = order.walking[cid].failed
  local rec = M.enters(e, other, M.own_spawners(order))
  if rec then
    forget(order.walking[cid])
    local text = "%s; the other way round enters the reach of %s at (%.0f,%.0f)"
    return false, string.format(text, failed, rec.name, rec.x, rec.y)
  end
  log(string.format("[ai-companion] backline: #%d goes the other way round: %s", cid, failed))
  return move
end

function M.held(order)
  return function(cid, e)
    local place = string.format("at (%.0f,%.0f), ", e.position.x, e.position.y)
    return place .. (order.waits and order.waits[cid] or "at work or on her way")
  end
end

return M

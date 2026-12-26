-- The ground a flight reads (factorio-ai docs/combat.md 3.7; P28: nothing unseen is safe; split out
-- of commands/combat_flight.lua, which re-exports its public reads): which enemy structure, camp
-- or wave keeps her off a point, whether a point is known ground, and the threat on a straight way.
--
-- Why: every flight goal, haven and way, the spiral's waypoints and a stranded member's way home
-- are judged by these same reads -- one place for them.
-- What (each documented in commands/combat_flight.lua's header where it is re-exported):
-- - nest_at(e, q, skip): the enemy structure, booked or in her sight now, whose keep-off holds `q`;
-- - crosses_nest(e, q, skip): whether her straight way to `q`, that place too, enters such a keep-off: the
--   leg test calls it no entry when she stands in that reach already;
-- - nest_danger(e, p, skip), camp_danger(e, q), keep_off(e, q, skip), in_danger(e, p, wave_extra,
--   skip): the seen nests', a camp's, either's, and a nest's or a wave's keep-off at a point;
-- - known_margin(e), known(e, q): known ground;
-- - samples(from, to): the points of a straight way after its start, SAMPLE_STEP apart at most;
-- - threat_to(e, q, units, waves, from): the threat on her straight way to `q` (way_threat);
-- - bends(e, route, q, units): whether the route `route` ({x, y}...) found to `q` leads nearer to one of
--   `units` than the straight way it was chosen by, past ROUTE_GRID: a way round a lake or a building
--   may lead across the front of what she flees from;
-- - way_clear(e, q, from), exposure(e, q, from): a way's safety;
-- - way_enters(e, points, walk): the seen structure or booked group a way enters -- the one exact
--   test every planner of a way asks, leg by leg: nest_on_leg (but the structures walk.skip: those of the
--   nest she walks out of), then group_on_leg;
-- - group_on_leg(e, from, to, walk, start): the booked group (a camp, or a group on its way where
--   it is now) that bars the walk and whose sight a straight leg enters first -- never one whose
--   sight the leg starts in when the leg is her way out of it: it brings her no nearer to the
--   group's ground than the way's `start` (nil: the leg's), her arrival aside (a waypoint beside
--   the group lies a little ahead of her) --, as a keep-off record {name, x, y, passing, on}
--   (`passing`: a group on its way; `on`: its record), or nil;
-- - group_on_way(si, way, except): the booked group whose sight the way `way` (roam_book.way) of hers
--   enters, none `except`(group) lets her pass (nil: it lets none), or nil -- the one test of her steps'
--   walks and of their ways round: a group she stands in the sight of is passed over only by a way that
--   leads her out of it (leaves), never by one nearer to it;
-- - group_at(e, q, walk): the booked group whose sight holds point `q` and that bars the walk, as
--   that record, or nil;
-- - beside(e, a, b, rec, offsets): the points a way round the danger `rec` on the leg a -> b is tried
--   by: at each of `offsets` tiles across the leg from it, to one side and to the other, each a spot
--   her body `e` can stand on (stand_near) -- the one geometry of every planner's way round, each
--   with its own offsets, test and choice;
-- - bars(rec, walk): whether the booked group `rec` (roam_book) bars a walk -- the one answer
--   every planner of a way asks, its purpose the input (`walk` = {purpose, goal, own}; nil: home):
--   "home" -- every booked group; "fight" (to a wave, to a companion's fight) -- all but the
--   group whose sight holds its goal (`goal` {x, y, spread}: the fight's own units); "gather"
--   (a clearing's gather walk) -- all but the order's own units (`own` {x, y, radius, id}: its
--   camp's record, or a group standing within its target's own danger -- never one on its way,
--   with a heading), a group on its way with no way round it waited for (commands/nest_gather.lua, its
--   order's deadline the bound);
-- - leg_enters(from, to, s, radius): whether a straight leg enters the circle round `s` (past its
--   start: from inside it only where it leads deeper, not her way out);
-- - nest_on_leg(e, from, to, skip, sight_only): the structure whose keep-off a straight leg enters
--   -- the one test a walk is planned by (booked and in sight) and her flight looks ahead by (in
--   sight only: a walk planned clear of more never meets it) -- exact, no sampling.
local u = require("commands.init")
local geometry = require("commands.geometry")
local threat = require("commands.combat_threat")
local nest_book = require("commands.nest_book")
local attack_book = require("commands.attack_book")
local roam_book = require("commands.roam_book")
local roam_look = require("commands.roam_look")
local seen_map = require("commands.seen_map")

local M = {}

M.ROUTE_GRID = 2 -- tiles a route found strays off its line by the path grid alone
M.SAMPLE_STEP = 16 -- tiles between two points of a way looked at for its threat (under the
-- smallest reach of a structure: a small worm's 25 + 2)

function M.nest_danger(e, p, skip)
  return nest_book.within(e.surface.index, p, function(rec)
    return skip and skip[rec.unit] and -1 or threat.structure_reach(rec.name, e)
  end, threat.widest_reach(e))
end

-- The enemy structure -- booked on her surface, or in her sight now, but those `skip` holds by unit -- whose
-- keep-off for her body `e` (combat_threat.structure_reach) point `q` lies within, or nil.
function M.nest_at(e, q, skip)
  local booked = M.nest_danger(e, q, skip)
  if booked then
    return booked
  end
  for _, s in pairs(threat.structures(e)) do
    local own = s.valid and skip and skip[s.unit_number]
    if s.valid and not own and u.distance(s.position, q) <= threat.structure_reach(s.name, e) then
      return { x = s.position.x, y = s.position.y, name = s.name }
    end
  end
  return nil
end

-- The camp (roam_book) whose danger holds `q`, as a keep-off record {name, x, y}, or nil.
function M.camp_danger(e, q)
  local camp = roam_book.camp_at(e.surface.index, q)
  if not camp then
    return nil
  end
  return { name = string.format("a camp of %d units", camp.units or 0), x = camp.x, y = camp.y }
end

-- The tiles round the booked group `rec`'s centre its units see her in.
local function sight_of(rec)
  return (rec.spread or 0) + (rec.sight or 0)
end

function M.bars(rec, walk)
  local purpose = walk and walk.purpose or "home"
  local at = roam_book.centre(rec)
  if purpose == "fight" then
    return u.distance(at, walk.goal) > sight_of(rec) + (walk.goal.spread or 0)
  elseif purpose == "gather" then
    local own = walk.own
    return not ((own.id and rec.id == own.id) or (not rec.heading and u.distance(at, own) <= own.radius))
  end
  return true
end

-- The booked group `rec` as a keep-off record (module header).
local function group_keep_off(rec)
  local at, what = roam_book.centre(rec), rec.still and "a camp" or "a group on its way"
  return { name = string.format("%s of %d units", what, rec.units or 0), x = at.x, y = at.y,
    passing = not rec.still, on = rec }
end

function M.group_at(e, q, walk)
  local rec = roam_book.in_sight_along(e.surface.index, roam_book.way({ q }), 0, function(one)
    return not M.bars(one, walk)
  end)
  return rec and group_keep_off(rec) or nil
end

-- What keeps her off point `q`: a seen structure's keep-off (nest_danger, `skip` aside) or a
-- camp's danger (roam_book) -- the one keep-off read of her ways -- or nil.
function M.keep_off(e, q, skip)
  return M.nest_danger(e, q, skip) or M.camp_danger(e, q)
end

function M.in_danger(e, p, wave_extra, skip)
  return M.nest_danger(e, p, skip)
    or attack_book.wave_at(e.surface.index, p, threat.WATCH + (wave_extra or 0))
end

-- Tiles round a point that must have been seen for it to be known ground to her body `e`: the
-- largest keep-off of a worm the game has (combat_threat.widest_reach).
function M.known_margin(e)
  return threat.widest_reach(e, { "turret" })
end

-- Whether point `q` on surface `si` is known ground (P28: what was never seen may hold a nest):
-- every chunk within known_margin of it (for her body `e`) was seen.
function M.known(e, q)
  local si, r = e.surface.index, M.known_margin(e)
  for cx = math.floor((q.x - r) / 32), math.floor((q.x + r) / 32) do
    for cy = math.floor((q.y - r) / 32), math.floor((q.y + r) / 32) do
      if not seen_map.is_seen(si, cx * 32, cy * 32) then
        return false
      end
    end
  end
  return true
end

function M.samples(from, to)
  return geometry.leg_points(from, to, M.SAMPLE_STEP)
end

-- Whether point `q` of a way from `from` lies nearer a group fled from, inside its danger.
local function towards_roam(si, from, q)
  local roam = roam_book.at(si, q)
  return roam ~= nil and u.distance(q, roam) < u.distance(from, roam)
end

-- How many of `units` lie within her watch of point `q` that a way from `from` brings her nearer to.
local function nearer_units(units, from, q)
  local count = 0
  for _, one in ipairs(units) do
    local at = one.entity.valid and one.entity.position
    if at and u.distance(at, q) <= threat.WATCH and u.distance(at, q) < u.distance(at, from) then
      count = count + 1
    end
  end
  return count
end

-- The threat on the straight way from `from` to `to`: at each of its points one for ground never
-- seen (M.known), two for a seen nest's reach or -- `waves` -- nearer a group fled from (roam_book)
-- or in a wave's area, and one for each unit of `units` within her watch of it that the way brings
-- her nearer to; a keep-off it enters between two of its points (nest_on_leg) counts as one of
-- them; 0: a safe way.
local function way_threat(e, from, to, units, waves)
  local si, total, in_nest = e.surface.index, 0, false
  for _, q in ipairs(M.samples(from, to)) do
    total = total + (M.known(e, q) and 0 or 1)
    -- (a turret -- no `waves` -- is a refuge from such a group)
    local moving = waves and (towards_roam(si, from, q) or attack_book.wave_at(si, q, threat.WATCH))
    local nest = M.nest_at(e, q) ~= nil
    in_nest = in_nest or nest
    if nest or moving or M.camp_danger(e, q) then
      total = total + 2
    end
    total = total + nearer_units(units or {}, from, q)
  end
  return total + (not in_nest and M.nest_on_leg(e, from, to) and 2 or 0)
end

-- The threat on her straight way from where she stands -- or `from` -- to `q` (way_threat's
-- `units`, `waves`).
function M.threat_to(e, q, units, waves, from)
  local p = from or e.position
  return u.distance(p, q) > 0 and way_threat(e, p, q, units, waves) or 0
end

-- How near any of `points` comes to one of `units`.
local function nearest_on(points, units)
  local nearest = math.huge
  for _, q in ipairs(points) do
    for _, one in ipairs(units) do
      nearest = math.min(nearest, one.entity.valid and u.distance(one.entity.position, q) or math.huge)
    end
  end
  return nearest
end

function M.bends(e, route, q, units)
  local straight = M.samples(e.position, q)
  straight[#straight + 1] = e.position
  return nearest_on(route, units) < nearest_on(straight, units) - M.ROUTE_GRID
end

-- Whether the straight way from where she stands -- or `from` -- to `q` is safe ground off every
-- seen nest (a wave's area aside: a guard walks to it -- commands/combat_errand.lua's defence).
function M.way_clear(e, q, from)
  return M.exposure(e, q, from) == 0
end

-- The exposure of that way: its points on unseen ground or in a seen nest's or camp's danger
-- (way_threat; a stranded member's least exposed way home, commands/combat_stranded.lua).
function M.exposure(e, q, from)
  return M.threat_to(e, q, nil, false, from)
end

-- Whether the leg `from` -> `to` enters the circle of `radius` round `s`: it comes within it past
-- its start, at share t of the leg -- from inside it only where it leads deeper than her arrival's
-- tolerance: her way out may bend.
function M.leg_enters(from, to, s, radius)
  local t, distance2 = geometry.leg_share(s.x, s.y, from.x, from.y, to.x, to.y)
  local start = u.distance(from, s)
  local bar = start <= radius and start - u.ARRIVE or radius
  return t > 0 and math.sqrt(distance2) <= bar, t
end

function M.nest_on_leg(e, from, to, skip, sight_only)
  local best, first = nil, math.huge
  local function weigh(x, y, name, unit)
    if skip and unit and skip[unit] then
      return
    end
    local s = { x = x, y = y }
    local hit, t = M.leg_enters(from, to, s, threat.structure_reach(name, e))
    if hit and t < first then
      best, first = { x = x, y = y, name = name, unit = unit }, t
    end
  end
  if not sight_only then
    local mid = { x = (from.x + to.x) / 2, y = (from.y + to.y) / 2 }
    local span = u.distance(from, to) / 2 + threat.widest_reach(e)
    nest_book.each_near(e.surface.index, mid.x, mid.y, span, function(rec)
      weigh(rec.x, rec.y, rec.name, rec.unit)
    end)
  end
  for _, s in pairs(threat.structures(e)) do
    if s.valid then
      weigh(s.position.x, s.position.y, s.name, s.unit_number)
    end
  end
  return best
end

function M.crosses_nest(e, q, skip)
  return M.nest_at(e, q, skip) ~= nil or M.nest_on_leg(e, e.position, q, skip) ~= nil
end

-- How far the leg `from` -> `to` keeps from the ground the units of the booked group `rec` may stand on.
local function gap(rec, from, to)
  return roam_look.gap(rec, roam_book.centre(rec), from.x, from.y, to.x, to.y)
end

-- Whether the point `p` lies in the sight of the booked group `rec`.
local function in_sight(rec, p)
  return gap(rec, p, p) <= (rec.sight or 0)
end

-- Whether the leg `from` -> `to` of a way from `start` comes no nearer to the booked group `rec` than its
-- start (her arrival aside).
local function no_nearer(rec, from, to, start)
  return gap(rec, from, to) >= gap(rec, start, start) - u.ARRIVE
end

-- Whether the leg `from` -> `to` of a way from `start` is her way out of the booked group `rec`
-- (module header: group_on_leg).
local function leaves(rec, from, to, start)
  return in_sight(rec, from) and no_nearer(rec, from, to, start)
end

-- Whether the whole way `way` is her way out of the booked group `rec`, whose sight it starts in.
local function way_leaves(rec, way)
  local start = { x = way.xs[1], y = way.ys[1] }
  if not in_sight(rec, start) then
    return false
  end
  local from = start
  for i = 2, way.n do
    local to = { x = way.xs[i], y = way.ys[i] }
    if not no_nearer(rec, from, to, start) then
      return false
    end
    from = to
  end
  return true
end

function M.group_on_way(si, way, except)
  return roam_book.in_sight_along(si, way, 0, function(rec)
    return way_leaves(rec, way) or (except ~= nil and except(rec))
  end)
end

function M.group_on_leg(e, from, to, walk, start)
  local way, weighed = roam_book.way({ from, to }), {}
  local first, share = nil, math.huge
  local function passes(rec)
    return weighed[rec] or not M.bars(rec, walk) or leaves(rec, from, to, start or from)
  end
  while true do
    local rec = roam_book.in_sight_along(e.surface.index, way, 0, passes)
    if not rec then
      return first and group_keep_off(first) or nil
    end
    weighed[rec] = true
    local _, at = M.leg_enters(from, to, roam_book.centre(rec), sight_of(rec))
    if at < share then
      first, share = rec, at
    end
  end
end

function M.way_enters(e, points, walk)
  for i = 2, #points do
    local from, to = points[i - 1], points[i]
    local rec = M.nest_on_leg(e, from, to, walk and walk.skip) or M.group_on_leg(e, from, to, walk, points[1])
    if rec then
      return rec
    end
  end
  return nil
end

-- The spot at `point` she can stand on, moved by u.ARRIVE at most, or nil (a lake, a building): a
-- waypoint no route leads to would end her walk to a place she can reach. Ground never seen is not
-- read: the point stays, for its planner to judge.
function M.stand_near(e, point)
  if not seen_map.is_seen(e.surface.index, point.x, point.y) then
    return point
  end
  return e.surface.find_non_colliding_position("character", point, u.ARRIVE, 0.5)
end

function M.beside(e, a, b, rec, offsets)
  local ux, uy, length = geometry.unit(b.x - a.x, b.y - a.y)
  local points = {}
  for _, off in ipairs(length > 0 and offsets or {}) do
    for _, side in ipairs({ 1, -1 }) do
      points[#points + 1] = M.stand_near(e, { x = rec.x - uy * side * off, y = rec.y + ux * side * off })
    end
  end
  return points
end

return M

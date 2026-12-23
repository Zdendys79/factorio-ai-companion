-- The ground a flight reads (factorio-ai docs/combat.md 3.7; P28: nothing unseen is safe; split out
-- of commands/combat_flight.lua, which re-exports its public reads): which enemy structure, camp
-- or wave keeps her off a point, whether a point is known ground, and the threat on a straight way.
--
-- Why: every flight goal, haven and way, the spiral's waypoints and a stranded member's way home
-- are judged by these same reads -- one place for them.
-- What (each documented in commands/combat_flight.lua's header where it is re-exported):
-- - nest_at(e, q): the enemy structure, booked or in her sight now, whose keep-off holds `q`;
-- - nest_danger(e, p, skip), camp_danger(e, q), keep_off(e, q, skip), in_danger(e, p, wave_extra,
--   skip): the seen nests', a camp's, either's, and a nest's or a wave's keep-off at a point;
-- - known_margin(e), known(e, q): known ground;
-- - samples(from, to): the points of a straight way after its start, SAMPLE_STEP apart at most;
-- - threat_to(e, q, units, waves, from): the threat on her straight way to `q` (way_threat);
-- - way_clear(e, q, from), exposure(e, q, from), way_enters(e, points, walk): a way's safety;
-- - bars(rec, walk): whether the booked group `rec` (roam_book) bars a walk -- the one answer
--   every planner of a way asks, its purpose the input (`walk` = {purpose, goal, own}; nil: home):
--   "home" -- every booked group; "fight" (to a wave, to a companion's fight) -- all but the
--   group whose sight holds its goal (`goal` {x, y, spread}: the fight's own units); "gather"
--   (a clearing's gather walk) -- all but the order's own units (`own` {x, y, radius, id}: its
--   camp's record, or a group standing within its target's own danger -- never one on its way,
--   with a heading), a group on its way with no way round it waited for (commands/nest_gather.lua, its
--   order's deadline the bound);
-- - leg_enters(from, to, s, radius): whether a straight leg enters the circle round `s` (past its
--   start: leaving one she stands in is no entry);
-- - nest_on_leg(e, from, to, skip, sight_only): the structure whose keep-off a straight leg enters
--   -- the one test a walk is planned by (booked and in sight) and her flight looks ahead by (in
--   sight only: a walk planned clear of more never meets it) -- exact, no sampling.
local u = require("commands.init")
local geometry = require("commands.geometry")
local threat = require("commands.combat_threat")
local nest_book = require("commands.nest_book")
local attack_book = require("commands.attack_book")
local roam_book = require("commands.roam_book")
local seen_map = require("commands.seen_map")

local M = {}

M.SAMPLE_STEP = 16 -- tiles between two points of a way checked against the seen nests (under
-- the smallest reach: a small worm's 25 + 2)

-- The enemy structures she sees now (a live read within her watch, booked or not), read once a
-- tick: a flight's goals and ways keep off them as off the booked ones.
local sighted = { tick = -1 }
local function in_sight(e)
  local key = e.unit_number or 0
  if sighted.tick ~= game.tick then
    sighted = { tick = game.tick }
  end
  sighted[key] = sighted[key]
    or e.surface.find_entities_filtered({
      position = e.position,
      radius = threat.WATCH, -- (what the game shows round her: past the largest worm reach)
      force = "enemy",
      type = { "turret", "unit-spawner" },
    })
  return sighted[key]
end

-- The enemy structure -- booked on her surface, or in her sight now -- whose keep-off for her body
-- `e` (combat_threat.structure_reach) point `q` lies within, or nil.
function M.nest_at(e, q)
  local booked = nest_book.within(e.surface.index, q, function(rec)
    return threat.structure_reach(rec.name, e)
  end, threat.widest_reach(e))
  if booked then
    return booked
  end
  for _, s in pairs(in_sight(e)) do
    if s.valid and u.distance(s.position, q) <= threat.structure_reach(s.name, e) then
      return { x = s.position.x, y = s.position.y, name = s.name }
    end
  end
  return nil
end

function M.nest_danger(e, p, skip)
  return nest_book.within(e.surface.index, p, function(rec)
    return skip and skip[rec.unit] and -1 or threat.structure_reach(rec.name, e)
  end, threat.widest_reach(e))
end

-- The camp (roam_book) whose danger holds `q`, as a keep-off record {name, x, y}, or nil.
function M.camp_danger(e, q)
  local camp = roam_book.camp_at(e.surface.index, q)
  if not camp then
    return nil
  end
  return { name = string.format("a camp of %d units", camp.units or 0), x = camp.x, y = camp.y }
end

function M.bars(rec, walk)
  local purpose = walk and walk.purpose or "home"
  local at = roam_book.centre(rec)
  if purpose == "fight" then
    return u.distance(at, walk.goal) > (rec.spread or 0) + (rec.sight or 0) + (walk.goal.spread or 0)
  elseif purpose == "gather" then
    local own = walk.own
    return not ((own.id and rec.id == own.id) or (not rec.heading and u.distance(at, own) <= own.radius))
  end
  return true
end

-- The booked group (roam_book: a camp, or a group on its way where it is now) whose sight holds
-- `q` and that bars the walk `walk` (M.bars), as a keep-off record {name, x, y, passing, on}
-- (`passing`: a group on its way; `on`: its record), or nil: what a way she plans keeps off
-- (way_enters) -- a flight keeps off the camps only (camp_danger: it runs from the groups it meets).
local function group_danger(e, q, walk)
  local way = { xs = { q.x }, ys = { q.y }, n = 1, x1 = q.x, y1 = q.y, x2 = q.x, y2 = q.y }
  local rec = roam_book.in_sight_along(e.surface.index, way, 0, function(one)
    return not M.bars(one, walk)
  end)
  if not rec then
    return nil
  end
  local at, what = roam_book.centre(rec), rec.still and "a camp" or "a group on its way"
  return { name = string.format("%s of %d units", what, rec.units or 0), x = at.x, y = at.y,
    passing = not rec.still, on = rec }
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

-- The threat on the straight way from `from` to `to`: at each of its points one for ground never
-- seen (M.known), two for a seen nest's reach or -- `waves` -- nearer a group fled from (roam_book)
-- or in a wave's area, and one for each unit of `units` within her watch of it that the way brings
-- her nearer to; 0: a safe way.
local function way_threat(e, from, to, units, waves)
  local si, total = e.surface.index, 0
  for _, q in ipairs(M.samples(from, to)) do
    total = total + (M.known(e, q) and 0 or 1)
    -- (a turret -- no `waves` -- is a refuge from such a group)
    local moving = waves and (towards_roam(si, from, q) or attack_book.wave_at(si, q, threat.WATCH))
    if M.nest_at(e, q) or moving or M.camp_danger(e, q) then
      total = total + 2
    end
    for _, one in ipairs(units or {}) do
      local at = one.entity.valid and one.entity.position
      if at and u.distance(at, q) <= threat.WATCH and u.distance(at, q) < u.distance(at, from) then
        total = total + 1
      end
    end
  end
  return total
end

-- The threat on her straight way from where she stands -- or `from` -- to `q` (way_threat's
-- `units`, `waves`).
function M.threat_to(e, q, units, waves, from)
  local p = from or e.position
  return u.distance(p, q) > 0 and way_threat(e, p, q, units, waves) or 0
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
-- its start (leaving one she stands in is no entry), at share t of the leg.
function M.leg_enters(from, to, s, radius)
  local t, distance2 = geometry.leg_share(s.x, s.y, from.x, from.y, to.x, to.y)
  return t > 0 and math.sqrt(distance2) <= radius, t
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
  for _, s in pairs(in_sight(e)) do
    if s.valid then
      weigh(s.position.x, s.position.y, s.name, s.unit_number)
    end
  end
  return best
end

-- The seen structure or booked group the way through `points` of a walk `walk` (bars) comes
-- nearer to within its keep-off for her body `e` (leaving one she stands in is no approach), or
-- nil -- a structure by nest_on_leg, a group's sight (group_danger) looked at every SAMPLE_STEP
-- tiles of each leg.
function M.way_enters(e, points, walk)
  local prev = points[1]
  for i = 2, #points do
    local from, to = points[i - 1], points[i]
    local nest = M.nest_on_leg(e, from, to)
    if nest then
      return nest
    end
    for _, q in ipairs(M.samples(from, to)) do
      local rec = group_danger(e, q, walk)
      if rec and u.distance(q, rec) < u.distance(prev, rec) then
        return rec
      end
      prev = q
    end
  end
  return nil
end

return M

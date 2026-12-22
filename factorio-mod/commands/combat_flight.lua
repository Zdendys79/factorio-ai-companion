-- Where a companion flees to (factorio-ai docs/combat.md 3.4, 3.7; commands/combat_loop.lua):
-- away from the threat, towards her haven -- in the haven order: her force's armed gun turrets, then a
-- guard (for a builder: one not fighting), then her base (her spiral's centre, else her force's
-- spawn); of the first kind with one, the nearest that lies off every seen nest's reach along a
-- way clear of them, off every wave's area (wave_safe; the way to a guard or the base off every
-- wave too)
-- -- none: away only; turned off every seen nest's reach (P28: the nest book and the structures in
-- her sight now -- never the unseen map), never farther than the flight's reach; a goal within any
-- such structure's keep-off (combat_threat.structure_reach) is never picked, not even as the least
-- threatened.
--   in_danger(e, p, wave_extra, skip) -- the nearest seen nest structure (but those `skip`
--                               holds by unit: a clearing's) whose keep-off for her body `e`
--                               (combat_threat.structure_reach) point `p` lies within, else a
--                               wave at the base whose area (commands/attack_book.lua) + her watch
--                               (+ wave_extra) holds it, or nil
--   nest_danger(e, p, skip)  -- the same, the seen nests' only (no wave)
--   escapes(e, group)        -- whether she outruns `group`: its fastest unit is no faster than
--                               her, or gains less over its pursuit time than the gap to its
--                               nearest unit
--   haven(cid, e, reach, may_join, units, failed) -- the nearest safe haven of the first kind in
--                               the haven order that has one: its straight way on known ground
--                               off every seen nest, bringing her nearer to no unit of `units`,
--                               off the fight's `failed` places; or nil
--   note_trail(cid, e)       -- her trail out of a fight and on a clearing's walk (TRAIL_POINTS
--                               points TRAIL_GAP apart): an unarmed or stuck (turned) flight's
--                               ways back along her way in come first
--   turret_refuge(e, reach)  -- the nearest armed gun turret of hers within `reach` off every seen
--                               nest's and wave's danger, whatever units stand round it or on the
--                               way (from units that outrun her: P28, a flight goes to our
--                               turrets -- a clearing's backline among them -- and circles them)
--   caught_refuge(e, group, reach) -- turret_refuge when units of `group` outrun her, else nil
--                               (every branch of a flight goes there while one exists)
--   refuge(cid, e, reach, may_join) -- the nearest safe gun turret or guard that may join her
--                               within `reach` (no base: a fight there, not a hiding place), or nil
--   reach(e, group)          -- how far a flight from `group` goes: out of her watch of its
--                               farthest unit (combat_threat.WATCH beyond its spread round its
--                               centre), plus what its fastest unit gains on her over its
--                               pursuit time; at least her sight
--   cost(e, q, group)        -- the threat on her straight way to q (the goal's measure): a flight
--                               keeps its goal while this is no higher than when it was picked
--   goal(cid, e, group, may_join, reach, flight) -- the flee goal `reach` tiles away and its
--                               cost; the flight's `turn` (one that made no progress: its count
--                               of turns) -- straight away from the group turned by
--                               TURNS[turn + 1], no haven blended; `unarmed` -- blended towards
--                               her haven, else her base (never away into the unknown) -- no
--                               base a wave is at, and never a goal deeper into a wave; never
--                               within her sight of a place of its fight's `failed` list, never
--                               on the group's side of her (toward_units: no goal flips back
--                               across the threats);
--                               one rule for every goal: of its candidate ways (TURNS round that
--                               direction, then straight to her base) the first safe one -- on
--                               known ground, off every seen nest and wave, no unit of the group
--                               near -- else the least threatened; nil at her base with every way
--                               threatened (she holds there)
--   leg_goal(cid, e, flight, group, may_join, left) -- the goal of a flight's next leg: nil under
--                               LEG_MIN left (at the flight's bound); its goal kept while not
--                               reached, its way crossing no seen nest's reach, not on the
--                               group's side of her and no more threatened (cost) than when it
--                               was picked -- a renewed flight is given its last goal to keep
--                               the same way (combat_loop.renew_flight); else a new one (goal)
--                               `left` tiles away, kept
--   off_mass(e, units, reach) -- a free spot `reach` tiles from her away from the densest side of
--                               `units` (their mean place; turned up to 90 degrees to known
--                               ground off a seen nest's reach, wave_safe), or nil: where a
--                               flight with no safe way on goes
--   wave_safe(e, q, from)    -- whether point `q` is safe from the waves at the base: off every
--                               wave's area and her watch round it, or -- `from` within that same
--                               wave -- farther from its centre than `from` (a way out of it); the
--                               one wave test of a goal, a haven and an escape spot
--   escaped(e, flight, group) -- whether the flight went its bounds (the group's pursuit distance
--                               and time) with no unit left in her watch and no worm in reach
--   known(e, q)              -- whether every chunk within the largest worm keep-off of q was seen
--   known_margin(e)          -- that keep-off (combat_threat.widest_reach of the worms)
--   way_clear(e, q, from)    -- whether her straight way (from `from`) to q is known ground off
--                               every seen nest; exposure(e, q, from): how much of it is not
--   way_enters(e, points)    -- the seen structure the way through `points` comes nearer to within
--                               its keep-off, or nil
local u = require("commands.init")
local threat = require("commands.combat_threat")
local nest_book = require("commands.nest_book")
local attack_book = require("commands.attack_book")
local roam_book = require("commands.roam_book")
local seen_map = require("commands.seen_map")
local way_walk = require("commands.combat_way_walk")

local M = {}

-- the turns (degrees) off her straight flight tried in order when its way crosses a seen nest
M.TURNS = { 0, 30, -30, 60, -60, 90, -90, 120, -120, 150, -150, 180 }
M.LEG_MIN = 2 -- tiles: a flight leg shorter than this is not walked (she is at its bound)
M.TRAIL_GAP = threat.SIGHT -- tiles between two points of her trail (each within her sight of the last)
M.TRAIL_POINTS = 4 -- points of her trail kept: her last 128 tiles (TRAIL_GAP x 4)
M.SIDE_EPSILON = 1e-6 -- the cosine a way at right angles to the group's side counts as (no float noise)
M.SPOT_PRECISION = 0.5 -- tiles: the step of the search for a free goal (a character's body: 0.4)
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
local function nest_at(e, q)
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
local function camp_danger(e, q)
  local camp = roam_book.camp_at(e.surface.index, q)
  if not camp then
    return nil
  end
  return { name = string.format("a camp of %d units", camp.units or 0), x = camp.x, y = camp.y }
end

-- What keeps her off point `q`: a seen structure's keep-off (nest_danger, `skip` aside) or a
-- camp's danger (roam_book) -- the one keep-off read of her ways -- or nil.
function M.keep_off(e, q, skip)
  return M.nest_danger(e, q, skip) or camp_danger(e, q)
end

function M.in_danger(e, p, wave_extra, skip)
  return M.nest_danger(e, p, skip)
    or attack_book.wave_at(e.surface.index, p, threat.WATCH + (wave_extra or 0))
end

function M.escapes(e, group)
  local gain = (group.speed or 0) - threat.run_speed(e)
  local gap = group.nearest and group.nearest.distance or 0
  return gain <= 0 or gain * (group.pursue_ticks or 0) < gap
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

-- The points of the straight way from `from` by (dx, dy) x `reach`, every SAMPLE_STEP at most, its
-- end the last.
local function samples(from, dx, dy, reach)
  local count = math.max(1, math.ceil(reach / M.SAMPLE_STEP))
  local out = {}
  for k = 1, count do
    local t = reach * k / count
    out[k] = { x = from.x + dx * t, y = from.y + dy * t }
  end
  return out
end

-- The threat on the straight way from `from` by (dx, dy) x `reach`: at each of its points one for
-- ground never seen (M.known), two for a seen nest's reach or -- `waves` -- nearer a group fled
-- from (roam_book) or in a wave's area, and one for each unit of `units` within her watch of it
-- that the way brings her nearer to; 0: a safe way.
-- Whether point `q` of a way from `from` lies nearer a group fled from, inside its danger.
local function towards_roam(si, from, q)
  local roam = roam_book.at(si, q)
  return roam ~= nil and u.distance(q, roam) < u.distance(from, roam)
end

local function way_threat(e, from, dx, dy, reach, units, waves)
  local si, total = e.surface.index, 0
  for _, q in ipairs(samples(from, dx, dy, reach)) do
    total = total + (M.known(e, q) and 0 or 1)
    -- (a turret -- no `waves` -- is a refuge from such a group)
    local moving = waves and (towards_roam(si, from, q) or attack_book.wave_at(si, q, threat.WATCH))
    if nest_at(e, q) or moving or camp_danger(e, q) then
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
local function threat_to(e, q, units, waves, from)
  local p = from or e.position
  local length = u.distance(p, q)
  if length == 0 then
    return 0
  end
  return way_threat(e, p, (q.x - p.x) / length, (q.y - p.y) / length, length, units, waves)
end

-- Whether the straight way from where she stands -- or `from` -- to `q` is safe ground off every
-- seen nest (a wave's area aside: a guard walks to it -- commands/combat_errand.lua's defence).
function M.way_clear(e, q, from)
  return M.exposure(e, q, from) == 0
end

-- The exposure of that way: its points on unseen ground or in a seen nest's or camp's danger
-- (way_threat; a stranded member's least exposed way home, commands/combat_stranded.lua).
function M.exposure(e, q, from)
  return threat_to(e, q, nil, false, from)
end

-- The seen structure or camp the way through `points` comes nearer to within its keep-off for
-- her body `e` (keep_off; leaving one she stands in is no approach), or nil -- looked at every
-- SAMPLE_STEP tiles of each leg.
function M.way_enters(e, points)
  local prev = points[1]
  for i = 2, #points do
    local from, to = points[i - 1], points[i]
    local count = math.max(1, math.ceil(u.distance(from, to) / M.SAMPLE_STEP))
    for k = 1, count do
      local q = { x = from.x + (to.x - from.x) * k / count, y = from.y + (to.y - from.y) * k / count }
      local rec = M.keep_off(e, q)
      if rec and u.distance(q, rec) < u.distance(prev, rec) then
        return rec
      end
      prev = q
    end
  end
  return nil
end

-- The direction (dx, dy) turned by `degrees`.
local function turned(dx, dy, degrees)
  local a = math.rad(degrees)
  return dx * math.cos(a) - dy * math.sin(a), dx * math.sin(a) + dy * math.cos(a)
end

local function unit(dx, dy)
  local length = math.sqrt(dx * dx + dy * dy)
  return length > 0 and dx / length or 0, length > 0 and dy / length or 0
end

function M.reach(e, group)
  local her = threat.run_speed(e)
  local gain = math.max(0, (group.speed or 0) - her) * (group.pursue_ticks or 0)
  local p = e.position
  local near = math.sqrt((p.x - group.x) ^ 2 + (p.y - group.y) ^ 2)
  return math.max(threat.SIGHT, threat.WATCH + (group.spread or 0) - near) + gain
end

-- Whether `q` lies within her sight of a place of `failed` (a goal her fight found among units).
local function failed_at(q, failed)
  for _, place in ipairs(failed or {}) do
    if u.distance(q, place) <= threat.SIGHT then
      return true
    end
  end
  return false
end

function M.wave_safe(e, q, from)
  local wave = attack_book.wave_at(e.surface.index, q, threat.WATCH)
  if not wave then
    return true
  end
  local inside = from and attack_book.wave_at(e.surface.index, from, threat.WATCH)
  return inside ~= nil and inside.wave == wave.wave and u.distance(q, wave) > u.distance(from, wave)
end

-- Whether `q` lies on the side of her (at `p`) the group's units are on: its way toward their
-- centre (a group with no units has no side).
local function toward_units(p, q, group)
  if not (group.units and #group.units > 0 and group.x) then
    return false
  end
  local dot = (q.x - p.x) * (group.x - p.x) + (q.y - p.y) * (group.y - p.y)
  return dot > M.SIDE_EPSILON * u.distance(p, q) * u.distance(p, group)
end

-- Whether point `q` is a safe haven from where she stands: off every seen nest's reach and every
-- wave's area (wave_safe: a gun turret in a base a wave is at is no haven either), the straight
-- way to it clear of them (`waves`: of the waves too) and bringing her nearer to no unit of
-- `units` (her fight's), and off her fight's `failed` places.
local function safe(e, q, waves, units, failed)
  local danger = nest_at(e, q) or not M.wave_safe(e, q)
  return not danger and not failed_at(q, failed) and threat_to(e, q, units, waves) == 0
end

-- Her base: her spiral's centre, else her force's spawn.
local function home_of(cid, e)
  local spiral = storage.scout_spiral and storage.scout_spiral[cid]
  return spiral and { x = spiral.cx, y = spiral.cy } or e.force.get_spawn_position(e.surface)
end

-- Her force's gun turrets within `reach` of her holding ammo (an empty one kills nothing).
local function armed_turrets(e, reach)
  local out = {}
  local found = e.surface.find_entities_filtered({
    position = e.position,
    radius = reach,
    force = e.force,
    type = "ammo-turret",
  })
  for _, turret in pairs(found) do
    local ammo = turret.get_inventory(defines.inventory.turret_ammo)
    if ammo and not ammo.is_empty() then
      out[#out + 1] = turret.position
    end
  end
  return out
end

-- The places she may run to (module header), in the haven order, each kind {points, waves}: her
-- force's armed gun turrets within `reach` (their way may cross a wave: a wave is fought there --
-- the turret itself never stands in one, safe), the guards `may_join` allows, her base.
local function havens(cid, e, reach, may_join, base)
  local turrets, guards = armed_turrets(e, reach), {}
  for other, c in pairs(storage.companions or {}) do
    if other ~= cid and c.entity and c.entity.valid and may_join(other, c) then
      guards[#guards + 1] = c.entity.position
    end
  end
  return { { turrets, false }, { guards, true }, { base and { home_of(cid, e) } or {}, true } }
end

-- The nearest safe haven of the first kind in the haven order that has one (`units`, `failed`:
-- safe's), or nil.
local function haven(cid, e, reach, may_join, base, units, failed)
  for _, kind in ipairs(havens(cid, e, reach, may_join, base)) do
    local best, best_distance = nil, math.huge
    for _, q in ipairs(kind[1]) do
      local distance = math.sqrt((q.x - e.position.x) ^ 2 + (q.y - e.position.y) ^ 2)
      if distance < best_distance and safe(e, q, kind[2], units, failed) then
        best, best_distance = q, distance
      end
    end
    if best then
      return best
    end
  end
  return nil
end

-- Her trail (note_trail) as ways from `p`, the oldest point first (her way in), each at most
-- `reach` long; none within ARRIVE.
local function trail_ways(cid, p, reach)
  local out = {}
  for _, q in ipairs(storage.combat_trail and storage.combat_trail[cid] or {}) do
    local length = u.distance(p, q)
    if length > u.ARRIVE then
      local dx, dy = unit(q.x - p.x, q.y - p.y)
      out[#out + 1] = { dx, dy, math.min(reach, length) }
    end
  end
  return out
end

-- Her trail noted (out of a fight: ground she walked unthreatened): her place once she is TRAIL_GAP
-- from its newest point, its newest TRAIL_POINTS kept.
function M.note_trail(cid, e)
  storage.combat_trail = storage.combat_trail or {}
  local trail = storage.combat_trail[cid] or {}
  storage.combat_trail[cid] = trail
  local last = trail[#trail]
  if last and u.distance(last, e.position) < M.TRAIL_GAP then
    return
  end
  trail[#trail + 1] = { x = e.position.x, y = e.position.y }
  if #trail > M.TRAIL_POINTS then
    table.remove(trail, 1)
  end
end

-- The flight's direction from where she stands (module header): away from the group's centre
-- (turned by the flight's `turn`), blended towards her haven `haven_q` when there is one.
local function heading(p, group, turn, haven_q)
  local ax, ay = unit(p.x - group.x, p.y - group.y)
  if turn then
    ax, ay = turned(ax, ay, M.TURNS[turn % #M.TURNS + 1])
  end
  if not haven_q then
    return ax, ay
  end
  local bx, by = unit(haven_q.x - p.x, haven_q.y - p.y)
  local dx, dy = unit(ax + bx, ay + by)
  if dx == 0 and dy == 0 then
    return ax, ay
  end
  return dx, dy
end

-- The ways a flight may take (module header): unarmed or stuck, her trail back first; away from
-- the group's centre blended towards her haven -- with none safe, away only (unarmed: her base) --
-- turned by each of TURNS, then straight to her base (unless she stands there), each {dx, dy,
-- length}. A base a wave is at is no haven and no way: never into the attack.
local function candidates(cid, e, group, may_join, reach, flight)
  local p = e.position
  local turn = flight.turn
  local home = home_of(cid, e)
  local home_hot = not M.wave_safe(e, home)
  local haven_q = not turn and haven(cid, e, reach, may_join, true, group.units, flight.failed) or nil
  if not turn and flight.unarmed and not home_hot then
    haven_q = haven_q or home
  end
  local dx, dy = heading(p, group, turn, haven_q)
  local out = (flight.unarmed or turn) and trail_ways(cid, p, reach) or {}
  for _, degrees in ipairs(M.TURNS) do
    local tx, ty = turned(dx, dy, degrees)
    out[#out + 1] = { tx, ty, reach }
  end
  local to_home = u.distance(p, home)
  if to_home > u.ARRIVE and not home_hot then
    local hx, hy = unit(home.x - p.x, home.y - p.y)
    out[#out + 1] = { hx, hy, math.min(reach, to_home) }
  end
  return out
end

-- The threat on her straight way to `q` from `group`'s units, nests and waves (a goal's measure).
function M.cost(e, q, group)
  return threat_to(e, q, group.units, true)
end

-- The end of `way` from `p` as a spot her body stands on (a goal on a building or water is no
-- goal): the nearest free one within half the way's length, or nil.
local function free_end(e, p, way)
  local q = { x = p.x + way[1] * way[3], y = p.y + way[2] * way[3] }
  return e.surface.find_non_colliding_position(e.name, q, way[3] / 2, M.SPOT_PRECISION)
end

-- The flee goal (module header): of the candidate ways' goals, the least threatened (way_threat),
-- the candidate order breaking ties -- never a goal in a wave unless it leads out of it (wave_safe)
-- nor in a worm's range; the first of them in that order whose straight way her body walks in its
-- first stretch (combat_way_walk.blocked, looked at lazily: the best first, none after the first
-- walkable), else the best; nil when every way is threatened and she stands at her base -- she
-- holds there.
function M.goal(cid, e, group, may_join, reach, flight)
  local p = e.position
  local goals = {}
  for i, way in ipairs(candidates(cid, e, group, may_join, reach, flight)) do
    local q = free_end(e, p, way)
    local barred = not q or failed_at(q, flight.failed) or nest_at(e, q) or not M.wave_safe(e, q, p)
    if not (barred or toward_units(p, q, group)) then
      goals[#goals + 1] = { q = q, cost = threat_to(e, q, group.units, true), order = i }
    end
  end
  table.sort(goals, function(a, b)
    return a.cost < b.cost or (a.cost == b.cost and a.order < b.order)
  end)
  if #goals == 0 or (goals[1].cost > 0 and u.distance(p, home_of(cid, e)) <= u.ARRIVE) then
    return nil
  end
  for _, one in ipairs(goals) do
    if not way_walk.blocked(e, p, one.q) then
      return one.q, one.cost
    end
  end
  return goals[1].q, goals[1].cost
end

-- Whether her straight way to `q` crosses a seen nest's reach (a nest seen since the goal was
-- picked drops it, whatever the way's summed threat).
local function crosses_nest(e, q)
  local p = e.position
  local length = u.distance(p, q)
  if length == 0 then
    return nest_at(e, q) ~= nil
  end
  for _, point in ipairs(samples(p, (q.x - p.x) / length, (q.y - p.y) / length, length)) do
    if nest_at(e, point) then
      return true
    end
  end
  return false
end

-- Whether the flight's goal `goal` is kept (module header).
local function keeps(e, flight, goal, group)
  return u.distance(e.position, goal) > u.ARRIVE
    and not crosses_nest(e, goal)
    and not toward_units(e.position, goal, group)
    and not failed_at(goal, flight.failed)
    and M.cost(e, goal, group) <= flight.goal_cost
end

function M.leg_goal(cid, e, flight, group, may_join, left)
  if left < M.LEG_MIN then
    return nil
  end
  local goal = flight.goal
  if goal and keeps(e, flight, goal, group) then
    return goal
  end
  flight.goal, flight.goal_cost = M.goal(cid, e, group, may_join, left, flight)
  return flight.goal
end

function M.escaped(e, flight, group)
  local far = u.distance(e.position, flight.from) >= flight.distance
  return far and game.tick - flight.started >= flight.ticks and #group.units + #group.worms == 0
end

function M.off_mass(e, units, reach)
  local sx, sy, n = 0, 0, 0
  for _, one in ipairs(units or {}) do
    if one.entity.valid then
      sx, sy, n = sx + one.entity.position.x, sy + one.entity.position.y, n + 1
    end
  end
  if n == 0 then
    return nil
  end
  local p = e.position
  local dx, dy = unit(p.x - sx / n, p.y - sy / n)
  if dx == 0 and dy == 0 then
    dx = 1
  end
  for _, degrees in ipairs({ 0, 30, -30, 60, -60, 90, -90 }) do
    local tx, ty = turned(dx, dy, degrees)
    local q = free_end(e, p, { tx, ty, reach })
    if q and M.known(e, q) and not nest_at(e, q) and M.wave_safe(e, q, p) then
      return q
    end
  end
  return nil
end

function M.haven(cid, e, reach, may_join, units, failed)
  return haven(cid, e, reach, may_join, true, units, failed)
end

function M.turret_refuge(e, reach)
  local best, best_distance = nil, math.huge
  for _, q in ipairs(armed_turrets(e, reach)) do
    local distance = u.distance(e.position, q)
    if distance < best_distance and not nest_at(e, q) and M.wave_safe(e, q) then
      best, best_distance = q, distance
    end
  end
  return best
end

function M.caught_refuge(e, group, reach)
  if not (group.units and #group.units > 0) or M.escapes(e, group) then
    return nil
  end
  return M.turret_refuge(e, reach)
end

function M.refuge(cid, e, reach, may_join)
  local q = haven(cid, e, reach, may_join, false)
  return q and math.sqrt((q.x - e.position.x) ^ 2 + (q.y - e.position.y) ^ 2) <= reach and q or nil
end

return M

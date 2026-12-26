-- The way she takes off the course of a group that comes at her unseen (factorio-ai docs/combat.md
-- 3.4, 3.7; P28: she keeps her distance; commands/combat_aside.lua says when).
--
-- Why: a way off a course is good only when the group really passes out of its sight of her: the
-- least threatened way may lie straight across, too short to get her off in time, and a way off one
-- group may lead at another. So each way is judged by where she, the group and every other booked
-- group are while she walks it, never by the threat round its end alone. And what stands on a way may
-- cost her a step or all her time: round a tree she loses nothing, round a lake or a long wall she may
-- have to run at the group first. So a way is no straight line, it is the one her body can walk.
-- What:
-- - sight_round(e, group): the tiles round `group`'s centre in which one of its units sees her before
--   her next look (its spread, combat_threat.sight_of);
-- - pick(e, group): her way off the course of `group` ({x, y, run}: `run` {x, y} its run per tick), as
--   its end {x, y}, or nil with none free. The ways tried lead off its run at the angle at which one
--   slower than it gets farthest from its line (cosine her speed by its), at TURNS degrees more or less
--   of it, on her own side of the line, then on the other. Never on ground no one saw
--   (seen_map.seen_goal), into a seen nest's keep-off, a wave's hits or the sight of another group
--   (free), nor again one of this step aside whose walk led nowhere (leads_nowhere).
--   The one with the most room left wins: how far out of their sight of her the groups pass her when she
--   walks it round what stands on it (combat_way_walk.track) as long as she may step aside
--   (combat_aside: its deadline), or to where it is cut, and stands then -- before a group about her own
--   pace the most distance lies straight ahead, and it is behind her still when that time is over.
--   Where they miss her on none, only a way her body walks at once (combat_way_walk.blocked) is taken.
--   The ways found obstructed are told in one line, again only once they are other ones or she stands on
--   other ground;
-- - free(e, q, group): whether her way to `q` leads into none of those now, nor her walk aside nowhere
--   (asked again as she walks it: another way is taken while there is time).
-- storage.combat_loop[cid].tried = {dead = {{x, y}, ...}, told = {ways, x, y}: the tried ways last told
--   as obstructed and where she stood}: on the record of her step aside, gone with it (the choice that
--   begins one is made before its record stands: its line may be told once more).
local u = require("commands.init")
local attack_book = require("commands.attack_book")
local combat_log = require("commands.combat_log")
local flight_way = require("commands.combat_flight")
local geometry = require("commands.geometry")
local ground = require("commands.combat_flight_ground")
local reservations = require("commands.reservations")
local roam_book = require("commands.roam_book")
local seen_map = require("commands.seen_map")
local threat = require("commands.combat_threat")
local walks = require("commands.walk")
local walk_path = require("commands.walk_path")
local wave_way = require("commands.combat_wave_way")
local way_walk = require("commands.combat_way_walk")

local M = {}

local TURNS = { 0, 20, -20, 40, -40 } -- degrees off the angle that gets her farthest from the line
local STANDING = { x = 0, y = 0 }
local SAME_WAY = math.cos(math.rad(10)) -- the cosine between two ways that are one: half of TURNS' step

function M.sight_round(e, group)
  local sight = 0
  for _, one in ipairs(group.units) do
    sight = math.max(sight, threat.sight_of(e, one.entity) or 0)
  end
  return group.spread + sight
end

-- The least distance between two things, `offset` {x, y} apart now, that part by `by` {x, y} a tick,
-- within `ticks`.
local function least_gap(offset, by, ticks)
  local square = by.x * by.x + by.y * by.y
  local nearest = square > 0 and -(offset.x * by.x + offset.y * by.y) / square or 0
  local at = math.min(ticks, math.max(0, nearest))
  return u.distance({ x = offset.x + by.x * at, y = offset.y + by.y * at }, STANDING)
end

-- How the place of one who walks from `from` to `to` changes a tick, seen from the group `one`
-- ({x, y, run}).
local function drift(from, to, speed, one)
  local ux, uy = geometry.heading(from, to)
  return { x = ux * speed - one.run.x, y = uy * speed - one.run.y }
end

-- The least distance between her and the group `one` over her walk of `way`.
local function gap_on(e, way, one)
  local p = e.position
  local by = drift(p, way.q, threat.run_speed(e), one)
  return least_gap({ x = p.x - one.x, y = p.y - one.y }, by, way.ticks)
end

-- The least distance between them while the course of `one` lasts: she walks through the points of
-- `track`, then stands.
local function gap_past(e, track, one)
  local at, speed, least = e.position, threat.run_speed(e), math.huge
  local offset = { x = at.x - one.x, y = at.y - one.y }
  for _, point in ipairs(track) do
    local by, ticks = drift(at, point, speed, one), u.distance(at, point) / speed
    least = math.min(least, least_gap(offset, by, ticks))
    offset = { x = offset.x + by.x * ticks, y = offset.y + by.y * ticks }
    at = point
  end
  return math.min(least, least_gap(offset, { x = -one.run.x, y = -one.run.y }, math.huge))
end

-- The booked groups near her but `group`, where they are now, each {x, y, run, sight}.
local function others(e, group)
  local p, out = e.position, {}
  local box = { x1 = p.x - threat.SIGHT, y1 = p.y - threat.SIGHT, x2 = p.x + threat.SIGHT,
    y2 = p.y + threat.SIGHT }
  for _, near in ipairs(roam_book.groups_near(e.surface.index, box)) do
    local rec, at = near.rec, near.centre
    if u.distance(at, group) > group.spread + u.ARRIVE then
      out[#out + 1] = { x = at.x, y = at.y, run = rec.heading or STANDING,
        sight = (rec.spread or 0) + (rec.sight or 0) }
    end
  end
  return out
end

-- Whether `way` leads into the sight of one of the groups `list` -- of one she stands in the sight of:
-- nearer to it than she is.
local function meets(e, way, list)
  for _, one in ipairs(list) do
    if gap_on(e, way, one) < math.min(one.sight, u.distance(e.position, one) - u.ARRIVE) then
      return true
    end
  end
  return false
end

-- Her straight way to `q`.
local function way_to(e, q)
  return { q = q, ticks = u.distance(e.position, q) / threat.run_speed(e) }
end

-- Whether `way` enters no seen nest's keep-off, no wave's hits and the sight of none of `list`.
local function clear(e, way, list)
  return not (ground.nest_at(e, way.q) or ground.nest_on_leg(e, e.position, way.q))
    and attack_book.wave_at(e.surface.index, way.q, 0) == nil
    and not meets(e, way, list)
end

-- The record of the step aside companion `cid` is in, or nil.
local function step_aside(cid)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  return rec and rec.state == "aside" and rec or nil
end

-- Whether her `walk` aside leads nowhere: the pathfinder found no route to its goal -- its first verdict
-- counts: a second one costs her the distance she keeps --, or the walk was given up (walk_end: no spot
-- to stand on at its goal).
local function leads_nowhere(walk)
  return walk.ended == "unreachable" or walk_path.no_route(walk, 1) ~= nil
end

function M.free(e, q, group)
  local rec = step_aside(reservations.cid_of(e))
  local nowhere = rec and rec.walk and leads_nowhere(rec.walk)
  return not nowhere and clear(e, way_to(e, q), others(e, group))
end

-- The way {dx, dy} from where she stands to the spot she can stand on at her sight's end, or where the
-- seen map ends before (`cut`); nil: no way.
local function way_along(e, dx, dy)
  local spot = flight_way.free_end(e, e.position, { dx, dy, threat.SIGHT })
  local q = seen_map.seen_goal(e.surface.index, e.position, spot)
  local way = q and way_to(e, q)
  if way then
    way.cut = u.distance(q, spot) > 0
  end
  return way
end

-- The ways tried (module header: pick), each {dx, dy}, in their order.
local function directions(e, group)
  local hx, hy = geometry.unit(group.run.x, group.run.y)
  local nx, ny = wave_way.across(e.position, group, hx, hy)
  local best, out = math.acos(math.min(1, threat.run_speed(e) / group.speed)), {}
  for _, side in ipairs({ 1, -1 }) do
    for _, turn in ipairs(TURNS) do
      local angle = best + math.rad(turn)
      local along, off = math.cos(angle), math.sin(angle) * side
      out[#out + 1] = { hx * along + nx * off, hy * along + ny * off }
    end
  end
  return out
end

-- The points she walks through on `way` in `ticks` (combat_way_walk.track): past its end straight on, on
-- one cut there no farther.
local function track_of(e, way, ticks)
  local p, tiles = e.position, ticks * threat.run_speed(e)
  local track = way_walk.track(e, way.q, tiles)
  local walked, at = walks.way_length(p, track), track[#track]
  if at == way.q and not way.cut then
    local ux, uy = geometry.heading(p, at)
    track[#track + 1] = { x = at.x + ux * (tiles - walked), y = at.y + uy * (tiles - walked) }
  end
  return track
end

-- How far out of their sight of her, at the least, `group` and those of `list` on their way pass her on
-- `track` (negative: one of them sees her).
local function spare_on(e, track, group, list)
  local spare = gap_past(e, track, group) - M.sight_round(e, group)
  for _, one in ipairs(list) do
    if one.run ~= STANDING then
      spare = math.min(spare, gap_past(e, track, one) - one.sight)
    end
  end
  return spare
end

-- Whether way `a` comes before `b`: the one with more room, then the first tried.
local function before(a, b)
  return a.spare > b.spare or (a.spare == b.spare and a.order < b.order)
end

-- What companion `cid` keeps of her step aside under way (module header), the goal of her last walk
-- among its dead ends when it led nowhere.
local function memory_of(cid)
  local rec = step_aside(cid)
  if not rec then
    return { dead = {} }
  end
  rec.tried = rec.tried or { dead = {} }
  local walk = rec.walk
  if walk and leads_nowhere(walk) then
    table.insert(rec.tried.dead, { x = walk.target.x, y = walk.target.y })
  end
  return rec.tried
end

-- Whether her way to `q` is one to a place of `dead`.
local function tried_in_vain(e, q, dead)
  local ux, uy = geometry.heading(e.position, q)
  for _, place in ipairs(dead) do
    local vx, vy = geometry.heading(e.position, place)
    if ux * vx + uy * vy >= SAME_WAY then
      return true
    end
  end
  return false
end

-- The ticks companion `cid` may still step aside from `group` (combat_aside: its deadline).
local function ticks_left(cid, group)
  local rec = step_aside(cid)
  return rec and math.max(0, rec.deadline - game.tick) or group.pursue_ticks
end

-- The ways she may take off the course of `group`, the best first (before).
local function ways_off(e, group, dead)
  local list, ways = others(e, group), {}
  local ticks = ticks_left(reservations.cid_of(e), group)
  for order, direction in ipairs(directions(e, group)) do
    local way = way_along(e, direction[1], direction[2])
    if way and clear(e, way, list) and not tried_in_vain(e, way.q, dead) then
      way.order, way.spare = order, spare_on(e, track_of(e, way, ticks), group, list)
      ways[#ways + 1] = way
    end
  end
  table.sort(ways, before)
  return ways
end

-- The way she takes of `ways` (module header: pick) or nil, and those found obstructed on the search,
-- each with the place `at` where her body does not fit.
local function chosen(e, ways)
  local obstructed = {}
  for _, way in ipairs(ways) do
    way.at = way_walk.blocked(e, e.position, way.q)
    if way.at then
      obstructed[#obstructed + 1] = way
    end
    if way.spare > 0 or not way.at then
      return way, obstructed
    end
  end
  return nil, obstructed
end

-- Whether the obstructed ways `key` were told already, from ground within the stretch looked at.
local function told_already(e, told, key)
  local stretch = threat.run_speed(e) * way_walk.CHECK_TICKS
  return told ~= nil and told.ways == key and u.distance(e.position, told) <= stretch
end

-- The ways `obstructed` and the one `taken` told (module header).
local function tell(cid, e, memory, obstructed, taken)
  local orders, places = {}, {}
  for i, way in ipairs(obstructed) do
    orders[i] = way.order
    places[i] = string.format("(%.1f,%.1f) at (%.1f,%.1f)", way.q.x, way.q.y, way.at.x, way.at.y)
  end
  table.sort(orders)
  local key = table.concat(orders, ",")
  if key == "" or told_already(e, memory.told, key) then
    return
  end
  memory.told = { ways = key, x = e.position.x, y = e.position.y }
  local goal = taken and string.format("she takes (%.1f,%.1f)", taken.q.x, taken.q.y) or "no way left"
  combat_log.change(cid, e, "aside-obstructed", "ways " .. table.concat(places, ", "), goal)
end

function M.pick(e, group)
  local cid = reservations.cid_of(e)
  local memory = memory_of(cid)
  local taken, obstructed = chosen(e, ways_off(e, group, memory.dead))
  tell(cid, e, memory, obstructed, taken)
  return taken and taken.q
end

return M

-- Where a nest clearing's backline stands: its line of turrets on the arc round the nest and the home behind
-- them (factorio-ai docs/combat.md 3.5, "The backline's geometry"; P28) -- for commands/nest_backline.lua,
-- which judges how many turrets it takes and who sets them.
--
-- Why: the units come at once when a spawner is shot (its call for help) or a member walks within their
-- sight, so the turrets stand where no unit sees them and every unit has to pass them; and one line with
-- its home behind it is what a member can return to.
-- What:
-- - site(group, parts, evo, plan, gather, turret, left): the line of `plan` ({count, each, ammo, centre}) of
--   the gun turret `turret` round the nest `parts`, its members gathered at `gather`, the turrets `left` by
--   an earlier order in it where they serve (nest_backline_adopt): {at = its new spots, kept, moving, taken,
--   turrets}, plan.radius, plan.home and plan.wide ({radius, clear, parts}: the circle that keeps the `clear`
--   tiles off every part) set; or nil, why and whether its search carried on. Every test of a backline's
--   place is asked here, whether it is judged or moved;
-- - its spots lie on the arc round the nest's centre, within the half circle facing the gather point, nearest
--   to that point first, where a turret stands or only trees and rocks do (nest_turret_spots); each past
--   every part of the nest by the units' sight and the turret's range, off every other seen structure's
--   keep-off and the nest's own worms', out of the sight of every unit seen now. The arc's radius steps out
--   from that clearance to the gather point's, the lure's catch radius or the clearance past the nest's
--   spread, whichever is farthest (the turret's range is the game's, a mod's may be 100). It is one line --
--   each turret within twice the turret's range of the next, so their fires meet --, the kept turrets in it,
--   with a home behind it; none beside those: they are all set again. One she cannot fetch round the arc
--   without entering a danger stays where it stands till the nest is done;
-- - the home: where a member returns to and runs round: behind the line by HOME_BACK tiles, away from the
--   nest's centre, as sound as a spot; one farther from the lure's stand than a defender lets her run (its
--   pursuit, or -- faster than her -- the run before it closes her gun's range): "lure: the backline's home
--   lies N tiles from the lure, NAME wins past L (why)";
-- - no line on the whole arc: "place: none for N gun turrets of the backline at (x,y) (arc round (cx,cy) of P
--   parts, radius R1-R2, C off the nest; arc places off: TEST COUNT, ...)" -- the radii tried, the clearance
--   off every part, the places tried counted by the first test each failed (near the nest, another
--   structure's keep-off, a worm's reach, units in sight, ground; the lines with no home behind them) --,
--   ", the search past its bound of K orders" after the radii when it ended there (nest_arc_search.bound);
--   "home: no place ..." where turrets fit and only the home behind them did not; a search past
--   nest_arc_search.BUDGET places is carried on: "place: the backline's arc searched to radius R, C off the
--   nest (N places this order; carried on)";
-- - home_at(e, centre, middle, sound): the home behind `middle` -- HOME_BACK farther from `centre`, then
--   farther back and to either side along the arc by a spot's gap --, her body placeable there (no water,
--   cliff or building) and `sound(point)` true; or nil;
-- - sight(kinds): the farthest a unit of `kinds` sees (its prototype's vision_distance; plan.sight): what
--   stands nearer one of its units rouses it.
local u = require("commands.init")
local geometry = require("commands.geometry")
local nest_book = require("commands.nest_book")
local seen_map = require("commands.seen_map")
local spots = require("commands.nest_turret_spots")
local units = require("commands.nest_units_judge")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local adopting = require("commands.nest_backline_adopt")
local way = require("commands.nest_backline_way")
local arc_search = require("commands.nest_arc_search")

-- How far from its spawner a unit of a nest rests (tiles; factorio-ai docs/combat.md 3.5: read in five games,
-- 2998 of 3012 units within it; the prototype's spawning_radius, 2, is less).
local RESTS = 6
-- How much farther from its spawner one of them strolls (tiles: units were read up to 11 off theirs).
local STROLLS = 5

local M = {}

-- tiles behind the arc's middle a member returns to: a turret spot's gap and her walk's arrival,
-- so she stands clear of the turrets and every unit coming at her passes them
M.HOME_BACK = spots.SPOT_GAP + u.ARRIVE

-- Whether no seen structure but the nest's own (`own`: unit -> true) holds `spot` in its keep-off.
local function off_others(e, own)
  return function(spot)
    return flight_way.in_danger(e, spot, nil, own) == nil
  end
end

-- The tiles of the lure's run a defender `name` lets her make (the prototypes'): no farther than
-- its pursuit (max_pursue_distance); none when its attack's range reaches the `gap` it starts
-- from (her gun's range at her shot: a spitter outranging the pistol hits her at once); one faster
-- than her run `run_speed` no farther than she gets before it closes the gap to its range:
-- (gap - range) x her speed / (its speed - hers); the reason named ("range ...": a reason the
-- submachine gun's range removes -- nest_safety asks it).
local function run_limit(name, gap, run_speed)
  local proto = prototypes.entity[name]
  local limit, why = proto.max_pursue_distance or math.huge, "pursuit"
  local speed, reach = proto.speed or 0, proto.attack_parameters and proto.attack_parameters.range or 0
  if reach >= gap then
    return 0, string.format("range %.0f from her stand %.0f off it", reach, gap)
  end
  local caught = speed > run_speed and (gap - reach) * run_speed / (speed - run_speed) or math.huge
  if caught < limit then
    limit, why = caught, string.format("speed %.2f to her %.2f, range %.1f", speed, run_speed, reach)
  end
  return limit, why
end

-- The distance from `p` to the nearest part of the nest.
local function nearest(parts, p)
  local best = math.huge
  for _, rec in ipairs(parts) do
    best = math.min(best, u.distance(p, rec))
  end
  return best
end

-- The shortest lure's run any defender of the nest lets her make (run_limit over every unit its
-- spawners send) and that defender's name and why; math.huge when it sends none.
local function shortest_run(group, parts, evo)
  local gap, run_speed = group[1].nums.range - u.ARRIVE, threat.run_speed(group[1].e)
  local shortest, who, why = math.huge, nil, nil
  for _, rec in ipairs(parts) do
    for _, name in ipairs(rec.type == "unit-spawner" and units.spawned(rec.name, evo) or {}) do
      local limit, cause = run_limit(name, gap, run_speed)
      if limit < shortest then
        shortest, who, why = limit, name, cause
      end
    end
  end
  return shortest, who, why
end

-- Why the lure's run -- from her stand, her gun's range less her arrival off a unit resting before the part
-- nearest the home (nest_fight's lure: the unit nearest the home; RESTS), back to the home -- is one a
-- defender wins (run_limit: it catches her before the turrets or gives up the chase; P28: the
-- lured units follow to the turrets and reach them behind her), or nil.
local function lost_run(group, parts, evo, home)
  local run = nearest(parts, home) - RESTS - (group[1].nums.range - u.ARRIVE)
  local limit, name, why = shortest_run(group, parts, evo)
  if run <= limit then
    return nil
  end
  local text = "lure: the backline's home lies %.0f tiles from the lure, %s wins past %.0f (%s)"
  return string.format(text, run, name, limit, why)
end

-- The farthest arc radius round `centre` whose home may still win the lure's run (lost_run): the
-- home lies HOME_BACK behind the arc, so from a radius past her stand's gap + the shortest run +
-- the farthest part's distance from the centre - HOME_BACK the run is lost to a defender; 0 when
-- no defender chases.
local function catch_radius(group, parts, evo, centre)
  local shortest = shortest_run(group, parts, evo)
  if shortest == math.huge then
    return 0
  end
  local lured = group[1].nums.range - u.ARRIVE + RESTS
  return lured + shortest - M.HOME_BACK + nest_book.spread(parts, centre)
end

function M.sight(kinds)
  local most = 0
  for _, name in ipairs(kinds) do
    most = math.max(most, prototypes.entity[name].vision_distance or 0)
  end
  return most
end

-- The arc's clearance off every part: no unit resting round a part (RESTS) sees a spot (its sight), none
-- there is in a turret's range (+ ARRIVE: her placing).
local function clearance(sight, turret)
  return RESTS + math.max(sight, turret.range + u.ARRIVE)
end

-- Why a place of the backline (a turret's spot, a standing turret adopted, its home) is not
-- sound, or nil when it is: within `clear` tiles of a part of the nest ("near the nest"), in
-- another seen structure's keep-off (off_others: "another structure's keep-off") or in the
-- keep-off of the nest's own worms (combat_threat.off_worms, a worm's spit reaches no turret: "a
-- worm's reach").
local function unsound_at(e, own, parts, clear)
  local others, worms = off_others(e, own), nest_book.worms_of(parts)
  return function(spot)
    if nearest(parts, spot) < clear then
      return "near the nest"
    elseif not others(spot) then
      return "another structure's keep-off"
    elseif not threat.off_worms(e, spot, worms) then
      return "a worm's reach"
    end
    return nil
  end
end

-- a place that passed every test (a window with too few of them side by side places nothing)
local FIT = "fit, too few side by side"
-- a line of them all that is no backline (line_at)
local SPLIT, HOMELESS = "lines too far from the standing turrets", "lines with no home behind them"
-- the refusals of an arc searched whole
local NO_PLACE = "place: none for %d gun turrets of the backline at (%.0f,%.0f)"
local NO_HOME = "home: no place for the backline's home behind any line of %d gun turrets at (%.0f,%.0f)"

-- Whether a new spot fits: sound (unsound_at), out of the sight `seen` (a stroll nearer counted) of
-- every enemy unit seen there now (seen_map.seen_units: her placing rouses none; what no one sees is
-- not read) and on ground a turret stands on once she fells its trees and rocks
-- (nest_turret_spots.state); each place counted in the search's tally by its first failed test, or as
-- FIT -- the refusal of an arc with no place names them (B1: why nothing is placed) -- and in its
-- `tested` (nest_arc_search.BUDGET).
local function fitting(e, unsound, seen, search)
  local tally = search.tally
  return function(spot)
    local why = unsound(spot)
      or (#seen_map.seen_units(e.surface, spot, seen) > 0 and "units in sight")
      or (not spots.state(e.surface, e.force, spot) and "ground")
    local key = why or FIT
    tally[key] = (tally[key] or 0) + 1
    search.tested = search.tested + 1
    return not why
  end
end

function M.home_at(e, centre, middle, sound)
  local first = u.toward(centre, middle, u.distance(centre, middle) + M.HOME_BACK)
  local bx, by = geometry.unit(first.x - centre.x, first.y - centre.y)
  for back = 0, 2 * spots.SPOT_GAP do
    for _, side in ipairs({ 0, 1, -1, 2, -2 }) do
      local q = {
        x = first.x + bx * back - by * side * spots.SPOT_GAP,
        y = first.y + by * back + bx * side * spots.SPOT_GAP,
      }
      if e.surface.can_place_entity({ name = e.name, position = q, force = e.force }) and sound(q) then
        return q
      end
    end
  end
  return nil
end

-- The backline of `plan` as one line at its radius, at most `most` of the turrets `left` kept where they
-- stand: {at = its new spots (nil: none found), kept, moving, taken, turrets (adopting.standing's), home}.
-- Why: turrets kept on one side of the nest and new spots on the other are no backline -- neither part
-- covers the other. The home lies behind the line's own radius: the middle of a line bent round the nest is
-- nearer the nest than its turrets are.
local function line_at(group, plan, left, most, search, tests)
  local e, tally = group[1].e, search.tally
  local kept, moving, taken, turrets = adopting.standing(group, left, plan, tests.sound, most)
  local line = { kept = kept, moving = moving, taken = taken, turrets = turrets }
  local function stands(at)
    local all = {}
    for _, list in ipairs({ at, taken }) do
      for _, p in ipairs(list) do
        all[#all + 1] = p
      end
    end
    local middle, one_line = spots.middle_of(all), spots.together(all, tests.link)
    middle = u.toward(plan.centre, middle, math.max(plan.radius, u.distance(plan.centre, middle)))
    line.home = one_line and M.home_at(e, plan.centre, middle, tests.sound) or nil
    if not line.home then
      local why = one_line and HOMELESS or SPLIT
      tally[why] = (tally[why] or 0) + 1
    end
    return line.home ~= nil
  end
  if #taken == plan.count then
    line.at = stands({}) and {} or nil
    return line
  end
  line.at = spots.pick_along(e.surface, e.force, plan.centre, search.gather, plan.radius,
    plan.count - #taken, taken, tests.fits, stands)
  return line
end

-- The backline's arc (P28 by the game's numbers, docs/combat.md "The backline's geometry"):
-- `plan.radius` set to the nearest radius round the nest's centre whose spots fit (fitting) with
-- each spot past every part -- measured from the part, never the centre: a nest's far side sets
-- no distance on the near one -- by the defenders' sight and by the turret's range + ARRIVE (her
-- placing rouses no unit, its turrets fire at nothing of the nest before the lure, and the lure's
-- run back is short), from that clearance stepping out by a spot's gap to the gather point's
-- radius, the lure's catch radius (catch_radius) or the clearance past the nest's spread -- where
-- every place is off every part, whatever the turret's range (a mod's may be far past the gather
-- point) --, whichever is farthest; a home there the lure cannot reach is the judge's own refusal
-- (lost_run, "lure: ..."); at each radius the spots side by side with a home behind them (line_at):
-- beside the standing turrets that serve there, else -- all of those set again -- anywhere within the
-- half circle facing the gather point (spots.pick_along). The search runs on over orders
-- (nest_arc_search: at most its BUDGET of places per order, the gather point and the outer radius of
-- its start, ended at its bound); every search that ends is forgotten, the next plan starts afresh.
-- Its line (line_at's; no spots: none fit, or the search carried on) and the search (its tally,
-- radii, `carried` when it stopped short).
local function arc(group, own, parts, evo, plan, gather, turret, left)
  local e, centre, seen = group[1].e, plan.centre, plan.sight + STROLLS
  local clear = clearance(plan.sight, turret)
  local unsound = unsound_at(e, own, parts, clear)
  local outer = math.max(u.distance(centre, gather), catch_radius(group, parts, evo, centre),
    clear + nest_book.spread(parts, centre))
  local search = arc_search.resume(centre, parts, arc_search.key(parts, plan.count, clear, seen), {
    radius = clear, first = clear, clear = clear, tally = {}, gather = gather, outer = outer,
  })
  search.carried, search.bound = nil, arc_search.bound(search, plan.count, #left > 0 and 2 or 1)
  plan.radius = search.radius
  plan.wide = { radius = clear + nest_book.spread(parts, centre), clear = clear, parts = parts }
  local tests = {
    link = 2 * turret.range, -- (neighbours no farther apart: their fires meet)
    fits = fitting(e, unsound, seen, search),
    sound = function(spot)
      return unsound(spot) == nil
    end,
  }
  while true do
    local line = line_at(group, plan, left, plan.count, search, tests)
    if not line.at and #line.taken > 0 then
      line = line_at(group, plan, left, 0, search, tests)
    end
    if line.at or plan.radius >= search.outer or search.orders >= search.bound then
      search.last = plan.radius
      return line, search
    end
    plan.radius = math.min(plan.radius + spots.SPOT_GAP, search.outer)
    if search.tested >= arc_search.BUDGET then
      search.radius, search.carried = plan.radius, true
      return line, search
    end
  end
end

-- Why an arc has no place: its search carried on to the next order ("place: the backline's arc
-- searched to radius R ..."), or -- it ran out, or past its bound (nest_arc_search.bound) --
-- "place: none for N gun turrets of the backline ...", "home: no place ..." where turrets fit and only
-- the home behind them did not.
local function no_arc(search, missing, centre, part_count)
  if search.carried then
    arc_search.keep(search)
    local text = "place: the backline's arc searched to radius %.0f, %.0f off the nest (%d places"
      .. " this order; carried on)"
    return string.format(text, search.radius, search.clear, search.tested)
  end
  arc_search.forget(search)
  local head = string.format(search.tally[HOMELESS] and NO_HOME or NO_PLACE, missing, search.gather.x,
    search.gather.y)
  local arc_text = string.format("arc round (%.0f,%.0f) of %d parts, radius %.0f-%.0f, %.0f off the nest",
    centre.x, centre.y, part_count, search.first, search.last, search.clear)
  if search.last < search.outer then
    arc_text = string.format("%s, the search past its bound of %d orders", arc_text, search.bound)
  end
  return string.format("%s (%s; arc places off: %s)", head, arc_text, arc_search.told(search.tally))
end

-- Of the turrets `moving` (adopting.standing) those their holder of the `group` can fetch: her way round the
-- arc of `plan` from `gather` to it enters no danger but the nest's spawners.
local function fetched(group, parts, plan, gather, moving)
  local bodies, out, skip = {}, {}, way.own_spawners({ parts = parts })
  for _, m in ipairs(group) do
    bodies[m.cid] = m.e
  end
  for unit, rec in pairs(moving) do
    local e = bodies[rec.holder]
    local route = way.route(plan, gather, way.place_stand(plan, e, rec.turret.position))
    out[unit] = not way.enters(e, route, skip) and rec or nil
  end
  return out
end

function M.site(group, parts, evo, plan, gather, turret, left)
  local line, search = arc(group, nest_book.units_of(parts), parts, evo, plan, gather, turret, left)
  if not line.at then
    return nil, no_arc(search, plan.count - #line.taken, plan.centre, #parts), search.carried
  end
  arc_search.forget(search)
  plan.home, line.moving = line.home, fetched(group, parts, plan, gather, line.moving)
  local far = lost_run(group, parts, evo, plan.home)
  if far then
    return nil, far
  end
  return line
end

return M

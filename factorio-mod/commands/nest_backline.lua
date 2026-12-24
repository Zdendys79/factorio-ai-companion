-- A nest clearing's backline (zazemi) judged and planned (factorio-ai docs/combat.md 3.5; P28, his
-- words: far enough from the nest that its units are not triggered, at least three gun turrets --
-- more for more units -- in an arc whose centre lies about at the nest, each filled with
-- ammunition; the companions trigger the units and come back to it, its turrets kill them).
--
-- Why: the units are moving targets the turrets kill best; the companions' job is the fixed ones.
-- The units come at once when a spawner is shot (its call for help) or a member walks within their
-- sight, so the turrets stand where no unit sees them and every unit has to pass them.
-- What:
-- - home(centre, middle): where a member returns to and runs round: behind the middle of the
--   backline's spots by HOME_BACK tiles, away from the nest's centre -- the judge takes the nearest
--   point behind it where her body stands and that is as sound as a spot; none: "home: no place
--   for the backline's home behind (x,y)"); home_at(e, centre, middle, sound): that point -- behind
--   `middle` (M.home, then farther back and to either side along the arc by a spot's gap), her
--   body placeable there (no water, cliff or building) and `sound(point)` true -- or nil;
-- - judge(group, parts, evo, gather, near): the backline the group places, or nil, why not, what
--   the members lack for it -- turrets and repair packs at once (step_cause.need, also: every "needs N"
--   below has its record there) -- and the backline it lacks them for, its spots shared out evenly (their
--   magazines are asked with them: nest_safety); nil, nil
--   when the nest needs none (no spawner) or the group can have none (the gun turret neither
--   researched nor held: the guns alone are judged then, nest_safety). The turrets' count: the
--   fewest, at least MIN_TURRETS, with which every unit the fight meets -- the nest's defenders or
--   the units seen near it, whichever more, and the camps booked there (`near`: nest_crowd.near, at the
--   strength they proved: nest_units_judge.fought) -- all at once
--   neither take the group below its reserve nor destroy a turret while the turrets and the guns
--   kill them (nest_units_judge.defenders_why), none: "gun: ..." the last count's cause; a home farther
--   from the lure's stand than a defender lets her run (its pursuit, or -- faster than her -- the
--   run before it closes her gun's range): "lure: the backline's home lies N tiles from the lure,
--   NAME wins past L (why)"; each turret's magazines its share of the rounds they fire; their
--   spots on the arc (arc: each spot past every part by the units' sight and the turret's range,
--   out to the gather point's radius, the lure's catch radius or that clearance past the nest's
--   spread, whichever is farthest (the turret's range is the game's, a mod's may be 100), side
--   by side within the half
--   circle facing the gather point, 90 degrees to either side of it) round the nest, nearest the gather point
--   (commands/nest_turret_spots.lua: where a turret stands or only trees and rocks do), off
--   every other seen structure's keep-off and the nest's own worms'; none: "place: none
--   for N gun turrets of the backline at (x,y) (arc round (cx,cy) of P parts, radius R1-R2, C
--   off the nest; arc places off: TEST COUNT, ...)" -- the arc's centre, the nest's parts, the
--   radii tried, the clearance off every part, the places
--   tried, counted by the first test each failed (near the nest, another structure's keep-off,
--   a worm's reach, units in sight, ground) -- ", the search past its bound of K orders" after
--   the radii when it ended there (nest_arc_search.bound); a search past nest_arc_search.BUDGET
--   places carried on to the next order: "place: the backline's arc searched to radius R, C off
--   the nest (N places this order; carried on)"; each
--   spot given to the member who places it, by what she holds (cid order); short of turrets:
--   "turret: #cid needs N gun turrets, holds H" -- each member's share, short of it or not, what the fight
--   asks of her (arms_asks.want) -- and the magazines are her ammo (nest_safety's ammo rule counts them);
--   with the repair packs usable (nest_backline_repair: the recipe unlocked or one held), the packs
--   the kept turrets' missing health and the damage the judge counts on each turret take; short:
--   "repair: #cid needs N repair packs, holds H" (each member's share, asked the same way);
--   {spots = {{x, y, placer}}, each, ammo, count, home, centre, radius, kept, moving, packs,
--   sight (the defenders' vision: nest_backline_place.set_hold)};
-- - sized(group, parts, evo, turret, near): the fewest gun turrets `turret` that win, or nil and why none do;
-- - grown(parts, near): what it is sized for: the units of `near` and one more of each spawner of `parts` --
--   they breed on while the group walks there, and one unit past the reckoned ended the order;
-- - usable(group): whether the group may have gun turrets (the recipe unlocked, or one held);
-- - free_turrets(m): the gun turrets member `m` ({cid, e}) holds that no task of hers reserved (a
--   defence group's: free_stock.of_step) -- the one count of the turrets she may set down
--   at a nest or a camp: the backline and its forward turrets, a camp's kit and her stand;
-- - camp_kit(group, count, holds): why a member lacks her even share of the `count` gun turrets a camp's
--   fight takes (nest_safety.judge_camp; `holds(m)`: those she has for her stand, camp_stand.holds)
--   ("turret: #cid needs N gun turrets, holds H"), or nil, each member's share asked of her (arms_asks);
-- - the turrets an earlier order left standing at the nest: nest_backline_adopt (kept, moving);
-- - resite(group, parts, evo, gather, backline, placed): the backline moved whole before any
--   turret stands, by the judge's own tests (site) for its whole count -- the turrets the order
--   adopted (`placed`, nest_clear's order.placed) judged anew on the new arc (kept, moving), the
--   new spots given as the judge gives them, the forward spots' turrets kept for them; true, or
--   false, why and whether its search carried on;
-- - magazines(backline, cid): the magazines member `cid` loads into her spots.
local u = require("commands.init")
local geometry = require("commands.geometry")
local nest_book = require("commands.nest_book")
local seen_map = require("commands.seen_map")
local tools = require("commands.combat_tools")
local spots = require("commands.nest_turret_spots")
local units = require("commands.nest_units_judge")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local Asks = require("commands.arms_asks")
local Free = require("commands.free_stock")
local adopting = require("commands.nest_backline_adopt")
local repair = require("commands.nest_backline_repair")
local arc_search = require("commands.nest_arc_search")
local step_cause = require("commands.step_cause")

-- what a member may lack of the backline: its refusal's kind and words
local TURRETS = { kind = "turret", text = "turret: #%d needs %d gun turrets, holds %d" }
local PACKS = { kind = "repair", text = "repair: #%d needs %d repair packs, holds %d" }

-- How far from its spawner a unit of a nest rests (tiles; factorio-ai docs/combat.md 3.5: read in five games,
-- 2998 of 3012 units within it; the prototype's spawning_radius, 2, is less).
local RESTS = 6

local M = {}

M.MIN_TURRETS = 3 -- his word: at least three gun turrets in the backline
M.STAND_TURRETS = 2 -- the most a stand sets down beside her (combat_stand_judge): a camp's kit
-- tiles behind the arc's middle a member returns to: a turret spot's gap and her walk's arrival,
-- so she stands clear of the turrets and every unit coming at her passes them
M.HOME_BACK = spots.SPOT_GAP + u.ARRIVE

function M.free_turrets(m)
  local held = tools.held(m.e, tools.TURRET)
  return math.max(0, (Free.of_step({ cid = m.cid }, tools.TURRET, held)))
end

-- The gun turrets member `m` has for the backline: her free ones and those of an earlier order
-- she picks up to set again (`moving`: cid -> count).
local function turrets_of(m, moving)
  return M.free_turrets(m) + (moving[m.cid] or 0)
end

function M.home(centre, gather)
  return u.toward(centre, gather, u.distance(centre, gather) + M.HOME_BACK)
end

function M.usable(group)
  return tools.usable(group, tools.TURRET)
end

function M.grown(parts, near)
  local spawners = 0
  for _, rec in ipairs(parts) do
    spawners = spawners + (rec.type == "unit-spawner" and 1 or 0)
  end
  local out = {}
  for key, value in pairs(near or {}) do
    out[key] = value
  end
  out.live = math.max(units.defenders(parts), out.live or 0) + spawners
  return out
end

-- The fewest turrets (at least MIN_TURRETS) that win the fight of every unit it meets beside the
-- group (`near`: nest_crowd.near, `grown`), the rounds they fire and the damage each takes; or nil and
-- the last count's cause.
function M.sized(group, parts, evo, turret, near)
  local beside = { turret = turret, on_turret = units.on_turret(turret) }
  near = M.grown(parts, near)
  local last
  for count = M.MIN_TURRETS, M.MIN_TURRETS + units.fought(parts, near) do
    beside.count = count
    local why, rounds, on_each = units.defenders_why(group, parts, evo, beside, near)
    if not why then
      return count, rounds, on_each
    end
    last = why
  end
  return nil, last
end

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

-- The farthest a defender of the nest sees (its prototype's vision_distance): what stands nearer
-- one of its units rouses it.
local function sight(parts, evo)
  local most = 0
  for _, rec in ipairs(parts) do
    for _, name in ipairs(rec.type == "unit-spawner" and units.spawned(rec.name, evo) or {}) do
      most = math.max(most, prototypes.entity[name].vision_distance or 0)
    end
  end
  return most
end

-- The arc's clearance off every part: no unit resting round a part (RESTS) sees a spot (its sight), none
-- there is in a turret's range (+ ARRIVE: her placing).
local function clearance(parts, evo, turret)
  return RESTS + math.max(sight(parts, evo), turret.range + u.ARRIVE)
end

-- Why a place of the backline (a turret's spot, a standing turret adopted, its home) is not
-- sound, or nil when it is: within `clear` tiles of a part of the nest ("near the nest"), in
-- another seen structure's keep-off (off_others: "another structure's keep-off") or in the
-- keep-off of the nest's own worms (combat_threat.off_worms, a worm's spit reaches no turret: "a
-- worm's reach").
local function unsound_at(e, own, parts, clear)
  local others, worms = off_others(e, own), {}
  for _, rec in ipairs(parts) do
    worms[#worms + 1] = rec.type == "turret" and rec or nil
  end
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

-- Whether a new spot fits: sound (unsound_at), out of the sight `seen` of every enemy unit seen
-- there now (seen_map.seen_units: her placing rouses none; what no one sees is not read) and on
-- ground a turret stands on once she fells its trees and rocks (nest_turret_spots.state); each
-- place counted in the search's tally by its first failed test, or as FIT -- the refusal of an
-- arc with no place names them (B1: why nothing is placed) -- and in its `tested`
-- (nest_arc_search.BUDGET).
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

-- The backline's arc (P28 by the game's numbers, docs/combat.md "The backline's geometry"):
-- `plan.radius` set to the nearest radius round the nest's centre whose spots fit (fitting) with
-- each spot past every part -- measured from the part, never the centre: a nest's far side sets
-- no distance on the near one -- by the defenders' sight and by the turret's range + ARRIVE (her
-- placing rouses no unit, its turrets fire at nothing of the nest before the lure, and the lure's
-- run back is short), from that clearance stepping out by a spot's gap to the gather point's
-- radius, the lure's catch radius (catch_radius) or the clearance past the nest's spread -- where
-- every place is off every part, whatever the turret's range (a mod's may be far past the gather
-- point) --, whichever is farthest; a home there the lure cannot reach is the judge's own refusal
-- (lost_run, "lure: ..."); at each radius the spots side by side anywhere within the half circle
-- facing the gather point (spots.pick_along). The search runs on over orders (nest_arc_search:
-- at most its BUDGET of places per order, the gather point and the outer radius of its start,
-- ended at its bound); every search that ends is forgotten, the next plan starts afresh.
-- Its spots (nil: none fit, or the search carried on), the adopted turrets (adopted) and the
-- search (its tally, radii, `carried` when it stopped short).
local function arc(group, own, parts, evo, plan, gather, turret, left)
  local e, centre, seen = group[1].e, plan.centre, sight(parts, evo)
  local clear = clearance(parts, evo, turret)
  local unsound = unsound_at(e, own, parts, clear)
  local function sound(spot)
    return unsound(spot) == nil
  end
  local outer = math.max(u.distance(centre, gather), catch_radius(group, parts, evo, centre),
    clear + nest_book.spread(parts, centre))
  local search = arc_search.resume(centre, parts, arc_search.key(parts, plan.count, clear, seen), {
    radius = clear, first = clear, clear = clear, tally = {}, gather = gather, outer = outer,
  })
  search.carried, search.bound = nil, arc_search.bound(search, plan.count)
  plan.radius = search.radius
  local fits = fitting(e, unsound, seen, search)
  while true do
    local kept, moving, taken, kept_turrets = adopting.standing(group, left, plan, sound)
    local at = {}
    if plan.count > #taken then
      local need = plan.count - #taken
      at = spots.pick_along(e.surface, e.force, centre, search.gather, plan.radius, need, taken, fits)
    end
    if at or plan.radius >= search.outer or search.orders >= search.bound then
      search.last = plan.radius
      return at, kept, moving, taken, kept_turrets, sound, search
    end
    plan.radius = math.min(plan.radius + spots.SPOT_GAP, search.outer)
    if search.tested >= arc_search.BUDGET then
      search.radius, search.carried = plan.radius, true
      return nil, kept, moving, taken, kept_turrets, sound, search
    end
  end
end

-- The middle of the backline's spots `at` and its adopted turrets' places `taken`.
local function middle_of(at, taken)
  local x, y, n = 0, 0, 0
  for _, list in ipairs({ at, taken }) do
    for _, p in ipairs(list) do
      x, y, n = x + p.x, y + p.y, n + 1
    end
  end
  return { x = x / n, y = y / n }
end

function M.home_at(e, centre, middle, sound)
  local first = M.home(centre, middle)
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

-- Why the group lacks `count` of the backline's `item` (`has(m)`: what member `m` has of it;
-- `lacking`: the refusal's kind and words) and the records of all who do (step_cause.need, also), or nil;
-- what the fight takes of each, short of it or not, is asked of her (arms_asks.want).
local function short(group, item, count, has, lacking)
  local total, held = 0, {}
  for i, m in ipairs(group) do
    held[i] = has(m)
    total = total + held[i]
  end
  local share, why, need = math.ceil(count / #group), nil, nil
  for i, m in ipairs(group) do
    local have = held[i]
    Asks.want(m, item, total < count and share or math.min(have, count), have)
    if total < count and have < share then
      why = why or string.format(lacking.text, m.cid, share, have)
      need = step_cause.also(need, step_cause.need(lacking.kind, m.cid, item, share, have))
    end
  end
  return why, need
end

function M.camp_kit(group, count, holds)
  return short(group, tools.TURRET, count, holds, TURRETS)
end

-- The repair packs the backline takes (module header): the kept turrets' missing health and the
-- damage the judge counts on each turret; 0 when the group may have none.
local function packs_for(group, plan, on_each, kept_turrets)
  if not repair.usable(group) then
    return 0
  end
  local missing = (on_each or 0) * plan.count
  for _, turret in ipairs(kept_turrets) do
    missing = missing + turret.max_health - turret.health
  end
  return repair.packs(missing)
end

-- Each spot of `list` from the first without a placer given to a member, in cid order, up to
-- the free turrets she has beyond the spots she has (`taken`: cid -> spots given).
local function assign(group, list, taken, moving)
  local i = 1
  for _, m in ipairs(group) do
    local free = turrets_of(m, moving) - (taken[m.cid] or 0)
    while free > 0 and list[i] do
      if not list[i].placer then
        list[i].placer, free = m.cid, free - 1
        taken[m.cid] = (taken[m.cid] or 0) + 1
      end
      i = i + 1
    end
  end
end

-- Why an arc has no place: its search carried on to the next order ("place: the backline's arc
-- searched to radius R ..."), or -- it ran out, or past its bound (nest_arc_search.bound) --
-- "place: none for N gun turrets of the backline ...".
local function no_arc(search, missing, centre, part_count)
  if search.carried then
    arc_search.keep(search)
    local text = "place: the backline's arc searched to radius %.0f, %.0f off the nest (%d places"
      .. " this order; carried on)"
    return string.format(text, search.radius, search.clear, search.tested)
  end
  arc_search.forget(search)
  local head = string.format("place: none for %d gun turrets of the backline at (%.0f,%.0f)",
    missing, search.gather.x, search.gather.y)
  local arc_text = string.format("arc round (%.0f,%.0f) of %d parts, radius %.0f-%.0f, %.0f off the nest",
    centre.x, centre.y, part_count, search.first, search.last, search.clear)
  if search.last < search.outer then
    arc_text = string.format("%s, the search past its bound of %d orders", arc_text, search.bound)
  end
  return string.format("%s (%s; arc places off: %s)", head, arc_text, arc_search.told(search.tally))
end

-- The nest's structures as the backline's own (unit -> true): its keep-off is no other's.
local function owned(parts)
  local own = {}
  for _, rec in ipairs(parts) do
    own[rec.unit] = true
  end
  return own
end

-- The backline's place for `plan` -- its spots on the arc (arc), the home behind them (home_at),
-- the lure's run back to it (lost_run): every test of the judge and of resite --: the spots and
-- the adopted turrets (plan.home, plan.radius set), or nil, why and whether its search carried on.
local function site(group, own, parts, evo, plan, gather, turret, left)
  local at, kept, moving, taken, kept_turrets, sound, search =
    arc(group, own, parts, evo, plan, gather, turret, left)
  if not at then
    return nil, no_arc(search, plan.count - #taken, plan.centre, #parts), search.carried
  end
  arc_search.forget(search)
  local middle = middle_of(at, taken)
  plan.home = M.home_at(group[1].e, plan.centre, middle, sound)
  if not plan.home then
    return nil, string.format("home: no place for the backline's home behind (%.0f,%.0f)", middle.x, middle.y)
  end
  local far = lost_run(group, parts, evo, plan.home)
  if far then
    return nil, far
  end
  return at, kept, moving, taken, kept_turrets
end

-- The members who place the spots `at` given (assign): each by her free gun turrets and the
-- standing ones of hers she picks up (`moving`), past `given` (cid -> her spots given already);
-- why the group is short of them ("turret: ..."), or nil.
local function give_spots(group, at, moving, given)
  local by_cid = {}
  for _, rec in pairs(moving) do
    by_cid[rec.holder] = (by_cid[rec.holder] or 0) + 1
  end
  local function turrets_has(m)
    return turrets_of(m, by_cid) - (given[m.cid] or 0)
  end
  local why, need = short(group, tools.TURRET, #at, turrets_has, TURRETS)
  if not why then
    assign(group, at, given, by_cid)
  end
  return why, need
end

function M.resite(group, parts, evo, gather, backline, placed)
  local forward, given = {}, {}
  for _, spot in ipairs(backline.spots) do
    if spot.forward and not spot.dropped then
      forward[#forward + 1] = spot
      given[spot.placer] = (given[spot.placer] or 0) + 1
    end
  end
  local plan = { count = backline.count, centre = backline.centre, sight = backline.sight,
    ammo = backline.ammo, each = backline.each }
  local turret = tools.turret(group[1].e.force, backline.ammo)
  local own = owned(parts)
  local at, kept, moving = site(group, own, parts, evo, plan, gather, turret, adopting.of_order(placed))
  if not at then
    return false, kept, moving
  end
  local why = give_spots(group, at, moving, given)
  if why then
    return false, why, false
  end
  for _, spot in ipairs(forward) do
    at[#at + 1] = spot
  end
  backline.spots, backline.home, backline.radius = at, plan.home, plan.radius
  adopting.mark(backline, kept, moving)
  return true
end

-- The spots `at` of a backline short of turrets shared out evenly.
local function share_out(group, at)
  for i, spot in ipairs(at) do
    spot.placer = group[(i - 1) % #group + 1].cid
  end
end

function M.judge(group, parts, evo, gather, near)
  local spawners = units.defenders(parts) > 0
  if not (spawners and M.usable(group)) then
    return nil, nil
  end
  local e, ammo = group[1].e, group[1].kit.ammo
  local turret = tools.turret(e.force, ammo)
  if not turret then
    return nil, "turret: no gun turret fires " .. ammo
  end
  local count, rounds, on_each = M.sized(group, parts, evo, turret, near)
  if not count then
    return nil, rounds .. tools.lifts(e.force, ammo) -- (the refusal names what lifts it, B1)
  end
  local each = math.max(1, math.ceil(rounds / count / turret.magazine - 1e-9))
  local _, centre = nest_book.extent(parts) -- (the arc's centre)
  local plan = { each = each, ammo = ammo, count = count, centre = centre, sight = sight(parts, evo) }
  local own = owned(parts)
  local at, kept, moving, _, kept_turrets =
    site(group, own, parts, evo, plan, gather, turret, adopting.left_at(own))
  if not at then
    return nil, kept
  end
  local why, need = give_spots(group, at, moving, {})
  if why then
    share_out(group, at)
  end
  plan.packs, plan.spots = packs_for(group, plan, on_each, kept_turrets), at
  local function packs_has(m)
    return tools.held(m.e, repair.PACK)
  end
  local no_packs, packs = short(group, repair.PACK, plan.packs, packs_has, PACKS)
  if why or no_packs then
    return nil, why or no_packs, step_cause.also(need, packs), plan
  end
  adopting.mark(plan, kept, moving)
  return plan
end

function M.magazines(backline, cid)
  local n = 0
  for _, spot in ipairs(backline and backline.spots or {}) do
    n = n + (spot.placer == cid and backline.each or 0)
  end
  return n
end

return M

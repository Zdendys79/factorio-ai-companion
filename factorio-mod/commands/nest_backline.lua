-- A nest clearing's backline (zazemi) judged and planned (factorio-ai docs/combat.md 3.5; P28, his
-- words: far enough from the nest that its units are not triggered, at least three gun turrets --
-- more for more units -- in an arc whose centre lies about at the nest, each filled with
-- ammunition; the companions trigger the units and come back to it, its turrets kill them).
--
-- Why: the units are moving targets the turrets kill best; the companions' job is the fixed ones.
-- The units come at once when a spawner is shot (its call for help) or a member walks within their
-- sight, so the turrets stand where no unit sees them and every unit has to pass them.
-- What:
-- - centre(parts): the nest's box centre (the arc's centre);
-- - home(centre, middle): where a member returns to and runs round: behind the middle of the
--   backline's spots by HOME_BACK tiles, away from the nest's centre -- the judge takes the nearest
--   point behind it where her body stands and that is as sound as a spot (home_at; none: "home: no
--   place for the backline's home behind (x,y)");
-- - judge(group, parts, evo, gather): the backline the group places, or nil and why not; nil, nil
--   when the nest needs none (no spawner) or the group can have none (the gun turret neither
--   researched nor held: the guns alone are judged then, nest_safety). The turrets' count: the
--   fewest, at least MIN_TURRETS, with which the nest's defenders all at once neither take the
--   group below its reserve nor destroy a turret while the turrets and the guns kill them
--   (nest_units_judge.defenders_why), none: "gun: ..." the last count's cause; a home farther
--   from the lure's stand than a defender lets her run (its pursuit, or -- faster than her -- the
--   run before it closes her gun's range): "lure: the backline's home lies N tiles from the lure,
--   NAME wins past L (why)"; each turret's magazines its share of the rounds they fire; their
--   spots on the arc (arc: each spot past every part by the units' sight and the turret's range,
--   out to the gather point's radius, the lure's catch radius or that clearance past the nest's
--   spread, whichever is farthest (the turret's range is the game's, a mod's may be 100), side
--   by side within the half
--   circle facing the gather point, 90 degrees to either side of it) round the nest, nearest the gather point
--   (commands/nest_turret_spots.lua: where a turret stands or only trees and rocks do), off
--   every other seen structure's keep-off and the nest's own worms'; none: "turret: no place
--   for N gun turrets of the backline at (x,y) (arc round (cx,cy) of P parts, radius R1-R2, C
--   off the nest; arc places off: TEST COUNT, ...)" -- the arc's centre, the nest's parts, the
--   radii tried, the clearance off every part, the places
--   tried, counted by the first test each failed (near the nest, another structure's keep-off,
--   a worm's reach, units in sight, ground); each
--   spot given to the member who places it, by what she holds (cid order); short of turrets:
--   "turret: #cid needs N gun turrets, holds H" -- each member's share, her keep raised to it
--   (arms_keep.for_items) -- and the magazines are her ammo (nest_safety's ammo rule counts them);
--   with the repair packs usable (nest_backline_repair: the recipe unlocked or one held), the packs
--   the kept turrets' missing health and the damage the judge counts on each turret take; short:
--   "repair: #cid needs N repair packs, holds H" (each member's share, her keep raised);
--   {spots = {{x, y, placer}}, each, ammo, count, home, centre, radius, kept, moving, packs};
-- - usable(group): whether the group may have gun turrets (the recipe unlocked, or one held);
-- - camp_kit(group, per_member): why the group lacks `per_member` gun turrets each for a camp's
--   stands ("turret: #cid needs N gun turrets, holds H", her keep raised), or nil;
-- - adopted(group, own, plan, sound): the turrets an earlier order left standing at the nest
--   (nest_turret_left.standing of its structures `own`): one within a spot's gap of the arc, its
--   place as sound as a new spot's (`sound`) and holding its share of magazines is a backline
--   turret where it stands (kept: unit -> true, up to
--   the count; the new spots fewer by them, kept apart from them); every other one of a member
--   of the group is hers to pick up and set again (moving: unit -> its record) -- the group's
--   turrets counted with them, so a kit makes only the shortfall; a judge changes nothing; also
--   the kept turrets themselves (their missing health);
-- - forward(group, parts, backline, spare): his "with enough turrets, more inside the nest, out of
--   the worms' range": each member's turrets beyond her backline spots, while her magazines beyond
--   the fight's need (`spare`: cid -> magazines) fill them, set round the nest at the turret's
--   range from its centre less her arrival, off every worm's keep-off; added to backline.spots
--   (forward = true);
-- - magazines(backline, cid): the magazines member `cid` loads into her spots.
local u = require("commands.init")
local seen_map = require("commands.seen_map")
local tools = require("commands.combat_tools")
local spots = require("commands.nest_turret_spots")
local units = require("commands.nest_units_judge")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local ArmsKeep = require("commands.arms_keep")
local turrets_left = require("commands.nest_turret_left")
local repair = require("commands.nest_backline_repair")

local M = {}

M.MIN_TURRETS = 3 -- his word: at least three gun turrets in the backline
M.STAND_TURRETS = 2 -- the most a stand sets down beside her (combat_stand_judge): a camp's kit
-- tiles behind the arc's middle a member returns to: a turret spot's gap and her walk's arrival,
-- so she stands clear of the turrets and every unit coming at her passes them
M.HOME_BACK = spots.SPOT_GAP + u.ARRIVE

local function held(m, item)
  local main = m.e.get_main_inventory()
  return main and main.get_item_count(item) or 0
end

-- The gun turrets member `m` has for the backline: those she holds and those of an earlier order
-- she picks up to set again (`moving`: cid -> count).
local function turrets_of(m, moving)
  return held(m, tools.TURRET) + (moving[m.cid] or 0)
end

function M.centre(parts)
  local x1, y1, x2, y2 = math.huge, math.huge, -math.huge, -math.huge
  for _, rec in ipairs(parts) do
    x1, y1, x2, y2 = math.min(x1, rec.x), math.min(y1, rec.y), math.max(x2, rec.x), math.max(y2, rec.y)
  end
  return { x = (x1 + x2) / 2, y = (y1 + y2) / 2 }
end

function M.home(centre, gather)
  local length = u.distance(centre, gather)
  if length == 0 then
    return { x = gather.x, y = gather.y }
  end
  local t = (length + M.HOME_BACK) / length
  return { x = centre.x + (gather.x - centre.x) * t, y = centre.y + (gather.y - centre.y) * t }
end

-- Whether the group may have gun turrets: the recipe unlocked, or a member holds one.
function M.usable(group)
  if tools.enabled(group[1].e.force, tools.TURRET) then
    return true
  end
  for _, m in ipairs(group) do
    if held(m, tools.TURRET) > 0 then
      return true
    end
  end
  return false
end

-- The fewest turrets (at least MIN_TURRETS) that win the defenders' fight beside the group, the
-- rounds they fire and the damage each takes; or nil and the last count's cause.
local function sized(group, parts, evo, turret)
  local beside = { turret = turret, on_turret = units.on_turret(turret) }
  local last
  for count = M.MIN_TURRETS, M.MIN_TURRETS + units.defenders(parts) do
    beside.count = count
    local why, rounds, on_each = units.defenders_why(group, parts, evo, beside)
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

-- Why the lure's run -- from her stand, her gun's range less her arrival off a unit at the part
-- nearest the home (nest_fight's lure: the unit nearest the home), back to the home -- is one a
-- defender wins (run_limit: it catches her before the turrets or gives up the chase; P28: the
-- lured units follow to the turrets and reach them behind her), or nil.
local function lost_run(group, parts, evo, home)
  local run = nearest(parts, home) - (group[1].nums.range - u.ARRIVE)
  local limit, name, why = shortest_run(group, parts, evo)
  if run <= limit then
    return nil
  end
  local text = "lure: the backline's home lies %.0f tiles from the lure, %s wins past %.0f (%s)"
  return string.format(text, run, name, limit, why)
end

-- The farthest part's distance from `centre` (the nest's spread).
local function spread_of(parts, centre)
  local spread = 0
  for _, rec in ipairs(parts) do
    spread = math.max(spread, u.distance(centre, rec))
  end
  return spread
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
  return group[1].nums.range - u.ARRIVE + shortest - M.HOME_BACK + spread_of(parts, centre)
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
-- place counted in `tally` by its first failed test, or as FIT -- the refusal of an arc with no
-- place names them (B1: why nothing is placed).
local function fitting(e, unsound, seen, tally)
  return function(spot)
    local why = unsound(spot)
      or (#seen_map.seen_units(e.surface, spot, seen) > 0 and "units in sight")
      or (not spots.state(e.surface, e.force, spot) and "ground")
    local key = why or FIT
    tally[key] = (tally[key] or 0) + 1
    return not why
  end
end

-- The arc places a tally counted, by test, the most first: "near the nest 12, ground 3".
local function told(tally)
  local list = {}
  for why, count in pairs(tally) do
    list[#list + 1] = { why = why, count = count }
  end
  table.sort(list, function(a, b)
    return a.count > b.count or (a.count == b.count and a.why < b.why)
  end)
  for i, rec in ipairs(list) do
    list[i] = string.format("%s %d", rec.why, rec.count)
  end
  return table.concat(list, ", ")
end

-- The backline's arc (P28 by the game's numbers, docs/combat.md "The backline's geometry"):
-- `plan.radius` set to the nearest radius round the nest's centre whose spots fit (fitting) with
-- each spot past every part -- measured from the part, never the centre: a nest's far side sets
-- no distance on the near one -- by the defenders' sight and by the turret's range + ARRIVE (her
-- placing rouses no unit, its turrets fire at nothing of the nest before the lure, and the lure's
-- run back is short), from that clearance itself (a part on the far side sets no distance on the
-- near one) stepping out by a spot's gap to the gather point's radius, the lure's catch radius
-- (catch_radius) or the clearance past the nest's spread -- where every place is off every part,
-- whatever the turret's range (a mod's may be far past the gather point) --, whichever is
-- farthest; a home there the lure cannot reach is the judge's own refusal (lost_run, "lure:
-- ..."); at each radius the spots side by side
-- anywhere within the half circle facing the gather point (spots.pick_along); its spots
-- (nil: none fit), the adopted turrets (adopted), the places' tally and the radii tried.
local function arc(group, own, parts, evo, plan, gather, turret)
  local e, centre, seen = group[1].e, plan.centre, sight(parts, evo)
  local clear = math.max(seen, turret.range + u.ARRIVE)
  local unsound, tally = unsound_at(e, own, parts, clear), {}
  local function sound(spot)
    return unsound(spot) == nil
  end
  local fits, last = fitting(e, unsound, seen, tally), u.distance(centre, gather)
  local spread = spread_of(parts, centre)
  local outer = math.max(last, catch_radius(group, parts, evo, centre), clear + spread)
  plan.radius = clear
  local radii = { first = plan.radius, clear = clear }
  while true do
    local kept, moving, taken, kept_turrets = M.adopted(group, own, plan, sound)
    local at = {}
    if plan.count > #taken then
      local need = plan.count - #taken
      at = spots.pick_along(e.surface, e.force, centre, gather, plan.radius, need, taken, fits)
    end
    if at or plan.radius >= outer then
      radii.last = plan.radius
      return at, kept, moving, taken, kept_turrets, sound, tally, radii
    end
    plan.radius = math.min(plan.radius + spots.SPOT_GAP, outer)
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

-- The backline's home: the nearest point behind the middle of its spots `middle` (M.home, then
-- farther back and to either side along the arc by a spot's gap) where her body stands -- no
-- water, cliff or building (LuaSurface.can_place_entity of her character) -- and that is sound
-- (unsound_at); nil when none is.
local function home_at(e, centre, middle, sound)
  local first = M.home(centre, middle)
  local length = math.max(u.distance(centre, first), 1e-6)
  local bx, by = (first.x - centre.x) / length, (first.y - centre.y) / length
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
-- each member's share, her keep raised; `text`: the refusal's words), or nil.
local function short(group, item, count, has, text)
  local total = 0
  for _, m in ipairs(group) do
    total = total + has(m)
  end
  if total >= count then
    return nil
  end
  local share, why = math.ceil(count / #group), nil
  for _, m in ipairs(group) do
    local have = has(m)
    if have < share then
      ArmsKeep.for_items(m.c, { [item] = share })
      why = why or string.format(text, m.cid, share, have)
    end
  end
  return why
end

function M.camp_kit(group, per_member)
  local function holds(m)
    return held(m, tools.TURRET)
  end
  return short(group, tools.TURRET, per_member * #group, holds, "turret: #%d needs %d gun turrets, holds %d")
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
-- the turrets she holds beyond the spots she has (`taken`: cid -> spots given).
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

function M.judge(group, parts, evo, gather)
  local spawners = units.defenders(parts) > 0
  if not (spawners and M.usable(group)) then
    return nil, nil
  end
  local e, ammo = group[1].e, group[1].kit.ammo
  local turret = tools.turret(e.force, ammo)
  if not turret then
    return nil, "turret: no gun turret fires " .. ammo
  end
  local count, rounds, on_each = sized(group, parts, evo, turret)
  if not count then
    return nil, rounds
  end
  local centre, own = M.centre(parts), {}
  for _, rec in ipairs(parts) do
    own[rec.unit] = true
  end
  local each = math.max(1, math.ceil(rounds / count / turret.magazine - 1e-9))
  local plan = { each = each, ammo = ammo, count = count, centre = centre }
  local at, kept, moving, taken, kept_turrets, sound, tally, radii =
    arc(group, own, parts, evo, plan, gather, turret)
  if not at then
    local head = string.format("turret: no place for %d gun turrets of the backline at (%.0f,%.0f)",
      count - #taken, gather.x, gather.y)
    local arc_text = string.format("arc round (%.0f,%.0f) of %d parts, radius %.0f-%.0f, %.0f off the nest",
      centre.x, centre.y, #parts, radii.first, radii.last, radii.clear)
    return nil, string.format("%s (%s; arc places off: %s)", head, arc_text, told(tally))
  end
  local middle = middle_of(at, taken)
  plan.home = home_at(e, centre, middle, sound)
  if not plan.home then
    return nil, string.format("home: no place for the backline's home behind (%.0f,%.0f)", middle.x, middle.y)
  end
  local far = lost_run(group, parts, evo, plan.home)
  if far then
    return nil, far
  end
  local by_cid = {}
  for _, rec in pairs(moving) do
    by_cid[rec.holder] = (by_cid[rec.holder] or 0) + 1
  end
  local function turrets_has(m)
    return turrets_of(m, by_cid)
  end
  local why = short(group, tools.TURRET, #at, turrets_has, "turret: #%d needs %d gun turrets, holds %d")
  if why then
    return nil, why
  end
  plan.packs = packs_for(group, plan, on_each, kept_turrets)
  local function packs_has(m)
    return held(m, repair.PACK)
  end
  why = short(group, repair.PACK, plan.packs, packs_has, "repair: #%d needs %d repair packs, holds %d")
  if why then
    return nil, why
  end
  assign(group, at, {}, by_cid)
  plan.spots, plan.kept, plan.moving = at, kept, {}
  for unit in pairs(moving) do
    plan.moving[unit] = true
  end
  return plan
end

-- Whether a standing turret `turret` serves the backline `plan` where it stands: within a spot's
-- gap of the arc, its place sound (`sound`: the spots' own checks), holding its share of
-- magazines; any other is picked up (moving).
local function in_band(turret, plan, sound)
  local off = math.abs(u.distance(plan.centre, turret.position) - plan.radius)
  return off <= spots.SPOT_GAP and sound(turret.position) and turret.get_item_count(plan.ammo) >= plan.each
end

function M.adopted(group, own, plan, sound)
  local members = {}
  for _, m in ipairs(group) do
    members[m.cid] = true
  end
  local kept, moving, taken, kept_turrets = {}, {}, {}, {}
  for _, rec in ipairs(turrets_left.standing(own)) do
    local turret = rec.turret
    if #taken < plan.count and in_band(turret, plan, sound) then
      kept[turret.unit_number], taken[#taken + 1] = true, turret.position
      kept_turrets[#kept_turrets + 1] = turret
    elseif members[rec.holder] then
      moving[turret.unit_number] = rec
    end
  end
  return kept, moving, taken, kept_turrets
end

-- Whether `spot` lies off every worm's keep-off of `parts` for her body `e`, on ground a turret
-- stands on (nest_turret_spots.state: pick leaves the ground to a test it is given).
local function off_worms(e, parts)
  local worms = {}
  for _, rec in ipairs(parts) do
    worms[#worms + 1] = rec.type == "turret" and rec or nil
  end
  return function(spot)
    return threat.off_worms(e, spot, worms) and spots.state(e.surface, e.force, spot) ~= nil
  end
end

function M.forward(group, parts, backline, spare)
  local given, rooms, extra = {}, {}, 0
  for _, spot in ipairs(backline.spots) do
    given[spot.placer] = (given[spot.placer] or 0) + 1
  end
  for _, m in ipairs(group) do
    local turrets = held(m, tools.TURRET) - (given[m.cid] or 0)
    local n = math.max(0, math.min(turrets, math.floor((spare[m.cid] or 0) / backline.each)))
    rooms[#rooms + 1] = { cid = m.cid, n = n }
    extra = extra + n
  end
  local e = group[1].e
  local range = tools.turret(e.force, backline.ammo).range - u.ARRIVE
  local centre, home = backline.centre, backline.home
  local at = extra > 0
    and spots.pick(e.surface, e.force, centre, home, range, extra, backline.spots, off_worms(e, parts))
  local i = 1
  for _, room in ipairs(at and rooms or {}) do
    for _ = 1, room.n do
      local spot = at[i]
      spot.forward, spot.placer, i = true, room.cid, i + 1
      backline.spots[#backline.spots + 1] = spot
    end
  end
end

function M.magazines(backline, cid)
  local n = 0
  for _, spot in ipairs(backline and backline.spots or {}) do
    n = n + (spot.placer == cid and backline.each or 0)
  end
  return n
end

return M

-- Where a companion in a fight steps (factorio-ai docs/combat.md 3.4; P28: she keeps her distance and never
-- stands still) -- for commands/combat_engage_rule.lua, which decides whether she fights and re-exports it.
--
-- Why: whether she fights is one question, how she moves in the fight another.
-- What:
--   in_reach(e, group, nums, look_ticks) -- whether its nearest unit is within her gun's range plus
--                                       one look's run (on a clearing's walk a fight starts
--                                       only there)
--   mill_here(cid, e) -- her step milling where she stands (a fixed centre: storage.mill_at)
--   safe_orbit(cid, e, centre, radius, skip) -- her step round `centre` at `radius` off every seen
--                                       nest's danger but the `skip` ones: one way round, else the
--                                       other, else milling -- round a threat (circling) and round
--                                       a clearing's target (combat_errand)
--   circling(cid, e, group, skip) / mill(cid, e, centre) -- her step on an arc round the nearest threat /
--                                       round `centre` within ARRIVE (P28: never standing)
--   round(cid, e, group, stand_tiles, alone) -- her step round the turrets she fights beside: a clearing's
--                                       backline (nest_clear.round), else the turrets of her own
--                                       stand (combat_stand.beside), however far off `group` is
--                                       still (P28: the units are killed at the turrets, she runs
--                                       round them) -- but none for a rest she kills `alone` out of
--                                       their fire: they would wait for units that do not come, she
--                                       goes for these --, else -- `group` outruns her
--                                       (P28: never a long run) -- her nearest armed gun turret
--                                       within `stand_tiles` her flight may take as a refuge
--                                       (combat_flight.turret_refuge), circled at a turret spot's gap;
--                                       nil with neither
--   engage_move(cid, e, group, nums, look_ticks, held, skip, round, other) -- her step: `round` when
--                                       given (her step round the turrets she fights beside:
--                                       round), else out of the deepest keep she stands in: "kite"
--                                       -- round the units toward the companion of this fight
--                                       (`other.at`: her place, within her watch, or at any
--                                       distance the point her clearing's members come to --
--                                       nest_together, `other.joins`) while a gun there does not
--                                       reach them and that way enters no seen nest's danger but
--                                       the `skip` ones, else on an arc (step_away) --; "close" in --
--                                       never `held`: she fights from where she stands; only on a
--                                       unit within her gun's range plus one look's run or
--                                       attacking the base (attack_book.wave_at), or from any
--                                       distance on the nearest of `other.units` (those that
--                                       companion fights or flees from: combat_allies.shared), no
--                                       seen nest on her way to it, never on one in a seen nest's
--                                       danger but the `skip` ones --, else, her clearing's
--                                       members to come together, that way "to the others",
--                                       else "circle" (circling)
local u = require("commands.init")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local attack_book = require("commands.attack_book")
local nest_clear = require("commands.nest_clear")
local stand = require("commands.combat_stand")
local dodge = require("commands.combat_dodge")
local chasers = require("commands.combat_chasers")
local spots = require("commands.nest_turret_spots")
local tools = require("commands.combat_tools")

local M = {}

-- Her step on an arc round the threat she stands deepest within the keep of -- out to its keep
-- and along it (circles and arcs, his base of every move in a fight) -- or nil: off a unit that must touch
-- her at her full speed (combat_dodge.arc), off one that spits, or a worm, by turns (combat_dodge.orbit) --
-- off a unit only to where `safe(q)` holds, while there is such a side.
local function step_away(cid, e, group, gun_range, look_ticks, safe)
  local worst, depth, keep = nil, 0, 0
  for _, list in ipairs({ group.units, group.worms }) do
    for _, one in ipairs(list) do
      local inside = threat.keep(e, one, gun_range, look_ticks) - one.distance
      if inside > depth then
        worst, depth, keep = one, inside, inside + one.distance
      end
    end
  end
  if not worst then
    return nil
  end
  local at = worst.entity.position
  if worst.entity.type ~= "unit" then
    return dodge.orbit(cid, e, at, keep).step
  end
  local spits = (worst.row.range or 0) > u.ARRIVE
  local step = spits and dodge.orbit(cid, e, at, keep, safe).step
  return step or dodge.arc(cid, e, at, keep, safe).step
end

function M.in_reach(e, group, nums, look_ticks)
  local nearest = group.nearest
  local run = threat.run_speed(e) * look_ticks
  return nums ~= nil and nearest ~= nil and nearest.distance <= nums.range + run
end

-- Whether she closes in on `nearest` (module header): beyond her gun's range by no more than one
-- look's run -- an attacker of the base (in a wave's area), or one of the `shared` units, by any
-- distance --, and off every seen nest's danger but the `skip` ones.
local function closes(e, nearest, nums, look_ticks, skip, shared)
  local at = nearest.entity.position
  if nearest.distance <= nums.range or flight_way.nest_danger(e, at, skip) then
    return false
  elseif M.in_reach(e, { nearest = nearest }, nums, look_ticks) then
    return true
  elseif shared then
    return flight_way.nest_on_leg(e, e.position, at, skip) == nil
  end
  return attack_book.wave_at(e.surface.index, at, 0) ~= nil -- (the base's: closed on)
end

-- The judge of the point her next step ends at: off every seen nest's danger but the `skip` ones, or -- she
-- stands in one -- farther out of it.
local function off_nests(e, skip)
  local inside = flight_way.nest_at(e, e.position, skip)
  return function(q)
    if inside then
      return u.distance(inside, q) > u.distance(inside, e.position)
    end
    return not flight_way.crosses_nest(e, q, skip)
  end
end

-- The place she steps toward in her fight beside `other` (engage_move), or nil: the point her group meets at,
-- else the companion's within her watch.
local function drawn_to(e, other)
  local near = other.at and (other.joins or u.distance(other.at, e.position) <= threat.WATCH)
  return near and other.at or nil
end

-- Her step round the units of `group` toward the companion at `mate` (or the point her group meets at),
-- from where a gun of `gun_range` does not reach the nearest of them yet, to where
-- `safe(q)` holds; nil also where her way there enters the danger of a seen nest but the `skip` ones:
-- neither comes to the other through it.
local function step_to(e, mate, group, gun_range, safe, skip)
  local nearest = group.nearest
  if not nearest or u.distance(mate, nearest.entity.position) <= gun_range
    or flight_way.crosses_nest(e, mate, skip) then
    return nil
  end
  return dodge.straight(e, chasers.round(e.position, mate, group), safe)
end

-- Whether a unit of `group` is in the fire of the turrets `hers` ({x, y, spread}).
local function in_fire(hers, group)
  local reach = tools.turret_range() + hers.spread
  for _, one in ipairs(group.units) do
    if u.distance(one.entity.position, hers) <= reach then
      return true
    end
  end
  return false
end

function M.round(cid, e, group, stand_tiles, alone)
  local backline = nest_clear.round(cid, e, stand_tiles)
  if backline then
    return backline
  end
  local hers = stand.beside(cid, e)
  if hers and alone and #group.units > 0 and not in_fire(hers, group) then
    return nil
  elseif hers then
    -- (off every one of them: a circle through a turret's body would stop her)
    return dodge.orbit(cid, e, hers, spots.SPOT_GAP + hers.spread).step
  end
  local turret = not flight_way.escapes(e, group) and flight_way.turret_refuge(e, stand_tiles)
  return turret and dodge.round_refuge(cid, e, turret) or nil
end

function M.safe_orbit(cid, e, centre, radius, skip)
  local function safe(q)
    return flight_way.nest_danger(e, q, skip) == nil
  end
  local step = dodge.orbit(cid, e, centre, radius, safe).step
  if step then
    return step
  end
  dodge.reverse(cid)
  return dodge.orbit(cid, e, centre, radius, safe).step or M.mill_here(cid, e)
end

-- Her step on an arc round the nearest threat of `group` at her distance from it -- never inside
-- its attack's reach (its prototype's range plus ARRIVE: she steps out of it between its bites) --
-- by safe_orbit (standing in a seen nest's danger but the `skip` ones: straight out of it first),
-- or nil with no threat (P28, his word: she keeps moving in a fight, never holds a position).
function M.circling(cid, e, group, skip)
  local nearest = group.nearest or (group.worms and group.worms[1])
  if not nearest then
    return nil
  end
  local inside = flight_way.nest_danger(e, e.position, skip)
  if inside then -- (in a seen structure's keep-off: straight out of it before any arc)
    return u.get_direction(inside, e.position)
  end
  local attack = prototypes.entity[nearest.entity.name].attack_parameters
  local reach = (attack and attack.range or 0) + u.ARRIVE
  return M.safe_orbit(cid, e, nearest.entity.position, math.max(nearest.distance, reach), skip)
end

-- Her step milling round `centre` within u.ARRIVE of it: where she stays, she keeps moving (P28).
function M.mill(cid, e, centre)
  return dodge.orbit(cid, e, centre, u.ARRIVE / 2).step
end

-- Her step milling where she stands: round the place she began milling (storage.mill_at[cid])
-- while she is within a mill's swing of it -- its radius and one look's run, plus u.ARRIVE / 2 --,
-- else round where she stands now. A centre taken afresh at every look would be her own place,
-- and a mill round it one direction without end.
function M.mill_here(cid, e)
  storage.mill_at = storage.mill_at or {}
  local at = storage.mill_at[cid]
  if not at or u.distance(at, e.position) > u.ARRIVE + threat.look_run(e) then
    at = { x = e.position.x, y = e.position.y }
    storage.mill_at[cid] = at
  end
  return M.mill(cid, e, at)
end

-- Her move in an engagement: round the turrets she fights beside (`round`), else away from a threat whose
-- keep she stands in ("kite"), else towards the nearest unit (of the `other`'s, with any) while she
-- closes on it ("close"; not `held`), else round the units to where her group meets (`other.joins`), else on
-- an arc round the nearest threat ("circle": never standing, P28).
function M.engage_move(cid, e, group, nums, look_ticks, held, skip, round, other)
  if round then
    return round, "round" -- (the turrets kill the units)
  end
  other = other or {}
  local shared, mate = other.units, drawn_to(e, other)
  local nearest = (shared or group).nearest
  local safe = off_nests(e, skip)
  local away = step_away(cid, e, group, nums.range, look_ticks, safe)
  if away then
    return mate and step_to(e, mate, group, nums.range, safe, skip) or away, "kite"
  end
  if nearest and not held and closes(e, nearest, nums, look_ticks, skip, shared) then
    return u.get_direction(e.position, nearest.entity.position), "close"
  end
  local join = other.joins and step_to(e, mate, group, nums.range, safe, skip)
  if join then
    return join, "to the others"
  end
  local arc = M.circling(cid, e, group, skip)
  return arc, arc and "circle" or nil
end

return M

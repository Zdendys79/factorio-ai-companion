-- The engage rule's arithmetic (factorio-ai docs/combat.md 3.4; commands/combat_loop.lua): whether
-- she kills a group, how long an engagement may last, where she aims and steps.
--   aim(rec, group, gun_range)       -- rec.target: the unit she shoots while it lives in her gun's
--                                       range -- a round at each of a crowd in turn kills none --, else
--                                       the nearest there, or nil
--   shoot(cid, e, rec, group, nums)  -- her shot in a flight (disengaged: at chasers), ammo made
--   killable(e, group, kit, nums, health) -- whether she kills `group` before it takes her (`health`: her
--                                       health then, now by default) below
--                                       RESERVE_SHARE (nest_units_judge.group_damage: the one
--                                       reckoning of a fight), and the seconds it takes
--   caught(e, flight, group)         -- whether units in her watch outrun her flight (not one
--                                       from a stalemate or a structure)
--   cornered(rec, e, group, kit, nums) -- whether units that outrun her, once she fled the fight,
--                                       are fought (stands_ground; combat_loop's decide)
--   judged(cid, rec, e, group, kit, nums) -- whether she fights `group`, its seconds and why:
--                                       "killable" alone, else taken's reason; false with none
--                                       (her own turrets, then the companions who reach her
--                                       fight in time, are combat_loop's decide's next asks)
--   taken(cid, rec, e, group, kit, nums) -- why she fights a group she does not kill above her reserve:
--                                       "cornered" (cornered), "doomed" (doomed: her flight is sure
--                                       death, and the fight it turned into goes on), "expected"
--                                       (her clearing's fight, nest_clear.expects), or nil
--   doomed(e, flight, group, kit) -- whether her flight from units that outrun her, bitten since
--                                       it began, with no armed turret to go to
--                                       (combat_flight.turret_near), is sure death
--   stands_ground(e, group, kit, nums) -- whether she fights units that outrun her: she outlives
--                                       them (survives) and no armed gun turret of hers is a
--                                       refuge in a flight's reach (P28: a flight goes to our turrets; one
--                                       there, she runs to it and fights only there; none and
--                                       she would not outlive them: her flight turns in arcs)
--   survives(e, group, kit, nums) -- whether she outlives `group` in a fight she cannot run
--                                       from (her whole health, not the reserve)
--   turns_on(e, flight, group, kit, nums) -- whether a caught flight turns on the units in her
--                                       watch (stands_ground, or doomed)
--   turns(cid, e, flight, group, kit, nums, stand_tiles) -- whether her flight turns into a fight:
--                                       an armed flight within `stand_tiles` of its refuge with
--                                       the group on her, a caught one with no armed turret in
--                                       reach (turns_on)
--                                       or beside the turrets she carries (combat_stand.check: a
--                                       check only, nothing set down), or her clearing's expected
--                                       fight (nest_clear.expects)
--   saves(cid, e, group, kit, nums) -- the judge of a turret's place against `group`: a function of
--                                       that place, whether she lives there through what of the
--                                       group is upon her (threat_course.upon, combat_stand.saves_at).
--                                       The look's group carries it (`group.saves`): the
--                                       flight's refuge, its way there and her wait at it ask the same
--   stays(cid, rec, e, group, kit, nums, refuge) -- whether she stays to fight at her refuge
--                                       (`refuge`: its place, at one): "fight" once its nearest
--                                       unit is in her reach (in_reach) or at her clearing's armed
--                                       backline (she runs round its home: round), "wait" there
--                                       before (she never walks out to it) while she and the
--                                       turrets there beat what of it comes (threat_course.upon,
--                                       combat_stand.holds_at) or her
--                                       flight from it brought her there (fled_it: a refuge is a
--                                       place she lives through it, combat_flight.at_refuge);
--                                       past the group's pursuit time no pursuer: "leave"
--                                       (refuge_wait); beside the
--                                       turrets she carries (combat_stand.ready, set down before
--                                       the units come): "fight" -- once one stands beside her it
--                                       comes before any other refuge, and she fights on beside it
--                                       (stand_holds); nil -- also unarmed
--   sets_stand(cid, e, group, kit, nums) -- a camp's order: her share of the turrets its members hold set
--                                       down beside her as its fight begins (combat_stand.ready), though
--                                       the guns may win without them (P28: they make it surer)
--   engage_ticks(e, group, nums, seconds) -- ticks an engagement may last from now
--   in_reach(e, group, nums, look_ticks) -- whether its nearest unit is within her gun's range plus
--                                       one look's run (on a clearing's walk a fight starts
--                                       only there)
--   left_alone(cid, rec, e, group, nums, look_ticks) -- whether no fight with `group`, one she kills,
--                                       begins: it stands out of her reach with no spawner, no unit
--                                       of it within her SIGHT -- or it did not come to her in a
--                                       fight she left (threat_course.left); she never closes in
--                                       from that far, she would only circle it
--   walks_on(cid, e, rec, group, nums, can, look_ticks) -- whether her clearing's walk goes on past
--                                       `group` out of her reach: one she kills (`can`), one no
--                                       larger than her order reckoned (nest_clear.expected) while
--                                       she walks to lure the nest's units to its backline
--                                       (nest_clear.luring; till her gun reaches those at
--                                       home), or -- her errand not yet begun too --
--                                       before the fight, or in the lure at her backline's home,
--                                       the nest's own units at home (nest_clear.unroused, as large),
--                                       while the backline is set those in her reach too, while
--                                       they rest (lets_rest);
--                                       in its fight past those at home beyond her gun's range (`can`)
--   skipped(cid, rec) / fought_worm(cid, rec, e) -- the clearing's structures her look skips / the
--                       worm whose spit is her technique's fire
--   mill_here(cid, e) -- her step milling where she stands (a fixed centre: storage.mill_at)
--   safe_orbit(cid, e, centre, radius, skip) -- her step round `centre` at `radius` off every seen
--                                       nest's danger but the `skip` ones: one way round, else the
--                                       other, else milling -- round a threat (circling) and round
--                                       a clearing's target (combat_errand)
--   circling(cid, e, group, skip) / mill(cid, e, centre) -- her step on an arc round the nearest threat /
--                                       round `centre` within ARRIVE (P28: never standing)
--   round(cid, e, group, stand_tiles) -- her step round the turrets she fights beside: a clearing's
--                                       backline (nest_clear.round), else the turrets of her own
--                                       stand (combat_stand.beside), however far off `group` is
--                                       still (P28: the units are killed at the turrets, she runs
--                                       round them), else -- `group` outruns her
--                                       (P28: never a long run) -- her nearest armed gun turret
--                                       within `stand_tiles` her flight may take as a refuge
--                                       (combat_flight.turret_refuge), circled at a turret spot's gap;
--                                       nil with neither
--   engage_move(cid, e, group, nums, look_ticks, held, skip, round) -- her step: `round` when given (her
--                                       step round the turrets she fights beside: round), else out
--                                       of the deepest keep she stands in on an arc: "kite"
--                                       (step_away); "close" in -- never `held`: she fights from
--                                       where she stands; only on a unit within her gun's range
--                                       plus one look's run or attacking the base
--                                       (attack_book.wave_at), never on one in a seen nest's
--                                       danger but the `skip` ones --, else "circle" (circling)
local u = require("commands.init")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local attack_book = require("commands.attack_book")
local nest_clear = require("commands.nest_clear")
local stand = require("commands.combat_stand")
local dodge = require("commands.combat_dodge")
local rearm = require("commands.combat_rearm")
local roam_book = require("commands.roam_book")
local reckoning = require("commands.nest_units_judge")
local spots = require("commands.nest_turret_spots")
local course = require("commands.threat_course")

local M = {}

M.ENGAGE_MIN_TICKS = 600 -- an engagement may last at least this

function M.aim(rec, group, gun_range)
  for _, one in ipairs(gun_range and rec.target and group.units or {}) do
    if one.entity == rec.target and one.distance <= gun_range then
      return
    end
  end
  local nearest = group.nearest
  rec.target = nearest and gun_range and nearest.distance <= gun_range and nearest.entity or nil
end

-- {[unit] = true} of the `units` that have her within their attack's reach.
local function biting(units)
  local near = {}
  for _, one in ipairs(units) do
    near[one] = one.distance <= ((one.row or {}).range or 0) + u.ARRIVE or nil
  end
  return near
end

-- Those of `units` that `is_meant` takes, as one read, or nil for none.
local function picked(units, is_meant)
  local own = {}
  for _, one in ipairs(units) do
    own[#own + 1] = is_meant(one) and one or nil
  end
  return #own > 0 and threat.group_of(own, 0) or nil
end

-- The units of `group` her flight does not shake off, as one read, or nil: each runs at her itself
-- (threat_course.runners: a camp they pass is none of them) and they reach her before their pursuit
-- ends (combat_flight.escapes), or it has her within its attack's reach already, however slow.
local function chasers(cid, e, group)
  local units = group.units or {}
  local near, runs = biting(units), course.runners(cid, e, units)
  local after = picked(units, function(one)
    return near[one] or runs[one.entity.unit_number or 0]
  end)
  if after and not flight_way.escapes(e, after) then
    return after
  end
  return picked(units, function(one)
    return near[one]
  end)
end

-- Her shot in a flight (`rec`, her loop's record) at the nearest unit in her gun's range -- once
-- disengaged only at her chasers: a shot draws the others on, these bite her all the same, and
-- each one killed on the way bites no more -- and her spent ammo made by hand (combat_rearm).
function M.shoot(cid, e, rec, group, nums)
  local at = group
  if rec.disengaged then
    at = chasers(cid, e, group)
  end
  M.aim(rec, at or group, at and nums and nums.range or nil)
  rearm.craft(cid, e, group.units)
end

-- Her step on an arc round the threat she stands deepest within the keep of -- out to its keep
-- and along it (circles and arcs, his base of every move in a fight) -- or nil: off a unit that must touch
-- her at her full speed (combat_dodge.arc), off one that spits, or a worm, by turns (combat_dodge.orbit).
local function step_away(cid, e, group, gun_range, look_ticks)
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
  local bites = worst.entity.type == "unit" and (worst.row.range or 0) <= u.ARRIVE
  local step = bites and dodge.arc or dodge.orbit
  return step(cid, e, worst.entity.position, keep).step
end

function M.killable(e, group, kit, nums, health)
  if not (kit and nums) or group.immune or group.rounds > kit.rounds then
    return false
  end
  local seconds = group.rounds / nums.rate
  return reckoning.group_damage(group, seconds) < reckoning.spare_health(e, health), seconds
end

-- How many of the units a flight fled from (combat_threat.units_fled: `members`) are dead.
local function dead_of(fled)
  local dead = 0
  for _, unit in ipairs(fled and fled.members or {}) do
    dead = dead + (unit.valid and 0 or 1)
  end
  return dead
end

-- Whether units in her watch caught her flight: they outrun her (combat_flight.escapes: their
-- speed against her run, the prototypes') -- running from what is faster cannot succeed, whatever
-- the flight began for (a group, a wave at the base, a hit) but a structure (never a gun fight in
-- a worm's range: combat_threat.FLIGHT_FROM) or a stalemate she fought (the same fight again); a
-- stalemate's once units of it died and no more stand in her watch than live of it (units that only
-- left her watch make no other fight: no stalemate, refight and flight in a loop).
function M.caught(e, flight, group)
  local dead = dead_of(flight.threat)
  local stalemate = flight.why == "stalemate"
  local fewer = stalemate and dead > 0 and #group.units <= flight.threat.units - dead
  local never = threat.FLIGHT_FROM[flight.why] == "structure" or (stalemate and not fewer)
  return not never and #group.units > 0 and not flight_way.escapes(e, group)
end

-- Whether she fights `group` though she may not kill it above her reserve: she fled this fight
-- already (`rec`, her loop's record: in flight, or since one: `fled`), its units outrun her
-- (combat_flight.escapes) and no armed gun turret of hers lies within the flight's reach
-- (stands_ground) -- a flight would only add their bites.
function M.cornered(rec, e, group, kit, nums)
  local fled = rec ~= nil and (rec.state == "flee" or rec.fled ~= nil)
  local outrun = #group.units > 0 and not flight_way.escapes(e, group)
  return fled and outrun and M.stands_ground(e, group, kit, nums)
end

-- Whether staying in her flight is sure death (P28: she turns on them): units in her watch outrun
-- her (whatever the flight's why: a stalemate's too -- caught's bar on it is for a fight she
-- may still win by running), her health fell since the fight's first flight (its renewals keep
-- that health: their bites land) and no armed gun turret of ours lies within its reach -- running
-- only adds their bites; fighting at least kills some of them.
function M.doomed(e, flight, group, kit)
  local outrun = #(group.units or {}) > 0 and not flight_way.escapes(e, group)
  return kit ~= nil and flight ~= nil and e.health < (flight.health or 0) and outrun
    and not flight_way.turret_near(e, group)
end

function M.judged(cid, rec, e, group, kit, nums)
  local can, seconds = M.killable(e, group, kit, nums)
  if can then
    return true, seconds, "killable"
  end
  local why = M.taken(cid, rec, e, group, kit, nums)
  return why ~= nil, why and group.rounds / nums.rate, why
end

function M.taken(cid, rec, e, group, kit, nums)
  if not (kit and nums) then
    return nil -- (no usable gun: no fight to take -- she flees)
  end
  if M.cornered(rec, e, group, kit, nums) then
    return "cornered"
  end
  local held = rec ~= nil and rec.state == "engage" and rec.why == "doomed" -- (its fight goes on)
  if held or (rec ~= nil and M.doomed(e, rec.flight, group, kit)) then
    return "doomed"
  end
  return nest_clear.expects(cid, e, group, kit) and "expected" or nil
end

-- Whether she fights units that outrun her rather than run (P28: a flight from moving enemies goes
-- to our armed turrets and circles them, never far): she outlives them (survives) and no armed gun
-- turret of hers is a refuge in her flight's reach (combat_flight.turret_near) -- one there, her
-- flight holds until she reaches it; none, and a fight she would not outlive: her flight turns in arcs.
function M.stands_ground(e, group, kit, nums)
  return M.survives(e, group, kit, nums) and not flight_way.turret_near(e, group)
end

-- Whether she outlives `group` in a fight she cannot run from: her ammo holds its rounds and its
-- damage while she kills it (nest_units_judge.group_damage), plus one more attack of each of its
-- units (one cooldown: a unit still bites between her last round and its death), stays below her
-- health -- her whole health: from chasers that outrun her a flight only adds their bites; the
-- reserve is killable's bar.
function M.survives(e, group, kit, nums)
  if not (kit and nums) or group.immune or group.rounds > kit.rounds then
    return false
  end
  local last = 0
  for _, unit in ipairs(group.units or {}) do
    local row = unit.row or {}
    last = last + (row.hit or 0) + (row.burn or 0) * (row.per_second and 1 / row.per_second or 0)
  end
  return reckoning.group_damage(group, group.rounds / nums.rate) + last < e.health
end

-- Whether a caught flight turns on the units in her watch (stands_ground, or doomed).
function M.turns_on(e, flight, group, kit, nums)
  return (M.caught(e, flight, group) and M.stands_ground(e, group, kit, nums))
    or M.doomed(e, flight, group, kit)
end

-- Whether her flight turns into a fight (module header).
function M.turns(cid, e, flight, group, kit, nums, stand_tiles)
  local refuge = flight.refuge ~= nil and kit ~= nil and #group.units > 0
  local beside = kit ~= nil and M.caught(e, flight, group)
  return (refuge and u.distance(e.position, flight.refuge) <= stand_tiles)
    or M.turns_on(e, flight, group, kit, nums)
    or (beside and stand.check(cid, e, group, kit, nums, stand_tiles) ~= false)
    or nest_clear.expects(cid, e, group, kit)
end

-- The wait of `cid` for `group` that still goes on, or nil: the same group (its centre within her SIGHT
-- of the wait's), asked for within its pursuit time, and -- once she left it as no pursuer -- drawn no
-- nearer to her since than one look's run.
local function wait_under_way(cid, e, group)
  local waited = storage.refuge_wait[cid]
  local same = waited and u.distance(waited, group) <= threat.SIGHT
    and game.tick - (waited.asked or waited.tick) <= (group.pursue_ticks or 0)
  if not same or (waited.left and group.nearest.distance < waited.left - threat.look_run(e)) then
    return nil
  end
  return waited
end

-- Her wait at her refuge for `group` ("wait"; "fight" once it is `near`; nil when she does not wait:
-- `may_wait`() refuses): past the group's pursuit time (the prototypes' min_pursue_time), at a look with
-- no unit in her reach, it is no pursuer -- "leave": she goes back to work, its place booked
-- (roam_book.note_seen: a camp only by the book's own test, else a group on the move), whatever that
-- test says, and at every look after while it draws no nearer: a group drifting out there never holds
-- her for good. The wait (storage.refuge_wait[cid] = {tick, x, y, asked, left}: its start and place, the
-- last look that asked, the nearest unit's distance when she left it) counts on over her cycles of
-- wait, fight, heal and work (wait_under_way; companion.lua drops it with her): her circle takes her in
-- and out of the reach of a crowd that stands at its edge, which is no new wait each time.
local function refuge_wait(cid, e, group, near, may_wait)
  storage.refuge_wait = storage.refuge_wait or {}
  local waited = wait_under_way(cid, e, group)
  if near then
    storage.refuge_wait[cid] = waited
    if waited then
      waited.asked = game.tick
    end
    return "fight"
  end
  if waited and (waited.left or game.tick - waited.tick > (group.pursue_ticks or 0)) then
    if not waited.left then
      waited.left = group.nearest.distance
      roam_book.note_seen(cid, e.surface.index, group, e.position)
    end
    waited.asked = game.tick
    return "leave"
  end
  if not may_wait() then
    return nil
  end
  waited = waited or { tick = game.tick, x = group.x, y = group.y }
  waited.asked = game.tick
  storage.refuge_wait[cid] = waited
  return "wait"
end

-- the judge's refusals that end a stand set down (combat_stand.check's kinds): the group is too
-- strong for it, or her rounds are too few
local STAND_LOST = { strong = true, ammo = true }

-- Whether her stand of turrets set down beside her is fought on though the judge refuses it now
-- (`refusal`: its kind): always against units that outrun her (no flight succeeds, the stand is
-- where she loses least); while she can still get away, above her reserve and until the judge
-- finds the group too strong or her rounds too few -- any other refusal (none carried to add, a
-- unit that does not see her yet) never leaves her turrets behind.
local function stand_holds(e, group, refusal)
  if not flight_way.escapes(e, group) then
    return true
  end
  return e.health >= threat.RESERVE_SHARE * e.max_health and not STAND_LOST[refusal]
end

-- Whether `group` is the one her flight brought her here from (`rec`, her loop's record): most of its
-- units are of those she fled (rec.fled: combat_threat.units_fled).
local function fled_it(rec, group)
  local fled, count = {}, 0
  for _, unit in ipairs(rec and rec.fled and rec.fled.members or {}) do
    fled[unit.valid and unit.unit_number or 0] = true
  end
  for _, one in ipairs(group.units) do
    count = count + (fled[one.entity.unit_number] and 1 or 0)
  end
  return count * 2 > #group.units
end

-- What of `group` her fight now is with: what is upon her; a clearing's member fights the whole camp of
-- her order.
local function foes_of(cid, e, group)
  return nest_clear.owns(cid) and group or course.upon(cid, e, group.units)
end

function M.saves(cid, e, group, kit, nums)
  local foes
  return function(at)
    foes = foes or foes_of(cid, e, group) or group -- (reckoned once, only when a place is asked for)
    return stand.saves_at(cid, e, at, foes, kit, nums)
  end
end

-- Whether she stays to fight at her refuge or beside the turrets she carries (module header).
function M.stays(cid, rec, e, group, kit, nums, refuge)
  if not (kit and nums) then
    return nil
  end
  local foes = foes_of(cid, e, group)
  local set, backed = stand.beside(cid, e) ~= nil, nest_clear.backed(cid) ~= nil
  if refuge and (backed or not set) then
    local near = backed or M.in_reach(e, group, nums, threat.LOOK_TICKS)
    local answer = refuge_wait(cid, e, group, near, function()
      return foes ~= nil and (fled_it(rec, foes) or stand.holds_at(cid, e, refuge, foes, kit, nums))
    end)
    if answer then
      return answer
    end
  end
  -- (tops up, adds one)
  local ready, refusal = stand.ready(cid, e, foes or group, kit, nums, flight_way.STAND)
  return (ready or (set and stand_holds(e, group, refusal))) and "fight" or nil
end

function M.sets_stand(cid, e, group, kit, nums)
  if nest_clear.camp_members(cid, group) then
    stand.ready(cid, e, group, kit, nums, flight_way.STAND)
  end
end

-- Ticks an engagement may last from now: ENGAGE_SLACK x its time to kill plus WALK_SLACK x her
-- run to her gun's range of the nearest unit (at least ENGAGE_MIN_TICKS).
function M.engage_ticks(e, group, nums, seconds)
  local nearest = group.nearest
  local gap = nearest and math.max(0, nearest.distance - nums.range) or 0
  local run = gap / threat.run_speed(e)
  return math.max(M.ENGAGE_MIN_TICKS, math.ceil(threat.ENGAGE_SLACK * seconds * 60 + threat.WALK_SLACK * run))
end

function M.in_reach(e, group, nums, look_ticks)
  local nearest = group.nearest
  local run = threat.run_speed(e) * look_ticks
  return nums ~= nil and nearest ~= nil and nearest.distance <= nums.range + run
end

function M.left_alone(cid, rec, e, group, nums, look_ticks)
  if group.spawners > 0 or M.in_reach(e, group, nums, look_ticks) then
    return false
  end
  local fighting = rec ~= nil and rec.state == "engage"
  return not threat.sighted(group) or (not fighting and course.left(cid, group.units))
end

-- Whether the units of her order's nest, which she kills, stay at home beyond her gun's range: closing in
-- on them past a worm is refused, circling them kills none -- the attack on the structures goes on and
-- brings them, or her, in range.
local function out_of_gun(cid, e, group, nums, can)
  local nearest = group.nearest
  return can and nums ~= nil and nearest ~= nil and nearest.distance > nums.range
    and nest_clear.at_nest(cid, e, group)
end

-- Whether her shot would wake the units of `group` at rest while her order's turrets are being set: none came
-- well into her gun's range, none is in its own reach of one of them, and she is in no fight already.
local function lets_rest(cid, e, rec, group, nums, come)
  local fighting = rec ~= nil and rec.state == "engage"
  return nums ~= nil and not (come or fighting) and nest_clear.lets_rest(cid, e, group)
end

function M.walks_on(cid, e, rec, group, nums, can, look_ticks)
  local come = nums and group.nearest and group.nearest.distance < nums.range - 2 * u.ARRIVE
  if out_of_gun(cid, e, group, nums, can) or lets_rest(cid, e, rec, group, nums, come) then
    return true
  end
  local walking = rec ~= nil and rec.state == "clear"
    and (can or (nest_clear.luring(cid) and nest_clear.expected(cid, group)))
  if not (walking or (nums and nest_clear.unroused(cid, e, group))) then
    return false
  end
  -- (units at home may follow no one who has not shot at them: she goes on till her shot, or till they come)
  local rouses = not (can or come) and nest_clear.to_rouse(cid, e, group)
  return rouses or not M.in_reach(e, group, nums, look_ticks)
end

-- Whether she closes in on `nearest` (module header): beyond her gun's range by no more than one
-- look's run -- an attacker of the base (in a wave's area) by any distance --, and off every seen
-- nest's danger but the `skip` ones.
local function closes(e, nearest, nums, look_ticks, skip)
  local at = nearest.entity.position
  local attacker = attack_book.wave_at(e.surface.index, at, 0) ~= nil -- (the base's: closed on)
  return nearest.distance > nums.range
    and (attacker or M.in_reach(e, { nearest = nearest }, nums, look_ticks))
    and not flight_way.nest_danger(e, at, skip)
end

function M.round(cid, e, group, stand_tiles)
  local backline = nest_clear.round(cid, e, stand_tiles)
  if backline then
    return backline
  end
  local hers = stand.beside(cid, e)
  if hers then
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

-- The order's structures her look skips (nest_clear.fighting): its worms only on her technique's
-- own step (her errand's state, `rec` her loop's record), never while she engages.
function M.skipped(cid, rec)
  return nest_clear.fighting(cid, rec ~= nil and rec.state == "clear")
end

-- The worm whose spit on her is her technique's own fire (nest_clear.fought_worm): only the target
-- of her technique's step, never a neighbour (its spit sends her out: combat_worm_hit) -- also while
-- she steps in a fight with the nest's units: a flight off it would end the whole group's attack.
function M.fought_worm(cid, rec, e)
  local state = rec and rec.state
  if state ~= "clear" and state ~= "engage" then
    return nil
  end
  return nest_clear.fought_worm(cid, e, state == "engage")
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
-- keep she stands in ("kite"), else towards the nearest unit while she closes on it ("close"; not
-- `held`), else on an arc round the nearest threat ("circle": never standing, P28).
function M.engage_move(cid, e, group, nums, look_ticks, held, skip, round)
  if round then
    return round, "round" -- (the turrets kill the units)
  end
  local nearest = group.nearest
  local away = step_away(cid, e, group, nums.range, look_ticks)
  if away then
    return away, "kite"
  end
  if nearest and not held and closes(e, nearest, nums, look_ticks, skip) then
    return u.get_direction(e.position, nearest.entity.position), "close"
  end
  local arc = M.circling(cid, e, group, skip)
  return arc, arc and "circle" or nil
end

return M

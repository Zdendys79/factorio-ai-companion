-- The engage rule's arithmetic (factorio-ai docs/combat.md 3.4; commands/combat_loop.lua): whether
-- she kills a group, how long an engagement may last, where she aims and steps.
--   aim(rec, group, gun_range)       -- rec.target: the nearest unit within her gun's range, or nil
--   shoot(cid, e, rec, group, nums)  -- her shot in a flight (none once disengaged), ammo made
--   killable(e, group, kit, nums)    -- whether she kills `group` before it takes her below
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
--   stays(cid, e, group, kit, nums, refuge, stand_tiles, look_ticks) -- whether she stays to fight
--                                       at her refuge (`refuge`: at one): "fight" once its nearest
--                                       unit is in her reach (in_reach) or at her clearing's armed
--                                       backline (she runs round its home: round), "wait" there
--                                       before (she never walks out to it; past the group's
--                                       pursuit time no pursuer: "leave", refuge_wait); beside the
--                                       turrets she carries (combat_stand.ready, set down before
--                                       the units come): "fight" -- once one stands beside her,
--                                       whatever a new judge says while she is above her reserve;
--                                       nil -- also unarmed
--   engage_ticks(e, group, nums, seconds) -- ticks an engagement may last from now
--   in_reach(e, group, nums, look_ticks) -- whether its nearest unit is within her gun's range plus
--                                       one look's run (on a clearing's walk a fight starts
--                                       only there)
--   walks_on(cid, e, rec, group, nums, can, look_ticks) -- whether her clearing's walk goes on past
--                                       `group` out of her reach: one she kills (`can`), one no
--                                       larger than her order reckoned (nest_clear.expected) while
--                                       she walks to lure the nest's units to its backline
--                                       (nest_clear.luring), or -- her errand not yet begun too --
--                                       before the fight, or in the lure at her backline's home,
--                                       the nest's own units at home (nest_clear.unroused, as large)
--   skipped(cid, rec) / fought_worm(cid, rec) -- the clearing's structures her look skips / the
--                       worm whose spit is her technique's fire
--   mill_here(cid, e) -- her step milling where she stands (a fixed centre: storage.mill_at)
--   safe_orbit(cid, e, centre, radius, skip) -- her step round `centre` at `radius` off every seen
--                                       nest's danger but the `skip` ones: one way round, else the
--                                       other, else milling -- round a threat (circling) and round
--                                       a clearing's target (combat_errand)
--   circling(cid, e, group, skip) / mill(cid, e, centre) -- her step on an arc round the nearest threat /
--                                       round `centre` within ARRIVE (P28: never standing)
--   round(cid, e, group, stand_tiles) -- her step round the turrets she fights beside: a clearing's
--                                       backline (nest_clear.round), else -- `group` outruns her
--                                       (P28: never a long run) -- her nearest armed gun turret
--                                       within `stand_tiles` her flight may take as a refuge
--                                       (combat_flight.turret_refuge), circled at a turret spot's gap;
--                                       nil with neither
--   engage_move(cid, e, group, nums, look_ticks, held, skip, round) -- her step: `round` when
--                                       given (her step round the turrets she fights beside:
--                                       round), else ("kite" on an arc out of the deepest keep
--                                       she stands in, combat_dodge.orbit; "close" in -- never
--                                       `held`: she fights from where she stands; only on a unit
--                                       within her gun's range plus one look's run or attacking
--                                       the base (attack_book.wave_at), never on one
--                                       in a seen nest's danger but the `skip` ones: a clearing's
--                                       fight) or nil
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

local M = {}

M.ENGAGE_MIN_TICKS = 600 -- an engagement may last at least this

-- The nearest unit within her gun's range she shoots, or none.
function M.aim(rec, group, gun_range)
  local nearest = group.nearest
  rec.target = nearest and gun_range and nearest.distance <= gun_range and nearest.entity or nil
end

-- Her shot in a flight (`rec`, her loop's record) at the nearest unit in her gun's range -- none
-- once disengaged (a shot draws them on) -- and her spent ammo made by hand (combat_rearm).
function M.shoot(cid, e, rec, group, nums)
  M.aim(rec, group, not rec.disengaged and nums and nums.range or nil)
  rearm.craft(cid, e, group.units)
end

-- Her step on an arc round the threat she stands deepest within the keep of -- out to its keep
-- and along it (combat_dodge.orbit: circles and arcs, his base of every move in a fight) -- or nil.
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
  return dodge.orbit(cid, e, worst.entity.position, keep).step
end

-- Whether she kills `group` with `kit` before it takes her below RESERVE.
function M.killable(e, group, kit, nums)
  if not (kit and nums) or group.immune or group.rounds > kit.rounds then
    return false
  end
  local seconds = group.rounds / nums.rate
  return reckoning.group_damage(group, seconds) < reckoning.spare_health(e), seconds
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
-- already (`rec`, her loop's record: in flight, or marked outnumbered), its units outrun her
-- (combat_flight.escapes) and no armed gun turret of hers lies within the flight's reach
-- (stands_ground) -- a flight would only add their bites.
function M.cornered(rec, e, group, kit, nums)
  local fled = rec ~= nil and (rec.state == "flee" or rec.outnumbered == true)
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

-- Her wait at her refuge for `group` ("wait"; "fight" once it is `near`): past the group's pursuit
-- time (the prototypes' min_pursue_time) with no unit come into her reach it is no pursuer --
-- "leave": she goes back to work, its place booked (roam_book.note_seen: a camp only by the book's
-- own test, else a group on the move), whatever that test says: a group drifting out there never
-- holds her for good. The wait's start (storage.refuge_wait[cid] = {tick, x, y}) counts on over her
-- cycles of wait, heal and work for the same group -- its centre within her SIGHT of the wait's
-- -- and starts afresh for any other group or once it came near (companion.lua drops it with her).
local function refuge_wait(cid, e, group, near)
  storage.refuge_wait = storage.refuge_wait or {}
  local waited = storage.refuge_wait[cid]
  if near then
    storage.refuge_wait[cid] = nil
    return "fight"
  end
  if not (waited and u.distance(waited, group) <= threat.SIGHT) then
    waited = { tick = game.tick, x = group.x, y = group.y }
    storage.refuge_wait[cid] = waited
  end
  if game.tick - waited.tick <= (group.pursue_ticks or 0) then
    return "wait"
  end
  storage.refuge_wait[cid] = nil
  roam_book.note_seen(cid, e.surface.index, group, e.position)
  return "leave"
end

-- Whether she stays to fight at her refuge or beside the turrets she carries (module header).
function M.stays(cid, e, group, kit, nums, refuge, stand_tiles, look_ticks)
  if not (kit and nums) then
    return nil
  end
  if refuge then
    return refuge_wait(cid, e, group, M.in_reach(e, group, nums, look_ticks) or nest_clear.backed(cid) ~= nil)
  end
  -- (a stand of her own turrets, once set beside her, is fought on: each look's judge only tops it
  -- up or adds a turret -- its refusal, the one-magazine margin too, never ends the fight and
  -- leaves the turrets behind; only her reserve or a doomed turn does -- and the reserve not
  -- against units that outrun her: no flight succeeds, the stand is where she loses least)
  local kept = e.health >= threat.RESERVE_SHARE * e.max_health or not flight_way.escapes(e, group)
  local set = stand.standing(cid, e, stand_tiles) and kept
  return (stand.ready(cid, e, group, kit, nums, stand_tiles) or set) and "fight" or nil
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

function M.walks_on(cid, e, rec, group, nums, can, look_ticks)
  local walking = rec ~= nil and rec.state == "clear"
    and (can or (nest_clear.luring(cid) and nest_clear.expected(cid, group)))
  if not (walking or (nums and nest_clear.unroused(cid, e, group))) then
    return false
  end
  return not M.in_reach(e, group, nums, look_ticks)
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
  if backline or flight_way.escapes(e, group) then
    return backline
  end
  local turret = flight_way.turret_refuge(e, stand_tiles)
  return turret and dodge.round_refuge(cid, e, turret)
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
-- of her technique's step, never a neighbour (its spit sends her out: combat_worm_hit).
function M.fought_worm(cid, rec)
  return nest_clear.fought_worm(cid, rec ~= nil and rec.state == "clear")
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

-- Her move in an engagement: round a clearing's backline (`round`), else away from a threat whose
-- keep she stands in ("kite"), else towards the nearest unit while she closes on it ("close"; not
-- `held`), else on an arc round the nearest threat ("circle": never standing, P28).
function M.engage_move(cid, e, group, nums, look_ticks, held, skip, round)
  if round then
    return round, "round" -- (at a clearing's backline: round it, its turrets kill the units)
  end
  local away = step_away(cid, e, group, nums.range, look_ticks)
  if away then
    return away, "kite"
  end
  local nearest = group.nearest
  if nearest and not held and closes(e, nearest, nums, look_ticks, skip) then
    return u.get_direction(e.position, nearest.entity.position), "close"
  end
  local arc = M.circling(cid, e, group, skip)
  return arc, arc and "circle" or nil
end

return M

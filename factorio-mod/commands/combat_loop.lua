-- The companions' combat loop (factorio-ai docs/combat.md 3.4, 3.7; P28: she fights, keeps her
-- distance and flees from large numbers). The mod owns it: a state per companion, looked at every
-- EVERY ticks, a role's part from combat_threat.ROLES -- a guard reads her whole sight, her spiral
-- held while she fights; a builder answers what comes within her gun's range (her whole sight
-- unarmed). A fight holds her task step, which starts afresh once she is idle (task_pool.lua,
-- task_pool_dispatch.hold). A clearing's state ends with its order (look). A look that fails by an error
-- of ours never leaves her standing (combat_fault.lua). Her shooting and stepping renewed every tick
-- (renew_all); every change logged (combat_log.lua). Enemy numbers: the prototypes (combat_threat,
-- combat_numbers); shares and margins: the design's.
--   idle    -- no record; a threat read starts engage or flee (never on a peaceful surface)
--   engage  -- a group she kills (combat_engage_rule), a unit of it within her SIGHT: she shoots, keeps
--              out, closes in, circles (P28); none upon her (rule.foes) -> heal or idle; none falls -> flee,
--              or idle when they do not come (stalemate)
--   flee    -- seen by a group she does not kill, below RESERVE or no ammo: to her haven (combat_flight)
--              until past the units' pursuit, shooting; armed, faster units she outlives, no refuge: arcs
--              round them, at most HOLD_BOUND a fight; else disengaged, no shot. Past its deadline or
--              with no way on a new flight, a hold (never standing), or its end with no unit near
--   aside   -- a group she cannot kill that comes at her and does not see her yet: off its course until
--              it passes (combat_aside), then back to work at once; it follows her too long -> flee
--   wait    -- at a refuge, a unit of a group she cannot kill sees her: she circles the refuge till one is
--              in her reach (engage), none sees her (heal) or none came in their pursuit time (idle)
--   heal    -- read as out of a fight: until health >= HEAL_SHARE (after a flight from a group she
--              could not kill also QUIET_TICKS with none in that read; at an armed backline while they come)
--   storage.combat_loop[cid] = {state, since, deadline, why, target, step, flight, renewals, kit, ...}
--   storage.combat_counts[cid] = {engage, flee, heal, late, hold}: the fights' tally the tests read
local u = require("commands.init")
local arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local combat_log = require("commands.combat_log")
local book = require("commands.combat_record")
local nest_clear = require("commands.nest_clear")
local errand = require("commands.combat_errand")
local defend = require("commands.combat_defend")
local stranded = require("commands.combat_stranded")
local recall = require("commands.home_recall")
local dodge = require("commands.combat_dodge")
local breakout = require("commands.combat_breakout")
local chasers = require("commands.combat_chasers")
local rule = require("commands.combat_engage_rule")
local allies = require("commands.combat_allies")
local together = require("commands.nest_together")
local check = require("commands.combat_flight_check")
local start = require("commands.combat_flight_start")
local unseen = require("commands.combat_unseen")
local renewal = require("commands.combat_renew")
local roam_book = require("commands.roam_book")
local stand = require("commands.combat_stand")
local worm_hit = require("commands.combat_worm_hit")
local seen_map = require("commands.seen_map")
local look_read = require("commands.combat_look_read")
local still = require("commands.combat_still")
local aside = require("commands.combat_aside")
local guards = require("commands.combat_guards")
local renew = require("commands.combat_flight_renew")
local rest = require("commands.combat_rest")
local walks = require("commands.walk")
local fault = require("commands.combat_fault")
local course = require("commands.threat_course")
local aim, engage_ticks, sees_her = rule.aim, rule.engage_ticks, still.sees_her

local M = {}

M.EVERY = threat.LOOK_TICKS -- ticks between two looks (her spiral's)
M.STAND = flight_way.STAND -- tiles from a refuge within which she stands and fights
M.QUIET_TICKS = 600 -- ticks with no unit in her read before she resumes after such a flight
M.RENEWALS = 3 -- flights renewed past their deadline in one fight before she holds and shoots
M.HOLD_BOUND = (M.RENEWALS + 1) * M.QUIET_TICKS -- (every renewal's wait once more: past it a fault, B2)
M.renew_all = renewal.all

M.role = threat.role -- (what companion `c`'s role does in a fight: combat_threat.ROLES)
M.guards = guards.guards -- (whether companion `c` guards: combat_guards.lua)
local may_join, may_arm = guards.may_join, guards.may_arm -- (a guard to run to, to fight beside)

M.state, M.busy = book.state, book.busy
local records, count, enter, leave = book.all, book.count, book.enter, book.leave

local decide, land, quiet -- (below: a flight decides at its refuge, ends with no way on and no unit)

-- A flight (or its next leg) started: her walk to her refuge (a companion's: she is called), else to the
-- flee goal, never past the flight's reach from where the fight began nor the seen map's edge. `turn`: a
-- new flight's turns off straight away (stuck; no refuge); `kept`: a renewed flight's last {goal, cost}.
local function flee(cid, e, group, why, turn, kept)
  local rec = records()[cid]
  local flight = rec and rec.state == "flee" and rec.flight
  if not flight then
    rec, flight = start.begin(cid, e, group, why, turn, kept)
  end
  rec.step = nil
  start.take_refuge(cid, e, rec, flight, group)
  flight.unarmed = arms.armed(e) == nil -- (to her base or an armed guard, never the unknown)
  if flight.refuge or check.arcs(cid, e, rec, flight, group, rule.circling, M.HOLD_BOUND) then
    return flight.refuge and start.leg(cid, e, flight, flight.refuge)
  end
  local left = flight.limit - u.distance(e.position, rec.anchor)
  local goal = flight_way.leg_goal(cid, e, flight, group, flight.unarmed and may_arm or may_join, left)
  goal = seen_map.seen_goal(e.surface.index, e.position, goal) or check.way_off(e) -- (never into the unseen)
  if goal then
    return start.leg(cid, e, flight, goal)
  end
  -- (no way on: among units she mills in place till her next look renews or holds it, else it ends)
  flight.queue = nil
  walks.stop(cid, e)
  if #(group.units or {}) == 0 then
    return land(cid, e, rec, flight, nil)
  end
  rec.step = rule.mill_here(cid, e)
end

-- Her engagement with `group` (taken for `why`) past its deadline with no progress: a flight -- but
-- from units that do not see her none starts, and a group she kills alone that stays out of her reach is
-- no fight to flee: she leaves it, the turrets of her stand picked up, and goes on from there -- with no
-- new fight until it is in her reach (threat_course.leave).
local function stalemate(cid, e, group, nums, why)
  count(cid, "late")
  local away = why == "killable" and not rule.in_reach(e, group, nums, M.EVERY)
  if away or not sees_her(group) then
    course.leave(cid, group.units)
    leave(cid, e, "they do not come")
    return
  end
  flee(cid, e, group, "stalemate")
  records()[cid].fled = threat.units_fled(group, "stalemate")
end

-- What draws her in her fight with `group` (combat_engage_step.engage_move's `other`): the units of `shared`
-- she closes in on where she is not beside the other yet (its `goal`), or, `alone` she kills them, a rest out
-- of her turrets' fire (no step `round` them); and her clearing's others, or the companion coming to her.
local function drawn_by(cid, e, group, shared, alone, round)
  local meet = together.meet(cid)
  local units = shared and shared.goal and shared.units
  if not units and alone and not round and stand.beside(cid, e) then
    units = group
  end
  return { units = units or nil, at = meet or allies.mate(cid), joins = meet ~= nil }
end

-- Her aim and step in the engagement `rec` with `group`, which she kills `alone` or not: the units of
-- `shared` shot first.
local function aim_and_step(cid, e, rec, group, nums, shared, alone)
  aim(rec, shared and shared.units or group, nums.range)
  if not rec.target then
    aim(rec, group, nums.range)
  end
  if dodge.acid_at(e) and #breakout.adjacent(group) == 0 then
    rec.target = nil -- (her shots slow her: out of the puddle first, but what holds her body is shot)
  end
  local skip, round = nest_clear.fighting(cid, false), rule.round(cid, e, group, M.STAND, alone)
  local other = drawn_by(cid, e, group, shared, alone, round)
  local step, move = rule.engage_move(cid, e, group, nums, M.EVERY, rec.held, skip, round, other)
  rec.step = step
  if move ~= rec.move then
    rec.move = move
    local about = combat_log.about(group, rec.target)
    combat_log.change(cid, e, move or "engage", about, move and "keep" or "in range")
  end
end

-- Engaged: her deadline renewed as units of the fight fall (one that comes or walks off is no progress); none
-- does -> stalemate. `shared`: what of it another companion needs her against (combat_allies.shared), or nil.
local function engage(cid, e, group, nums, seconds, why, shared)
  local rec = records()[cid]
  local going = rec ~= nil and rec.state == "engage"
  local stalled = going and rec.fought ~= nil and rule.fallen(rec.fought) == 0
  local deadline = stalled and rec.deadline or game.tick + engage_ticks(e, group, nums, seconds)
  local target = group.nearest and group.nearest.entity
  rec = enter(cid, e, "engage", deadline, combat_log.about(group, target), why)
  rec.deadline, rec.fought = deadline, threat.entities_of(group.units)
  if game.tick > rec.deadline then
    return stalemate(cid, e, group, nums, why)
  end
  check.told(cid, e, rec, "engaged", "why=" .. why, group)
  allies.call_others(cid, e, group, seconds)
  aim_and_step(cid, e, rec, group, nums, shared, why == "killable")
end

-- Healed, or out of time: idle; else she stands (`group`: the threat read, logged). A calm end
-- goes on at once, what she watches no reason again until nearer (threat_course.passed).
local function heal(cid, e, group)
  local rec = records()[cid]
  local quiet_until = chasers.waits(e, rec, nest_clear.backed(cid)) and (rec.seen or 0) + M.QUIET_TICKS or 0
  local calm_now = rest.calm(rec, e, group)
  if calm_now then
    course.passed(cid, e)
  end
  if calm_now or (e.health >= threat.HEAL_SHARE * e.max_health and game.tick >= quiet_until) then
    leave(cid, e, rest.why_over(rec, e))
    return
  end
  local deadline = rest.deadline(rec, e, quiet_until + M.EVERY)
  rec = enter(cid, e, "heal", deadline, combat_log.about(group), "no threat")
  rec.target, rec.step = nil, nil
  if game.tick > rec.deadline then
    count(cid, "late")
    leave(cid, e, "heal past its deadline")
  end
end

-- Her wait at her refuge `refuge` for `group`, which she cannot kill, till it comes into her reach: a
-- fight of hers, whatever her health, while a unit of it sees her -- no work leads her away then --,
-- else a heal; she circles the refuge (P28: in a fight she never stands; never out of its STAND).
local function wait_at_refuge(cid, e, group, refuge)
  if sees_her(group) then
    local ends = storage.refuge_wait[cid].tick + (group.pursue_ticks or 0)
    enter(cid, e, "wait", ends, combat_log.about(group), "they see her at her refuge").target = nil
  else
    heal(cid, e, group)
  end
  local rec = records()[cid]
  if rec then
    rec.step = dodge.round_refuge(cid, e, refuge)
  end
end

-- The flight ended (its bounds passed, or its deadline: counted late): walk stopped, she heals.
land = function(cid, e, rec, flight, group)
  if game.tick > rec.deadline then
    count(cid, "late")
  end
  walks.drop(cid, flight.queue, e)
  rec.flight = nil
  heal(cid, e, group)
end

-- Whether her flight was settled at its refuge (check.at_haven): landed, circling, broken out of a
-- ring, or past the circle's bound an engagement round it (B2: no new flight to it).
local function at_haven(cid, e, rec, flight, group, nums)
  local haven = check.at_haven(cid, e, rec, flight, group, M.STAND, M.HOLD_BOUND)
  if haven == "fight" and nums then
    engage(cid, e, group, nums, group.rounds / nums.rate, "refuge")
  elseif haven == "land" or haven == "fight" then
    land(cid, e, rec, flight, group)
  end
  return haven ~= nil
end

-- The flight's new leg when her walk ended or stalled, or a companion can help her now (combat_allies.meet).
local function next_leg(cid, e, flight, group, danger)
  local helped = not flight.mate and allies.meet(cid, e, group, flight)
  if helped or walks.get(cid) ~= flight.queue then
    local from = #group.units == 0 and (danger or flight.from)
    flee(cid, e, from and { x = from.x, y = from.y, pursue_distance = 0 } or group, flight.why)
  end
end

-- The flight goes on (a lost refuge: away; check.at_haven; arcs round faster units), leg by leg
-- (next_leg); done: heal; among units a new flight (replanned). She shoots on.
local function flee_on(cid, e, rec, group, nums, kit)
  local flight = rec.flight
  check.route_told(cid, e, rec)
  rule.shoot(cid, e, rec, group, nums)
  if flight_way.refuge_lost(e, rec, group, nest_clear.backed(cid), M.STAND)
    or check.route_bends(e, flight, group) then
    flight.refuge, flight.goal = nil, nil -- (nothing holds it, or the way there leads to the units: away)
    return flee(cid, e, group, flight.why)
  end
  if at_haven(cid, e, rec, flight, group, nums) then
    return
  end
  local joins = allies.turns(cid, e, group, kit, nums, rule.caught(e, flight, group))
    or allies.helps(cid, e, group, kit, nums) ~= nil
  if joins or rule.turns(cid, e, flight, group, kit, nums, M.STAND) then
    return decide(cid, e, group, kit, nums) -- (at her refuge, chasers she cannot outrun, a fight of hers)
  end
  if check.arcs(cid, e, rec, flight, group, rule.circling, M.HOLD_BOUND) then
    return -- (units faster than her, no refuge: arcs)
  end
  if renew.replanned(cid, e, rec, flight, group, kit, M.flight_loop) then
    return
  end
  local danger = flight_way.in_danger(e, e.position)
  if check.ended(e, rec, flight, group, danger) then
    return land(cid, e, rec, flight, group)
  end
  next_leg(cid, e, flight, group, danger)
end

-- No threat round her: in a fight she heals where she stands, or -- within a seen nest's reach or
-- an acid puddle -- flees off it first. A wave's area with no unit in her read is no flight (no
-- threat near her: her steps are wave_guard's, the wave's units her loop's when they come). Without a fight
-- only what is `off` limits to her leads her away: a seen nest whose reach she stands in, idle or at work.
local function calm(cid, e, rec, group, off)
  if not (rec or off) then
    return
  end
  local danger, why = dodge.unsafe(e, nest_clear.fighting(cid)) -- (her order's spawners: no danger)
  if danger and danger.wave then
    local puddle = dodge.acid_at(e)
    danger, why = puddle and puddle.position, "acid"
  end
  if danger then
    flee(cid, e, { x = danger.x, y = danger.y, pursue_distance = 0, pursue_ticks = 0, spread = 0 }, why)
  else
    heal(cid, e, group)
  end
end

-- Fight `group`, one she kills (`why`), beside her stand at a camp (combat_engage_rule.sets_stand) --
-- unless she walks on by it on her errand, or leaves it alone (left_alone); healing on, if she fights.
local function take_up(cid, e, group, kit, nums, seconds, why)
  local rec = records()[cid]
  if errand.walks_by(cid, storage.companions[cid], e, rec, group, nums, M.errand_loop) then
    return
  end
  if why == "killable" and rule.left_alone(cid, rec, e, group, nums, M.EVERY) then
    return records()[cid] and heal(cid, e, group)
  end
  rule.sets_stand(cid, e, group, kit, nums, why == "killable")
  engage(cid, e, group, nums, seconds, why)
end

-- Her clearing goes on: she follows the order's move; a heal or a fight of her own gives way to it.
local function clearing_on(cid, e, rec, nums)
  if rec and rec.state ~= "defend" and rec.state ~= "clear" then -- (errand.run's own states)
    leave(cid, e, "the clearing goes on")
    rec = nil
  end
  errand.run(cid, storage.companions[cid], e, rec, nums, M.errand_loop)
end

-- Her errand -- the defence first -- goes on past `group`, no unit of which sees her: one that comes at
-- her booked here, any other was by the look. With no errand she steps off its course where that leads
-- over her ("late": to be fled, combat_aside), else her work goes on.
local function pass_by(cid, e, rec, kit, nums, group)
  if group.threat then
    roam_book.note_seen(cid, e.surface.index, group, e.position)
  end
  return quiet(cid, storage.companions[cid], e, rec, nums, group, function()
    return aside.run(cid, e, rec, group, kit, nums, enter)
  end)
end

-- Fight `group` for `why` beside the companion who needs her against `shared` of it: on her way there while
-- both are far off -- her gun at what is in its range meanwhile --, else engaged; but on no way to the turret
-- the fight was reckoned at. Whether she does.
local function stand_by(cid, e, group, nums, seconds, why, shared)
  if errand.joins(cid, e, records()[cid], shared, nums, M.errand_loop) then
    aim(records()[cid], group, nums.range)
    return true
  elseif shared.goal and shared.goal.turret then
    return false
  end
  engage(cid, e, group, nums, seconds, why, shared)
  return true
end

-- Whether she fights `group` with the companions who reach it in time (combat_allies.together).
local function fight_together(cid, e, group, kit, nums)
  local helped, seconds = allies.together(cid, e, group, kit, nums)
  if helped then
    rule.sets_stand(cid, e, group, kit, nums, false)
    local shared = allies.shared(cid, e, group, kit, nums)
    stand_by(cid, e, group, nums, seconds, "together", shared or { units = group })
  end
  return helped
end

-- Whether her part in the fight of another companion with `group` is taken up: before her order's walk, her
-- work or a refuge of her own (P28: neither fights nor flees alone); by her own judge's answer (`can`,
-- `seconds`, `why`), else with the other.
local function shares(cid, e, group, kit, nums, can, seconds, why)
  local shared = allies.shared(cid, e, group, kit, nums)
  local alone = can and why ~= "doomed"
  if shared and not alone and fight_together(cid, e, group, kit, nums) then
    return true
  end
  local helps = not alone and allies.helps(cid, e, group, kit, nums)
  if helps then
    return stand_by(cid, e, group, nums, helps.seconds, "helps", helps)
  elseif shared and alone then
    stand_by(cid, e, group, nums, seconds, why, shared)
  end
  return alone and shared ~= nil
end

-- Whether she stays for `foes`, which she cannot kill alone, at her refuge or beside the turrets she carries
-- (combat_engage_rule.stays): fighting, waiting, or -- no pursuer -- back to her work. In no fight, at
-- rest, on an errand of the defence or in her wait she stops at no refuge for units that do not see her.
local PASSES = { defend = true, aside = true, wait = true, heal = true }
local function stays_there(cid, e, rec, foes, kit, nums)
  local passes = (rec == nil or PASSES[rec.state]) and not sees_her(foes)
  local refuge = kit and not passes
    and flight_way.at_refuge(cid, e, nest_clear.backed(cid), M.STAND, may_arm, foes)
  local stays = rule.stays(cid, rec, e, foes, kit, nums, refuge, allies.holds(cid))
  if stays == "fight" then
    engage(cid, e, foes, nums, foes.rounds / nums.rate, "refuge")
  elseif stays == "wait" then
    wait_at_refuge(cid, e, foes, refuge)
  elseif stays and rec then
    leave(cid, e, "no pursuer")
  end
  return stays ~= nil
end

-- Engage a group she kills alone (combat_engage_rule.judged) -- (or, once she fled the fight, one that
-- outruns her and she outlives: rule.cornered; one she cannot outrun, at a refuge; held: no way off it;
-- one that falls to her and the turrets she carries: combat_stand.ready; only then fight_together --
-- docs/combat.md 3.4) -- all asked of what of `group`, the look's, is upon her (rule.foes: nothing, no
-- fight) --, else flee from it all -- only from a group a unit of which sees her now, in every
-- state: by any other her errand -- the defence first -- or work goes on.
decide = function(cid, e, group, kit, nums)
  local rec, foes = records()[cid], rule.foes(cid, e, group, nums)
  local can, seconds, why = rule.judged(cid, rec, e, foes, kit, nums)
  if shares(cid, e, group, kit, nums, can, seconds, why) then
    return
  end
  if not foes then
    return pass_by(cid, e, rec, kit, nums, group) -- (her fight and her stand end)
  end
  if rule.walks_on(cid, e, rec, foes, nums, can, M.EVERY) then
    return clearing_on(cid, e, rec, nums)
  end
  if why == "doomed" and fight_together(cid, e, foes, kit, nums) then
    return -- (sure death alone is the last answer)
  end
  if can then
    return take_up(cid, e, foes, kit, nums, seconds, why)
  end
  if stays_there(cid, e, rec, foes, kit, nums) or fight_together(cid, e, foes, kit, nums) then
    return
  end
  if not sees_her(group) and pass_by(cid, e, rec, kit, nums, group) ~= "late" then
    return
  end
  flee(cid, e, group, kit and "outnumbered" or "unarmed")
  rec = records()[cid]
  rec.fled, rec.seen = threat.units_fled(group, "outnumbered"), game.tick
  rule.shoot(cid, e, rec, group, nums) -- (from her flight's first look)
end

-- What a guard's errand (commands/combat_errand.lua) uses of the loop.
M.errand_loop = { enter = enter, leave = leave, flee = flee, stop_walk = walks.stop, guards = M.guards }
-- (what a flight that cannot go on uses of the loop: commands/combat_flight_renew.lua)
M.flight_loop = { records = records, count = count, flee = flee, leg = start.leg, stop_walk = walks.stop,
  quiet_ticks = M.QUIET_TICKS, renewals = M.RENEWALS }

-- No threat round her: her errand (commands/combat_errand.lua), else calm -- within a seen nest's
-- reach she gets off it before any errand (a wave is the errand's; so is her stranded way home,
-- walked through that reach on purpose: combat_stranded.walking). `step_aside` (pass_by's): asked
-- before the calm, and before a way home that no danger calls her for (combat_defend.may_wait); its answer.
quiet = function(cid, c, e, rec, nums, group, step_aside)
  local danger = flight_way.in_danger(e, e.position, nil, rule.skipped(cid, rec))
  local off = danger and not danger.wave and not stranded.walking(cid)
  local first = not off and step_aside and defend.may_wait(cid, e)
  local moved = first and step_aside()
  if moved and moved ~= "late" then
    return moved
  end
  if not off and errand.run(cid, c, e, rec, nums, M.errand_loop) then
    return true
  end
  moved = moved or (not off and not first and step_aside and step_aside())
  if not moved then
    calm(cid, e, rec, group, off)
  end
  return moved
end

-- No unit in her read: her clearing's fight goes on (combat_errand.goes_on), else a threat the read does
-- not hold (combat_unseen.lua: a structure her way enters, a hit -- then her trail back) is fled in any
-- state (a worm is never engaged: nest_clear.lua's techniques); else quiet.
local function no_units(cid, c, e, rec, nums, group, hit, found)
  if not hit and errand.goes_on(cid, rec) then
    return clearing_on(cid, e, rec, nums)
  end
  local hidden = unseen.threat(cid, e, rule.skipped(cid, rec), hit, found) -- (every state: a step)
  if hidden then
    flee(cid, e, hidden, hidden.why, hidden.why == "hit" and 1 or nil)
  else
    quiet(cid, c, e, rec, nums, group)
  end
end

-- A unit of the look's `group` saw her: her fight is no calm one (heal).
local function came(cid, group)
  local rec = records()[cid]
  if rec and sees_her(group) then
    rec.came = true
  end
end

-- Her fight's record at a look; a clearing's state ends with its order (a member's flight ends it).
local function record_of(cid, e)
  local rec = records()[cid]
  if rec and rec.state == "clear" and not nest_clear.owns(cid) then
    leave(cid, e, "its clearing ended")
    return nil
  end
  return rec
end

-- One look at companion `cid` (reach).
local function look(cid, c)
  local e = c.entity
  arms.arm(e)
  local kit, nums = arms.armed(e) -- (no usable gun: unarmed)
  local rec = record_of(cid, e)
  local group, wide, found = look_read.read(cid, e, rec, kit, nums, M.guards(c)) -- (its read)
  if rec and rec.state ~= "aside" and #group.units > 0 then -- (her rest goes on: `seen`)
    rec.seen = game.tick
  end
  if rec then
    rec.low = math.min(rec.low or e.health, e.health)
  end
  if stranded.resumes(cid, e, rec, group) then
    leave(cid, e, "her way home goes on")
    rec = nil
  end
  check.books(cid, e, rec, M.HOLD_BOUND)
  check.outlives(cid, rule.survives(e, group, kit, nums)) -- (arcs only round units she outlives)
  local hit = unseen.hit(cid, e, #wide.units)
  stranded.turns_back(cid, e, nums)
  local way = stranded.way_point(cid)
  if way then
    worm_hit.take(cid) -- (her least exposed way home crosses a worm's range on purpose: walked on)
  elseif worm_hit.answer(cid, e, rec, rule.fought_worm(cid, rec, e), flee) then
    return -- (a worm's spit on her: out of its range by the shortest way, whatever she did)
  end
  local stood, hers, from, out = still.check(cid, e, rec, wide.units, way)
  if from then
    return flee(cid, e, from, "still", nil, out) -- (standing in a worm's keep-off: out of it)
  end
  local function refuge()
    return kit and flight_way.at_refuge(cid, e, nest_clear.backed(cid), M.STAND, may_arm)
  end
  group = still.read_of(stood, rec, group, hers, refuge) -- (units that come for her: her fight's)
  group.threat = wide.threat -- (the look's one answer: combat_look_read)
  -- (its judges of a turret's and of a companion's place, combat_flight, and of who shares her stand)
  group.saves, group.beside = rule.saves(cid, e, group, kit, nums), allies.beside(cid, e, group, kit, nums)
  group.comers = allies.comers(cid, e, kit, nums)
  if rec and rec.state == "flee" then
    came(cid, wide)
    flee_on(cid, e, rec, group, nums, kit)
    still.break_out(cid, e, records()[cid], group) -- (her steps out failed: another side)
    return
  end
  if #group.units == 0 then
    no_units(cid, c, e, rec, nums, group, hit, found)
  else
    decide(cid, e, group, kit, nums)
  end
  came(cid, wide)
  if stranded.walking(cid) then
    still.break_out(cid, e, records()[cid], group) -- (held in a worm's reach on it: another side)
  end
end

-- Companion `cid`'s part of a tick: a look when it `looks`, her calls and her fight ended where none can be.
local function turn(cid, c, looks)
  local e = c.entity
  local fights = M.role(c) and e and e.valid and not e.surface.peaceful_mode
  if fights and looks then
    fault.look(cid, c, look, M.errand_loop)
    local rec = records()[cid]
    if rec then
      rec.kit = arms.loadout(e) -- (what her death's line tells: combat_log)
    end
    nest_clear.mend(cid, e)
  elseif not fights then
    for _, kind in ipairs({ "recall", "guard", "look" }) do -- (no fight possible: the mod's calls end)
      recall.clear(cid, kind)
    end
    stranded.clear(cid)
    if M.busy(cid) or nest_clear.owns(cid) then
      M.stop(cid, e) -- (dead, no fighting role, or a peaceful map)
    end
  end
end

-- (each part guarded on its own: an error over an order or one companion takes no other's look)
function M.tick()
  local looks = game.tick % M.EVERY == 0
  if looks and storage.companions then
    u.guarded("combat", nest_clear.sweep)
  end
  for cid, c in pairs(storage.companions or {}) do
    u.guarded("combat", turn, cid, c, looks)
  end
end

-- The loop stopped for `cid` (stop command, or no fight possible).
function M.stop(cid, e)
  nest_clear.interrupt(cid, storage.companions and storage.companions[cid], "stopped")
  stand.release(cid) -- (after her order: what she set down on its walk is no more its own to take back)
  if M.busy(cid) and e and e.valid then
    leave(cid, e, "stopped")
  elseif storage.combat_loop then
    storage.combat_loop[cid] = nil
  end
end

return M

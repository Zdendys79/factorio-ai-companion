-- The companions' combat loop (factorio-ai docs/combat.md 3.4, 3.7; P28: she fights, keeps her
-- distance and flees from large numbers). The mod owns it: a state per companion, looked at every
-- EVERY ticks, a role's part from combat_threat.ROLES -- a guard reads her whole sight, her spiral
-- held while she fights (commands/scout_spiral.lua); a builder answers what comes within her gun's
-- range (her whole sight unarmed). A fight holds her task step, which starts afresh once she is
-- idle (task_pool.lua, task_pool_dispatch.hold). A clearing's state ends with its order (look).
-- Her shooting and stepping renewed every tick (renew_all); every change logged (combat_log.lua).
-- Enemy numbers: the prototypes (combat_threat, combat_numbers); shares and margins: the design's.
--   idle    -- no record; a threat read starts engage or flee (never on a peaceful surface): a group
--              she cannot kill (a booked camp once in her SIGHT), one she kills within her read
--   engage  -- killable (combat_engage_rule: time to kill x its damage a second < health - RESERVE,
--              ammo for its rounds; a unit within her SIGHT): she shoots, keeps out,
--              closes in, circles (P28); gone -> heal or idle; no fall in its rounds -> flee
--   flee    -- not killable (nor beside her carried turrets: combat_stand), below RESERVE or no ammo:
--              to her haven (combat_flight) until past the units' pursuit, shooting (spent ammo
--              made by hand: combat_rearm); armed, faster units she outlives, no refuge: arcs round
--              them, at most HOLD_BOUND a fight; else disengaged: a flight, no shot; ones she kills
--              or her clearing's expected fight -> engage. Past its deadline or with no way on a new
--              flight, a hold (a haven, a way off, arcs, a fixed mill: never standing, P28), or its
--              end with no unit near; a worm's spit: straight out of its range (combat_worm_hit)
--   heal    -- read as out of a fight: until health >= HEAL_SHARE (after a flight from a group she
--              could not kill, also QUIET_TICKS with none in that read); a unit -> engage or flee
--   storage.combat_loop[cid] = {state, since, deadline, why, target, step, flight, renewals, ...}
--   storage.combat_counts[cid] = {engage, flee, heal, late, hold} (times entered; deadlines passed;
--                                no way on); read by /fac_combat_status (combat_status.lua)
local u = require("commands.init")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local combat_log = require("commands.combat_log")
local nest_clear = require("commands.nest_clear")
local defend = require("commands.combat_defend")
local errand = require("commands.combat_errand")
local stranded = require("commands.combat_stranded")
local dodge = require("commands.combat_dodge")
local rule = require("commands.combat_engage_rule")
local check = require("commands.combat_flight_check")
local unseen = require("commands.combat_unseen")
local renewal = require("commands.combat_renew")
local roam_book = require("commands.roam_book")
local stand = require("commands.combat_stand")
local worm_hit = require("commands.combat_worm_hit")
local seen_map = require("commands.seen_map")
local aim, killable, engage_ticks = rule.aim, rule.killable, rule.engage_ticks

local M = {}

M.EVERY = threat.LOOK_TICKS -- ticks between two looks (her spiral's)
M.HEAL_SHARE = threat.HEAL_SHARE
M.STAND = 8 -- tiles from a refuge within which she stands and fights
M.QUIET_TICKS = 600 -- ticks with no unit in her read before she resumes after such a flight
M.RENEWALS = 3 -- flights renewed past their deadline in one fight before she holds and shoots
-- a fight's hold past this -- every renewal's wait once more -- is a fault (B2)
M.HOLD_BOUND = (M.RENEWALS + 1) * M.QUIET_TICKS
M.WALK_SLACK = threat.WALK_SLACK -- (a flight: plus the pursuit time)
local WALKS = renewal.WALKS -- (each tick's renewal of her states and walk: combat_renew.lua)
M.renew_all, M.renew, M.keep_flight = renewal.all, renewal.renew, renewal.keep_flight

M.role = threat.role -- (what companion `c`'s role does in a fight: combat_threat.ROLES)

-- Whether companion `c` guards (her role's).
function M.guards(c)
  local role = M.role(c)
  return role ~= nil and role.guard
end

-- The loop's record of `cid` (nil: idle) and her counters (made on first use: nil-safe).
local function records()
  storage.combat_loop = storage.combat_loop or {}
  return storage.combat_loop
end

local function count(cid, what)
  storage.combat_counts = storage.combat_counts or {}
  local counts = storage.combat_counts[cid] or { engage = 0, flee = 0, heal = 0, late = 0 }
  counts[what] = (counts[what] or 0) + 1
  storage.combat_counts[cid] = counts
end

-- Companion `cid`'s fight state ("idle" when none).
function M.state(cid)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  return rec and rec.state or "idle"
end

-- Whether companion `cid` is in any state but idle (her spiral and the pool's dispatch yield).
function M.busy(cid)
  return storage.combat_loop ~= nil and storage.combat_loop[cid] ~= nil
end

-- Her walk stopped, whoever's it was (a fight comes first).
local function stop_walk(cid, e)
  if storage.walking_queues then
    storage.walking_queues[cid] = nil
  end
  e.walking_state = { walking = false }
end

-- Her fight in `state` (counted and logged when it changes; `about` and `why` for the log).
local function enter(cid, e, state, deadline, about, why)
  local rec = records()[cid]
  if not rec or rec.state ~= state then
    count(cid, state)
    -- (the fight's own: seen -- the last tick a unit was in her watch; outnumbered -- she fled from
    -- a group she could not kill; the bounds' starts and her disengage, B2: the total counts)
    local old = rec or {}
    rec = {
      state = state,
      since = game.tick,
      why = why,
      seen = old.seen,
      outnumbered = old.outnumbered,
      renewals = old.renewals,
      held = old.held,
      failed = old.failed,
      arcs_since = old.arcs_since, disengaged = old.disengaged, refuge_since = old.refuge_since,
    }
    records()[cid] = rec
    if not WALKS[state] then
      stop_walk(cid, e)
    end
    combat_log.change(cid, e, state, about, why)
  end
  rec.deadline = deadline or rec.deadline
  return rec
end

-- Her fight over (`why`): idle again, her shooting and walking cleared, her held step resumes.
local function leave(cid, e, why)
  local rec = records()[cid]
  if rec then
    combat_log.change(cid, e, "resume", "after " .. rec.state, why)
  end
  local queues = storage.walking_queues
  local walk = rec and (rec.flight and rec.flight.queue or rec.walk)
  if walk and queues and queues[cid] == walk then
    queues[cid] = nil -- (her flight's or errand's walk ends with it)
  end
  records()[cid] = nil
  stand.release(cid) -- (her stand's turrets picked up: combat_stand.lua)
  e.shooting_state = { state = defines.shooting.not_shooting }
  e.walking_state = { walking = false }
end

-- Whether a builder may run to the guard `c` (companion `other`): a guard not fighting herself.
local function may_join(other, c)
  return M.guards(c) and not M.busy(other)
end

-- Whether the guard `c` is a refuge to fight beside: she may join her and is armed.
local function may_arm(other, c)
  return may_join(other, c) and threat.loadout(c.entity) ~= nil
end

local decide, land -- (below: a flight decides at its refuge, ends with no way on and no unit)

-- A new flight from `group`: its record entered (bounds, deadline; a group she cannot outrun:
-- her refuge, a gun turret or an armed guard, to fight there).
local function new_flight(cid, e, group, why, turn, kept)
  local was = records()[cid]
  if was and was.state == "defend" then
    defend.refuse(cid, was.wave) -- (that attack is the turrets')
  end
  if not (was and was.state == "flee") then -- (a renewal is the same flight: told once)
    nest_clear.fled(cid, storage.companions[cid], "fled: " .. why, group)
    roam_book.note(e.surface.index, group) -- (its place a danger for a while: task_pool, flights)
  end
  local limit = flight_way.reach(e, group)
  local run_ticks = limit / threat.run_speed(e)
  local deadline = game.tick + math.ceil(M.WALK_SLACK * run_ticks + (group.pursue_ticks or 0))
  local rec = enter(cid, e, "flee", deadline, combat_log.about(group.units and group or nil), why)
  local caught = group.units ~= nil and not flight_way.escapes(e, group)
  -- (each flight is bounded from where it begins, never from an earlier flight of the fight)
  rec.anchor = { x = e.position.x, y = e.position.y }
  rec.flight = {
    from = { x = e.position.x, y = e.position.y },
    threat = threat.units_fled(group, why), -- (whose units: nest_gather.unsafe)
    started = game.tick,
    limit = limit,
    distance = math.min(group.pursue_distance or 0, limit),
    ticks = group.pursue_ticks or 0, health = e.health, -- (her bites since: rule.doomed)
    why = why,
    turn = turn,
    failed = rec.failed,
    refuge = not turn and caught and flight_way.refuge(cid, e, limit, may_arm) or nil,
  }
  if kept then -- (a renewed flight keeps its last goal while that stays safe: leg_goal)
    rec.flight.goal, rec.flight.goal_cost = kept.goal, kept.cost
  end
  return rec, rec.flight
end

-- Her walk to `target` as the flight's leg (moving at once), cut at the seen map's edge (unseen
-- may hold a nest); her step dropped (combat_renew: a step steers her over any walk).
local function leg(cid, e, flight, target)
  records()[cid].step = nil
  target = seen_map.seen_end(e.surface.index, e.position, target)
  flight.queue =
    { target = target, giveup_enabled = true, moves_at_once = true, no_clearing = true, by = "combat flight" }
  storage.walking_queues = storage.walking_queues or {}
  storage.walking_queues[cid] = flight.queue
end

-- A flight (or its next leg) started: her walk to her refuge, else to the flee goal, never past
-- the flight's reach (combat_flight.reach) from where the fight began nor the seen map's edge.
-- `turn`: a new flight's turns off straight away (renewed because she was stuck; no refuge);
-- `kept`: a renewed flight's last {goal, cost}.
local function flee(cid, e, group, why, turn, kept)
  local rec = records()[cid]
  local flight = rec and rec.state == "flee" and rec.flight
  if not flight then
    rec, flight = new_flight(cid, e, group, why, turn, kept)
  end
  rec.step = nil
  local refuge = flight.refuge or check.refuge_of(e, rec, flight, group, nest_clear.backed(cid))
  flight.refuge = check.reachable(e, refuge) -- (none past the seen map's edge: her goal instead)
  flight.unarmed = threat.loadout(e) == nil -- (to her base or an armed guard, never the unknown)
  if flight.refuge or check.arcs(cid, e, rec, flight, group, rule.circling, M.HOLD_BOUND) then
    return flight.refuge and leg(cid, e, flight, flight.refuge)
  end
  local left = flight.limit - u.distance(e.position, rec.anchor)
  local goal = flight_way.leg_goal(cid, e, flight, group, flight.unarmed and may_arm or may_join, left)
  goal = seen_map.seen_goal(e.surface.index, e.position, goal) -- (never into the unseen)
  if goal then
    return leg(cid, e, flight, goal)
  end
  -- (no way on: among units she mills in place till her next look renews or holds it, else it ends)
  flight.queue = nil
  stop_walk(cid, e)
  if #(group.units or {}) == 0 then
    return land(cid, e, rec, flight, nil)
  end
  rec.step = rule.mill_here(cid, e)
end

-- Engaged: her deadline renewed while the group's rounds to kill fall; no progress -> flee.
local function engage(cid, e, group, nums, seconds, why)
  local rec = records()[cid]
  local going = rec ~= nil and rec.state == "engage"
  local stalled = going and group.rounds >= (rec.rounds_left or math.huge)
  local deadline = stalled and rec.deadline or game.tick + engage_ticks(e, group, nums, seconds)
  local target = group.nearest and group.nearest.entity
  why = rec and rec.held and "held" or why -- (killable, cornered, expected, refuge)
  rec = enter(cid, e, "engage", deadline, combat_log.about(group, target), why)
  rec.deadline, rec.rounds_left = deadline, group.rounds
  if game.tick > rec.deadline then
    count(cid, "late")
    flee(cid, e, group, "stalemate")
    records()[cid].outnumbered = true
    return
  end
  aim(rec, group, nums.range)
  check.told(cid, e, rec, "engaged", "why=" .. why, group)
  local skip, round = nest_clear.fighting(cid, false), rule.round(cid, e, group, M.STAND)
  local step, move = rule.engage_move(cid, e, group, nums, M.EVERY, rec.held, skip, round)
  rec.step = step
  if move ~= rec.move then
    rec.move = move
    combat_log.change(
      cid,
      e,
      move or "engage",
      combat_log.about(group, rec.target),
      move and "keep" or "in range"
    )
  end
end

-- Healed, or out of time: idle; else she stands (`group`: the threat read, logged).
local function heal(cid, e, group)
  local rec = records()[cid]
  local quiet_until = rec and rec.outnumbered and (rec.seen or 0) + M.QUIET_TICKS or 0
  if e.health >= M.HEAL_SHARE * e.max_health and game.tick >= quiet_until then
    leave(cid, e, "healed")
    return
  end
  local per_tick = prototypes.entity[e.name].healing_per_tick or 0
  local heal_ticks = per_tick > 0 and math.ceil(2 * e.max_health / per_tick) or 0
  local fresh = not (rec and rec.state == "heal")
  local deadline = fresh and math.max(game.tick + heal_ticks, quiet_until + M.EVERY) or nil
  rec = enter(cid, e, "heal", deadline, combat_log.about(group), "no threat")
  rec.target, rec.step = nil, nil
  if game.tick > rec.deadline then
    count(cid, "late")
    leave(cid, e, "heal past its deadline")
  end
end

-- The flight ended (its bounds passed, or its deadline: counted late): walk stopped, she heals.
land = function(cid, e, rec, flight, group)
  if game.tick > rec.deadline then
    count(cid, "late")
  end
  if storage.walking_queues[cid] == flight.queue then
    stop_walk(cid, e)
  end
  rec.flight = nil
  heal(cid, e, group)
end

-- No safe way on (counted "hold", bounded: HOLD_BOUND; P28: never standing): where check.hold_goal
-- sends her ("disengage"), looked at again in QUIET_TICKS; with none she circles the units in her
-- watch out of their reach ("arcs"; not once disengaged), else mills -- held (rec.held.stand: none
-- of this again until the threats' count or her place changes, she loses health or STAND_LOOKS pass).
local function hold(cid, e, rec, group, kit)
  count(cid, "hold")
  local arcs = #group.units > 0 and not rec.disengaged
  local about = combat_log.about(group)
  combat_log.change(cid, e, arcs and "arcs" or "disengage", about, "no safe way on, or RENEWALS spent")
  rec.held = rec.held or { since = game.tick }
  local flight, may = rec.flight, kit and may_join or may_arm
  flight.unarmed = kit == nil
  local far, away = check.hold_goal(cid, e, rec, group, may, nest_clear.backed(cid))
  flight.refuge = far
  if away then
    flight.goal, flight.goal_cost = away, math.huge -- (kept until reached: away is the way on)
  end
  rec.deadline, rec.held.stand = game.tick + M.QUIET_TICKS, nil
  if far or away then
    leg(cid, e, flight, far or away)
    return
  end
  local p = e.position
  rec.held.stand = { units = #group.units, x = p.x, y = p.y, health = e.health, since = game.tick }
  flight.queue = nil
  stop_walk(cid, e)
  rec.step = arcs and rule.circling(cid, e, group) or rule.mill(cid, e, rec.held.stand)
end

-- A flight that cannot go on among units in her watch (`about` why; stuck: `turn`, its turns): a
-- new flight bounded from where she stands, at most RENEWALS a fight; spent, or no goal: hold.
local function renew_flight(cid, e, rec, group, kit, about, turn)
  if game.tick > rec.deadline then
    count(cid, "late")
  end
  rec.renewals = (rec.renewals or 0) + 1
  if rec.renewals > M.RENEWALS then
    hold(cid, e, rec, group, kit)
    return
  end
  local why, last = rec.flight.why, rec.flight
  check.remember_failed(rec, about, rec.flight, M.RENEWALS + 1)
  rec.flight = nil
  combat_log.change(cid, e, "flee", combat_log.about(group), about .. ", units in her watch")
  -- (one way kept: a renewal that was not stuck goes on to the goal it had while that is safe)
  local kept = not turn and last.goal and { goal = last.goal, cost = last.goal_cost } or nil
  flee(cid, e, group, why, turn, kept)
  local flight = records()[cid].flight
  if not (flight.refuge or flight.queue) then
    hold(cid, e, records()[cid], group, kit)
  end
end

-- Whether the flight was renewed (renewal, renew_flight) or she stands held with nothing changed
-- (check.standing: her deadline kept ahead -- no heal among them --, no new hold, no search); else
-- a walk under PROGRESS_SHARE turns. Out of ammo in flight, her goal is picked again at once.
local function replanned(cid, e, rec, flight, group, kit)
  if not kit and not flight.unarmed then
    -- (towards her base, an armed guard or along her trail: combat_flight.goal's `unarmed`)
    flight.goal, flight.refuge, flight.queue = nil, nil, false
    stop_walk(cid, e)
    if rec.held then
      rec.held.stand = nil -- (armed she stood; unarmed her havens differ: searched again)
    end
  end
  if check.standing(rec, group, e) then
    rec.deadline = math.max(rec.deadline, game.tick + M.EVERY)
    local arcs = #group.units > 0 and not rec.disengaged -- (P28: arcs round them, else she mills)
    rec.step = arcs and rule.circling(cid, e, group) or rule.mill(cid, e, rec.held.stand)
    flight.check = nil -- (her progress measured afresh once she moves again)
    return true
  end
  local moved, could = check.progress(cid, e, rec, flight, group)
  local about, turn = check.renewal(rec, flight, group, moved)
  if about then
    renew_flight(cid, e, rec, group, kit, about, turn)
    return true
  end
  if moved and flight.queue ~= nil and moved < check.PROGRESS_SHARE * could then
    -- (a goal behind her buildings, water or no path: a new leg straight away from the group,
    -- turned once more -- combat_flight.goal's `turn` --, no refuge; flee_on starts it)
    flight.turn, flight.refuge, flight.goal = (flight.turn or 0) + 1, nil, nil
    stop_walk(cid, e)
    flight.queue = false
  end
  return false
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

-- The flight goes on (check.at_haven; arcs round faster units), a new leg when her walk ended or
-- stalled; done: heal; among units in her watch a new flight (replanned). She shoots throughout.
local function flee_on(cid, e, rec, group, nums, kit)
  local flight = rec.flight
  rule.shoot(cid, e, rec, group, nums)
  if at_haven(cid, e, rec, flight, group, nums) then
    return
  end
  if rule.turns(cid, e, flight, group, kit, nums, M.STAND) then
    decide(cid, e, group, kit, nums) -- (at her refuge, chasers she cannot outrun, her order's fight)
    return
  end
  if check.arcs(cid, e, rec, flight, group, rule.circling, M.HOLD_BOUND) then
    return -- (units faster than her, no refuge: arcs)
  end
  if replanned(cid, e, rec, flight, group, kit) then
    return
  end
  local danger = flight_way.in_danger(e, e.position)
  if check.ended(e, rec, flight, group, danger) then
    land(cid, e, rec, flight, group)
    return
  end
  if storage.walking_queues[cid] ~= flight.queue then
    local from = #group.units == 0 and (danger or flight.from)
    flee(cid, e, from and { x = from.x, y = from.y, pursue_distance = 0 } or group, flight.why)
  end
end

-- No threat round her: in a fight she heals where she stands, or -- within a seen nest's reach or
-- an acid puddle -- flees off it first. A wave's area with no unit in her read is no flight (no
-- threat near her: her steps are wave_guard's, the wave's units her loop's when they come).
local function calm(cid, e, rec, group)
  if not rec then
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

-- Whether a killable group with no unit (nor spawner) within her SIGHT is left alone (she never
-- closes from that far: it would only be circled at a distance); healing on, if she fights.
local function left_alone(cid, e, group, why)
  local far = why == "killable" and group.spawners == 0 and not threat.sighted(group)
  if far and records()[cid] then
    heal(cid, e, group)
  end
  return far
end

-- Engage a group she kills (or, once she fled the fight, one that outruns her and she outlives:
-- rule.cornered; or one she cannot outrun, at a refuge; or held: no way off it; or one that falls
-- to her and the turrets she carries, set down beside her: combat_stand.ready), else flee from it
-- (a fight that outnumbered her is marked so: she resumes only once it is gone).
decide = function(cid, e, group, kit, nums)
  local rec, can, seconds = records()[cid], killable(e, group, kit, nums)
  local why = can and "killable" or rule.taken(cid, rec, e, group, kit, nums)
  if not can and why then
    can, seconds = true, group.rounds / nums.rate -- (or the clearing's expected fight)
  end
  if rule.walks_on(cid, e, rec, group, nums, can, M.EVERY) then
    -- (on a clearing's walk -- its lure too -- a fight starts only in her reach; her walk follows
    -- the order's move, the lure's stand moving with its unit)
    errand.run(cid, storage.companions[cid], e, rec, nums, M.errand_loop)
    return
  end
  if can then
    return left_alone(cid, e, group, why) or engage(cid, e, group, nums, seconds, why)
  end
  local refuge = kit and check.at_refuge(cid, e, nest_clear.backed(cid), M.STAND, may_arm)
  if kit and (refuge or stand.ready(cid, e, group, kit, nums, M.STAND)) then
    engage(cid, e, group, nums, group.rounds / nums.rate, "refuge")
    return
  end
  flee(cid, e, group, kit and "outnumbered" or "unarmed")
  rec = records()[cid]
  rec.outnumbered, rec.seen = true, game.tick
  rule.shoot(cid, e, rec, group, nums) -- (from her flight's first look)
end

-- What a guard's errand (commands/combat_errand.lua) uses of the loop.
M.errand_loop = { enter = enter, leave = leave, flee = flee, stop_walk = stop_walk, guards = M.guards }

-- No threat round her: her errand (commands/combat_errand.lua), else calm -- within a seen nest's
-- reach she gets off it before any errand (a wave is the errand's; so is her stranded way home,
-- walked through that reach on purpose: combat_stranded.walking).
local function quiet(cid, c, e, rec, nums, group)
  local danger = flight_way.in_danger(e, e.position, nil, rule.skipped(cid, rec))
  local off = danger and not danger.wave and not stranded.walking(cid)
  if off or not errand.run(cid, c, e, rec, nums, M.errand_loop) then
    calm(cid, e, rec, group)
  end
end

-- No unit in her read: in any state a threat the read does not hold
-- (commands/combat_unseen.lua: a structure her way enters, a hit -- then her trail back) is fled;
-- else she gets off the worms in reach, never engaging them (a worm does not move, so the loop
-- has nothing to kite and her gun does not outreach it: worms are nest_clear.lua's techniques);
-- else quiet.
local function no_units(cid, c, e, rec, nums, group, hit, found)
  local hidden = unseen.threat(cid, e, rule.skipped(cid, rec), hit, found) -- (every state: a step)
  local worm = group.worms[1] and group.worms[1].entity.position
  if hidden then
    flee(cid, e, hidden, hidden.why, hidden.why == "hit" and 1 or nil)
  elseif worm then
    flee(cid, e, { x = worm.x, y = worm.y, pursue_distance = 0, pursue_ticks = 0, spread = 0 }, "nest")
  else
    quiet(cid, c, e, rec, nums, group)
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
  threat.arm(e)
  local kit = threat.loadout(e)
  local nums = kit and numbers.for_her(kit.gun, kit.ammo, kit.armor, e.force)
  local rec = record_of(cid, e)
  local kinds = nums and nums.by_name
  local reach = threat.read_reach(M.guards(c), nums, rec and rec.state ~= "heal")
  local group, wide, found = threat.read(e, kinds, reach, rule.skipped(cid, rec))
  -- (judged on every unit that joins the fight: a spawner's call for help of one of its units)
  group, wide = threat.joined(e, group, wide, kinds)
  roam_book.look(e.surface.index, e.position, wide.units) -- (a camp seen empty is gone)
  local outnumbered = roam_book.fled_on_sight(e.surface.index, wide) and not killable(e, wide, kit, nums)
  if not rec and (#group.units + #group.worms > 0 or outnumbered) then
    -- (a fight starts on all she watches: never one biter of a wave engaged)
    group, wide.spawners = wide, group.spawners
  end
  if rec and #group.units > 0 then
    rec.seen = game.tick
  end
  check.books(cid, e, rec, M.HOLD_BOUND)
  check.outlives(cid, rule.survives(e, group, kit, nums)) -- (arcs only round units she outlives)
  local hit = unseen.hit(cid, e, #wide.units)
  if worm_hit.answer(cid, e, rec, rule.fought_worm(cid, rec), flee) then
    return -- (a worm's spit on her: out of its range by the shortest way, whatever she did)
  end
  if rec and rec.state == "flee" then
    flee_on(cid, e, rec, group, nums, kit)
    return
  end
  if #group.units == 0 then
    no_units(cid, c, e, rec, nums, group, hit, found)
    return
  end
  decide(cid, e, group, kit, nums)
end

function M.tick()
  if not storage.companions then
    return
  end
  local looks = game.tick % M.EVERY == 0
  if looks then
    nest_clear.sweep()
  end
  for cid, c in pairs(storage.companions) do
    local e = c.entity
    -- (a peaceful map: no unit attacks unprovoked, and her shots would provoke it)
    if M.role(c) and e and e.valid and not e.surface.peaceful_mode then
      if looks then
        look(cid, c)
      end
    elseif M.busy(cid) or nest_clear.owns(cid) then
      M.stop(cid, e) -- (dead, a role that does not fight, or the map turned peaceful)
    end
  end
end

-- The loop stopped for `cid` (her stop command, or no fight possible any more).
function M.stop(cid, e)
  stand.release(cid)
  nest_clear.interrupt(cid, storage.companions and storage.companions[cid], "stopped")
  if M.busy(cid) and e and e.valid then
    leave(cid, e, "stopped")
  elseif storage.combat_loop then
    storage.combat_loop[cid] = nil
  end
end

return M

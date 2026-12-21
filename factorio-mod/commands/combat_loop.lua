-- The companions' combat loop (factorio-ai docs/combat.md 3.4 Seline the guard, 3.7 Nyara under
-- attack; P28: she fights, keeps her distance and flees from large numbers). The mod owns it: a
-- state per companion, looked at every EVERY ticks, what a role does in a fight from
-- combat_threat.ROLES -- a guard reads her whole sight and walks a spiral, which is held while she
-- is in any state but idle and resumes from its kept point (commands/scout_spiral.lua); a builder
-- (a companion of no role: Nyara) answers what comes within her gun's range (her whole sight
-- unarmed). A fight holds her task step, which starts afresh, before any other, once she is idle
-- again (task_pool.lua, task_pool_dispatch.hold). A clearing's state ends with its order (look).
-- Her shooting and stepping are renewed every tick (renew_all); every change logged (combat_log.lua).
-- Every enemy number comes from the prototypes (commands/combat_threat.lua,
-- commands/combat_numbers.lua); the shares and margins below are the design's.
--   idle    -- no record; any threat read starts engage or flee (never on a peaceful surface)
--   engage  -- (its arithmetic: commands/combat_engage_rule.lua)
--              the group is killable (time to kill x its damage a second < health - RESERVE, her
--              ammo holds its rounds): she shoots the nearest unit within her gun's range and
--              steps away from the threat she stands deepest within the keep of (combat_threat
--              .keep), else closes in on the nearest unit beyond her gun's range; the group gone
--              -> heal or idle; its deadline (time to kill and her run to range) renewed while
--              the group's rounds to kill fall, past it with none falling (a stalemate) -> flee
--   flee    -- not killable -- nor with turrets she carries set down beside her (combat_stand.lua) --,
--              health below RESERVE or no ammo: she walks away from the group's
--              centre towards her haven (commands/combat_flight.lua) until she is the units'
--              pursuit distance from where the flight began, their pursuit time has passed and
--              none is in sight; she shoots the nearest unit on the way; each leg keeps the
--              flight's goal while it is as safe as when picked; units in her watch that outrun her
--              and that she kills (a flight from a group that outnumbered her), or her clearing's
--              expected fight (nest_clear.expects) -> engage. Past its deadline -> heal; with a
--              unit in her watch -- then, at its bound, with no goal or stuck -- a new flight (at
--              most RENEWALS a fight; spent, or no goal: she holds -- never engages: to a haven,
--              else away from the group's densest side)
--   heal    -- she stands while no unit is within her watch (combat_threat.WATCH) until health >=
--              HEAL_SHARE -- after a flight from a group she could not kill, also until no unit
--              was within her watch for QUIET_TICKS (she resumes only once it is gone); a unit
--              near -> engage or flee; past its deadline -> idle
--   storage.combat_loop[cid] = {state, since, deadline, why, target, step, flight, renewals}
--   storage.combat_counts[cid] = {engage, flee, heal, late, hold}  (times entered; deadlines
--                                passed; holds); read by /fac_combat_status (combat_status.lua)
local u = require("commands.init")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local combat_log = require("commands.combat_log")
local nest_clear = require("commands.nest_clear")
local defend = require("commands.combat_defend")
local errand = require("commands.combat_errand")
local dodge = require("commands.combat_dodge")
local rule = require("commands.combat_engage_rule")
local check = require("commands.combat_flight_check")
local unseen = require("commands.combat_unseen")
local renewal = require("commands.combat_renew")
local roam_book = require("commands.roam_book")
local stand = require("commands.combat_stand")
local aim, killable, engage_ticks = rule.aim, rule.killable, rule.engage_ticks

local M = {}

M.EVERY = threat.LOOK_TICKS -- ticks between two looks (her spiral's)
M.RESERVE_SHARE = threat.RESERVE_SHARE
M.HEAL_SHARE = threat.HEAL_SHARE
M.STAND = 8 -- tiles from a refuge within which she stands and fights
M.QUIET_TICKS = 600 -- ticks with no unit in her watch before she resumes after such a flight
M.RENEWALS = 3 -- flights renewed past their deadline in one fight before she holds and shoots
-- a fight's hold past this -- every renewal's wait once more -- is a fault (B2)
M.HOLD_BOUND = (M.RENEWALS + 1) * M.QUIET_TICKS
M.ENGAGE_SLACK = threat.ENGAGE_SLACK -- (an engagement ...)
M.ENGAGE_MIN_TICKS = rule.ENGAGE_MIN_TICKS -- ... and at least this
M.WALK_SLACK = threat.WALK_SLACK -- (a flight: plus the pursuit time)
local WALKS = renewal.WALKS
-- (each tick's renewal of her states and her walk: commands/combat_renew.lua)
M.renew_all, M.renew, M.keep_flight = renewal.all, renewal.renew, renewal.keep_flight

-- What companion `c`'s role does in a fight (combat_threat.ROLES), nil for a role that does not fight.
M.role = threat.role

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
    -- (the fight's own: seen -- the last tick a unit was in her watch; outnumbered -- she fled
    -- from a group she could not kill)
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

-- Whether a builder may run to the guard `c` (companion `other`): a guard not fighting herself
-- (combat_flight checks that she stands off every seen nest).
local function may_join(other, c)
  return M.guards(c) and not M.busy(other)
end

-- Whether the guard `c` is a refuge to fight beside: she may join her and is armed.
local function may_arm(other, c)
  return may_join(other, c) and threat.loadout(c.entity) ~= nil
end

local decide -- (defined below: a flight that reached its refuge decides there)

-- Whether her flight turns into a fight: an armed flight at its refuge with the group still on
-- her, chasers she cannot outrun and kills (rule.turns_on), or her clearing's expected fight.
local function turns(cid, e, flight, group, kit, nums)
  local refuge = flight.refuge ~= nil and kit ~= nil and #group.units > 0
  return (refuge and u.distance(e.position, flight.refuge) <= M.STAND)
    or rule.turns_on(e, flight, group, kit, nums)
    or nest_clear.expects(cid, e, group, kit)
end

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
    started = game.tick,
    limit = limit,
    distance = math.min(group.pursue_distance or 0, limit),
    ticks = group.pursue_ticks or 0,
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

-- Her walk to `target` as the flight's leg (moving at once: walk_path.waits_for_route).
local function leg(cid, flight, target)
  flight.queue = { target = target, giveup_enabled = true, moves_at_once = true, by = "combat flight" }
  storage.walking_queues = storage.walking_queues or {}
  storage.walking_queues[cid] = flight.queue
end

-- A flight (or its next leg) started: her walk to her refuge, else to the flee goal, never
-- farther than the flight's reach (combat_flight.reach) from where the fight began; at that bound
-- she stands (flee_on: with units in her watch, never for long). A new flight's `turn`: the
-- count of turns off straight away (a flight renewed because she was stuck; no refuge); `kept`:
-- a renewed flight's last {goal, cost}.
local function flee(cid, e, group, why, turn, kept)
  local rec = records()[cid]
  local flight = rec and rec.state == "flee" and rec.flight
  if not flight then
    rec, flight = new_flight(cid, e, group, why, turn, kept)
  end
  rec.step = nil
  if flight.refuge then
    leg(cid, flight, flight.refuge)
    return
  end
  local left = flight.limit - u.distance(e.position, rec.anchor)
  flight.unarmed = threat.loadout(e) == nil -- (to her base or an armed guard, never the unknown)
  local goal = flight_way.leg_goal(cid, e, flight, group, flight.unarmed and may_arm or may_join, left)
  if not goal then
    -- (at the bound, or at her base with every way threatened: she stands, shooting what comes)
    flight.queue = nil
    stop_walk(cid, e)
    return
  end
  leg(cid, flight, goal)
end

-- Engaged: her deadline renewed while the group's rounds to kill fall (a fight she wins is no
-- stalemate); past it with no progress -> flee.
local function engage(cid, e, group, nums, seconds)
  local rec = records()[cid]
  local going = rec ~= nil and rec.state == "engage"
  local stalled = going and group.rounds >= (rec.rounds_left or math.huge)
  local deadline = stalled and rec.deadline or game.tick + engage_ticks(e, group, nums, seconds)
  local target = group.nearest and group.nearest.entity
  local why = rec and rec.held and "held" or "killable"
  rec = enter(cid, e, "engage", deadline, combat_log.about(group, target), why)
  rec.deadline, rec.rounds_left = deadline, group.rounds
  if game.tick > rec.deadline then
    count(cid, "late")
    flee(cid, e, group, "stalemate")
    records()[cid].outnumbered = true
    return
  end
  aim(rec, group, nums.range)
  local move
  rec.step, move = rule.engage_move(e, group, nums, M.EVERY, rec.held, nest_clear.fighting(cid, false))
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

-- The flight `flight` ended (its bounds passed, or its deadline: counted late): her walk stopped,
-- she heals.
local function land(cid, e, rec, flight, group)
  if game.tick > rec.deadline then
    count(cid, "late")
  end
  if storage.walking_queues[cid] == flight.queue then
    stop_walk(cid, e)
  end
  rec.flight = nil
  heal(cid, e, group)
end

-- She holds (booked "hold"; held for the rest of the fight, bounded: HOLD_BOUND): no safe way on,
-- yet never a fight with a group she would flee from -- she walks to her nearest haven on known
-- safe ground (a gun turret, an armed guard -- armed: one that may join her --, her base off every
-- wave: combat_flight.haven), else away from the densest side of the group (combat_flight
-- .off_mass), looked at again in QUIET_TICKS; only with neither she stands -- held standing
-- (rec.held.stand: no new hold, log line or search until the threats' count or her place changes,
-- she loses health or STAND_LOOKS looks passed -- combat_flight_check.standing).
local function hold(cid, e, rec, group, kit)
  count(cid, "hold")
  combat_log.change(cid, e, "hold", combat_log.about(group), "no safe way on, or RENEWALS spent")
  rec.held = rec.held or { since = game.tick }
  local flight = rec.flight
  flight.unarmed = kit == nil
  local haven = flight_way.haven(cid, e, flight.limit, kit and may_join or may_arm, group.units, rec.failed)
  local far = haven and u.distance(e.position, haven) > u.ARRIVE and haven or nil
  flight.refuge = far
  local away = not far and flight_way.off_mass(e, group.units, flight.limit) or nil
  if away then
    flight.goal, flight.goal_cost = away, math.huge -- (kept until reached: away is the way on)
  end
  rec.deadline = game.tick + M.QUIET_TICKS
  rec.held.stand = nil
  if far or away then
    leg(cid, flight, far or away)
    return
  end
  local p = e.position
  rec.held.stand = { units = #group.units, x = p.x, y = p.y, health = e.health, since = game.tick }
  flight.queue = nil
  stop_walk(cid, e)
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

-- The flight goes on, a new leg when her walk ended or it stalled (a turn); done: heal. Among
-- units in her watch never a stand nor a heal past its deadline: a new flight (replanned). She
-- shoots the nearest unit within her gun's range throughout.
local function flee_on(cid, e, rec, group, nums, kit)
  local flight = rec.flight
  aim(rec, group, nums and nums.range)
  if turns(cid, e, flight, group, kit, nums) then
    decide(cid, e, group, kit, nums) -- (at her refuge, chasers she cannot outrun, her order's fight)
    return
  end
  if replanned(cid, e, rec, flight, group, kit) then
    return
  end
  -- (a flight off a wave ends her sight beyond the margin it began at: no flip at its edge)
  local danger = flight_way.in_danger(e, e.position, flight.why == "wave" and threat.SIGHT or nil)
  if (flight_way.escaped(e, flight, group) and not danger) or game.tick > rec.deadline then
    land(cid, e, rec, flight, group)
    return
  end
  if storage.walking_queues[cid] ~= flight.queue then
    local from = #group.units == 0 and (danger or flight.from)
    flee(cid, e, from and { x = from.x, y = from.y, pursue_distance = 0 } or group, flight.why)
  end
end

-- No threat round her: she heals where she stands, or -- within a seen nest's reach, a wave's
-- area or an acid puddle -- flees off it first.
local function calm(cid, e, rec, group)
  local danger, why = dodge.unsafe(e)
  if not (rec or (danger and danger.wave)) then
    return -- (out of a fight only a wave at the base moves her: she waits off it)
  end
  if danger then
    -- (off a wave: beyond its area, her watch and her sight -- combat_flight.reach)
    local spread = danger.wave and danger.spread + threat.SIGHT or 0 -- (a nest, a puddle: her sight)
    flee(cid, e, { x = danger.x, y = danger.y, pursue_distance = 0, pursue_ticks = 0, spread = spread }, why)
  else
    heal(cid, e, group)
  end
end

-- How far round her companion `c` reads what starts a fight: a guard her sight, a builder her
-- gun's range (unarmed: her sight -- she cannot shoot back, any unit near makes her flee); in a
-- fight (`rec`) her watch (combat_threat.WATCH); nil: the sight.
local function reach(c, nums, rec)
  if rec then
    return threat.WATCH -- (in a fight: her watch -- a unit at the edge of her gun keeps it going)
  end
  if M.guards(c) or not nums then
    return nil
  end
  return nums.range
end

-- Whether she stands at a refuge (a gun turret or an armed guard, within STAND) from a group she
-- cannot outrun: there she fights.
local function at_refuge(cid, e, group)
  if flight_way.escapes(e, group) then
    return false
  end
  local refuge = flight_way.refuge(cid, e, M.STAND, may_arm)
  return refuge ~= nil
end

-- Engage a group she kills (or one she cannot outrun, at a refuge; or held: no way off it; or one
-- that falls to her and the turrets she carries, set down beside her: combat_stand.ready), else
-- flee from it (a fight that outnumbered her is marked so: she resumes only once it is gone).
decide = function(cid, e, group, kit, nums)
  local can, seconds = killable(e, group, kit, nums)
  if not can and nest_clear.expects(cid, e, group, kit) then
    can, seconds = true, group.rounds / nums.rate -- (the clearing's expected fight)
  end
  local rec = records()[cid]
  if can and rec and rec.state == "clear" and not rule.in_reach(e, group, nums, M.EVERY) then
    return -- (on a clearing's walk she reads her watch: a fight there starts only in her reach)
  end
  if can then
    engage(cid, e, group, nums, seconds)
    return
  end
  if kit and (at_refuge(cid, e, group) or stand.ready(cid, e, group, kit, nums, M.STAND)) then
    engage(cid, e, group, nums, group.rounds / nums.rate)
    return
  end
  flee(cid, e, group, kit and "outnumbered" or "unarmed")
  rec = records()[cid]
  rec.outnumbered, rec.seen = true, game.tick
  aim(rec, group, nums and nums.range) -- (she shoots from her flight's first look)
end

-- What a guard's errand (commands/combat_errand.lua) uses of the loop.
M.errand_loop = { enter = enter, leave = leave, flee = flee, stop_walk = stop_walk, guards = M.guards }

-- The order's structures her look skips (nest_clear.fighting): its worms only on her technique's
-- own step (her errand's state), never while she engages.
local function skipped(cid, rec)
  return nest_clear.fighting(cid, rec ~= nil and rec.state == "clear")
end

-- No threat round her: her errand (commands/combat_errand.lua), else calm -- within a seen nest's
-- reach she gets off it before any errand (a wave is the errand's).
local function quiet(cid, c, e, rec, nums, group)
  local danger = flight_way.in_danger(e, e.position, nil, skipped(cid, rec))
  if (danger and not danger.wave) or not errand.run(cid, c, e, rec, nums, M.errand_loop) then
    calm(cid, e, rec, group)
  end
end

-- No unit in her read: in any state a threat the read does not hold
-- (commands/combat_unseen.lua: a structure her way enters, a hit -- then her trail back) is fled;
-- else she gets off the worms in reach, never engaging them (a worm does not move, so the loop
-- has nothing to kite and her gun does not outreach it: worms are nest_clear.lua's techniques);
-- else quiet.
local function no_units(cid, c, e, rec, nums, group, hit, found)
  local hidden = unseen.threat(cid, e, skipped(cid, rec), hit, found) -- (every state: a step too)
  local worm = group.worms[1] and group.worms[1].entity.position
  if hidden then
    flee(cid, e, hidden, hidden.why, hidden.why == "hit" and 1 or nil)
  elseif worm then
    flee(cid, e, { x = worm.x, y = worm.y, pursue_distance = 0, pursue_ticks = 0, spread = 0 }, "nest")
  else
    quiet(cid, c, e, rec, nums, group)
  end
end

-- One look at companion `cid` (reach).
local function look(cid, c)
  local e = c.entity
  threat.arm(e)
  local kit = threat.loadout(e)
  local nums = kit and numbers.for_her(kit.gun, kit.ammo, kit.armor, e.force)
  local rec = records()[cid]
  if rec and rec.state == "clear" and not nest_clear.owns(cid) then
    leave(cid, e, "its clearing ended") -- (a member's flight ended the order: her walk ends too)
    rec = nil
  end
  local kinds = nums and nums.by_name
  local group, wide, found = threat.read(e, kinds, reach(c, nums, rec), skipped(cid, rec))
  -- (judged on every unit that joins the fight: a spawner's call for help of one of its units)
  group, wide = threat.joined(e, group, wide, kinds)
  roam_book.look(e.surface.index, e.position, wide.units) -- (a camp seen empty is gone)
  local outnumbered = #wide.units > 0 and not killable(e, wide, kit, nums)
  if not rec and (#group.units + #group.worms > 0 or outnumbered) then
    -- (a fight starts on all she watches: never one biter of a wave engaged, a group she cannot
    -- kill fled from at first sight)
    group = wide
  end
  if rec and #group.units > 0 then
    rec.seen = game.tick
  end
  check.books(cid, e, rec, M.HOLD_BOUND)
  local hit = unseen.hit(cid, e, #wide.units)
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

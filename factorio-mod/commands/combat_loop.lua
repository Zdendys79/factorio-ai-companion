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
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local combat_log = require("commands.combat_log")
local nest_clear = require("commands.nest_clear")
local defend = require("commands.combat_defend")
local errand = require("commands.combat_errand")
local stranded = require("commands.combat_stranded")
local recall = require("commands.home_recall")
local dodge = require("commands.combat_dodge")
local rule = require("commands.combat_engage_rule")
local allies = require("commands.combat_allies")
local check = require("commands.combat_flight_check")
local unseen = require("commands.combat_unseen")
local renewal = require("commands.combat_renew")
local roam_book = require("commands.roam_book")
local stand = require("commands.combat_stand")
local worm_hit = require("commands.combat_worm_hit")
local seen_map = require("commands.seen_map")
local look_read = require("commands.combat_look_read")
local still = require("commands.combat_still")
local guards = require("commands.combat_guards")
local renew = require("commands.combat_flight_renew")
local walks = require("commands.walk")
local aim, engage_ticks = rule.aim, rule.engage_ticks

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

M.guards = guards.guards -- (whether companion `c` guards: combat_guards.lua)
local may_join, may_arm = guards.may_join, guards.may_arm -- (a guard to run to, to fight beside)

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
      low = old.low, -- (her lowest health in this fight: a heal's end tells "healed" only after a wound)
    }
    records()[cid] = rec
    if not WALKS[state] then
      walks.stop(cid, e) -- (whoever's it was: a fight comes first)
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
    walks.drop(cid, rec.flight and rec.flight.queue or rec.walk) -- (her flight's or errand's walk)
  end
  records()[cid] = nil
  stand.release(cid) -- (her stand's turrets picked up: combat_stand.lua)
  e.shooting_state = { state = defines.shooting.not_shooting }
  walks.still(e)
end

local decide, land, quiet -- (below: a flight decides at its refuge, ends with no way on and no unit)

-- A new flight from `group`: its record entered (bounds, deadline; a group she cannot outrun:
-- her refuge, a gun turret or an armed guard, to fight there).
local function new_flight(cid, e, group, why, turn, kept)
  local was = records()[cid]
  if was and was.state == "defend" then
    defend.refuse(cid, was.wave) -- (that attack is the turrets')
  end
  if not (was and was.state == "flee") then -- (a renewal is the same flight: told once)
    local met = nest_clear.fled(cid, storage.companions[cid], "fled: " .. why, group)
    -- (its place a danger for a while: task_pool, flights; met on a clearing's way a camp, P28:
    -- the next order goes round its sight, judges its units against the kit, or is not given)
    roam_book.note(e.surface.index, group, met, e.position)
    stranded.fled(cid, e, group) -- (her stranded way home met them: planned again, off them)
  end
  local since = check.fight_health(was, e)
  local limit = flight_way.reach(e, group)
  local run_ticks = limit / threat.run_speed(e)
  local deadline = game.tick + math.ceil(M.WALK_SLACK * run_ticks + (group.pursue_ticks or 0))
  local rec = enter(cid, e, "flee", deadline, combat_log.about(group.units and group or nil), why)
  -- (each flight is bounded from where it begins, never from an earlier flight of the fight)
  rec.anchor = { x = e.position.x, y = e.position.y }
  rec.flight = check.flight_of(cid, e, group, why, turn, { limit = limit, health = since, failed = rec.failed,
    may = may_arm })
  if kept then -- (a renewed flight keeps its last goal while that stays safe: leg_goal)
    rec.flight.goal, rec.flight.goal_cost = kept.goal, kept.cost
  end
  -- (stranded or recalled out there: her flight leads towards home, combat_flight's homeward)
  rec.flight.homeward = stranded.stands(cid) or recall.stands(cid)
  return rec, rec.flight
end

-- Her walk to `target` as the flight's leg (moving at once), cut at the seen map's edge (unseen
-- may hold a nest); her step dropped (combat_renew: a step steers her over any walk).
local function leg(cid, e, flight, target)
  records()[cid].step = nil
  target = seen_map.seen_end(e.surface.index, e.position, target)
  local walk = { target = target, giveup_enabled = true, moves_at_once = true, no_clearing = true }
  flight.queue = walks.set(cid, walk, "combat flight")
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
  flight.unarmed = threat.armed(e) == nil -- (to her base or an armed guard, never the unknown)
  if flight.refuge or check.arcs(cid, e, rec, flight, group, rule.circling, M.HOLD_BOUND) then
    return flight.refuge and leg(cid, e, flight, flight.refuge)
  end
  local left = flight.limit - u.distance(e.position, rec.anchor)
  local goal = flight_way.leg_goal(cid, e, flight, group, flight.unarmed and may_arm or may_join, left)
  goal = seen_map.seen_goal(e.surface.index, e.position, goal) or check.way_off(e) -- (never into the unseen)
  if goal then
    return leg(cid, e, flight, goal)
  end
  -- (no way on: among units she mills in place till her next look renews or holds it, else it ends)
  flight.queue = nil
  walks.stop(cid, e)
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
    local about = combat_log.about(group, rec.target)
    combat_log.change(cid, e, move or "engage", about, move and "keep" or "in range")
  end
end

-- Why her heal ends, as it is: "healed" after a wound in this fight (`rec`), else "unhurt".
local function healed_why(rec, e)
  local low = math.min(rec and rec.low or e.health, e.health)
  return low < e.max_health and "healed" or "unhurt"
end

-- Healed, or out of time: idle; else she stands (`group`: the threat read, logged).
local function heal(cid, e, group)
  local rec = records()[cid]
  local quiet_until = rec and rec.outnumbered and (rec.seen or 0) + M.QUIET_TICKS or 0
  if e.health >= M.HEAL_SHARE * e.max_health and game.tick >= quiet_until then
    leave(cid, e, healed_why(rec, e))
    return
  end
  local fresh = not (rec and rec.state == "heal")
  local deadline = fresh and math.max(game.tick + threat.heal_ticks(e), quiet_until + M.EVERY) or nil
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

-- The flight goes on (a lost refuge: away; check.at_haven; arcs round faster units), a new leg when
-- her walk ended or stalled; done: heal; among units a new flight (replanned). She shoots on.
local function flee_on(cid, e, rec, group, nums, kit)
  local flight = rec.flight
  rule.shoot(cid, e, rec, group, nums)
  if check.refuge_lost(e, flight, group, nest_clear.backed(cid), M.STAND) then
    flight.refuge = nil -- (no armed turret holds it, or it lies toward the units: away instead)
    return flee(cid, e, group, flight.why)
  end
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
  if renew.replanned(cid, e, rec, flight, group, kit, M.flight_loop) then
    return
  end
  local danger = flight_way.in_danger(e, e.position)
  if check.ended(e, rec, flight, group, danger) then
    land(cid, e, rec, flight, group)
    return
  end
  if walks.get(cid) ~= flight.queue then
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

-- Whether no unit of `group` sees her on her errand's walk (decide, below).
local function unseen_on_way(e, rec, group)
  local walk = rec ~= nil and (rec.state == "defend" or rec.state == "clear")
  return walk and #still.seen_by(e, group.units) == 0
end

-- Engage a group she kills alone (combat_engage_rule.judged) -- (or, once she fled
-- the fight, one that outruns her and she outlives:
-- rule.cornered; or one she cannot outrun, at a refuge; or held: no way off it; or one that falls
-- to her and the turrets she carries, set down beside her: combat_stand.ready; only then one she
-- kills with the companions who reach it in time, each called: combat_allies.together -- her
-- own turrets first, docs/combat.md 3.4), else flee from it (a fight that outnumbered her is
-- marked so: she resumes only once it is gone) -- on her errand's walk (home, a clearing: its way
-- planned by the units' sight) only from a group a unit of which sees her (combat_still.seen_by:
-- its prototype's vision_distance and her look's run): from one that does not, no flight -- her
-- errand goes on.
decide = function(cid, e, group, kit, nums)
  local rec = records()[cid]
  local can, seconds, why = rule.judged(cid, rec, e, group, kit, nums)
  if rule.walks_on(cid, e, rec, group, nums, can, M.EVERY) then
    -- (on a clearing's walk -- its lure too -- a fight starts only in her reach; her walk follows
    -- the order's move, the lure's stand moving with its unit: a heal or a fight of her own at
    -- the backline gives way to it)
    if rec and rec.state ~= "defend" and rec.state ~= "clear" then -- (errand.run's own states)
      leave(cid, e, "the clearing goes on")
      rec = nil
    end
    errand.run(cid, storage.companions[cid], e, rec, nums, M.errand_loop)
    return
  end
  if can then
    return left_alone(cid, e, group, why) or engage(cid, e, group, nums, seconds, why)
  end
  local refuge = kit and check.at_refuge(cid, e, nest_clear.backed(cid), M.STAND, may_arm)
  local stays = rule.stays(cid, e, group, kit, nums, refuge, M.STAND, M.EVERY)
  if stays == "fight" then
    return engage(cid, e, group, nums, group.rounds / nums.rate, "refuge")
  elseif stays == "leave" then
    return leave(cid, e, "a still camp, no pursuer") -- (back to work)
  elseif stays then
    return heal(cid, e, group) -- (still at her refuge till they come into her reach)
  end
  local helped, ticks = allies.together(cid, e, group, kit, nums)
  if helped then
    return engage(cid, e, group, nums, ticks, "together")
  end
  if unseen_on_way(e, rec, group) then -- (her way, planned by their sight, goes on)
    return quiet(cid, storage.companions[cid], e, rec, nums, group)
  end
  flee(cid, e, group, kit and "outnumbered" or "unarmed")
  rec = records()[cid]
  rec.outnumbered, rec.seen = true, game.tick
  rule.shoot(cid, e, rec, group, nums) -- (from her flight's first look)
end

-- What a guard's errand (commands/combat_errand.lua) uses of the loop.
M.errand_loop = { enter = enter, leave = leave, flee = flee, stop_walk = walks.stop, guards = M.guards }
-- (what a flight that cannot go on uses of the loop: commands/combat_flight_renew.lua)
M.flight_loop = { records = records, count = count, flee = flee, leg = leg, stop_walk = walks.stop,
  quiet_ticks = M.QUIET_TICKS, renewals = M.RENEWALS }

-- No threat round her: her errand (commands/combat_errand.lua), else calm -- within a seen nest's
-- reach she gets off it before any errand (a wave is the errand's; so is her stranded way home,
-- walked through that reach on purpose: combat_stranded.walking).
quiet = function(cid, c, e, rec, nums, group)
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
  local kit, nums = threat.armed(e) -- (no usable gun: unarmed)
  local rec = record_of(cid, e)
  local group, wide, found = look_read.read(cid, e, rec, kit, nums, M.guards(c)) -- (its read)
  if rec and #group.units > 0 then
    rec.seen = game.tick
  end
  if rec then
    rec.low = math.min(rec.low or e.health, e.health)
  end
  check.books(cid, e, rec, M.HOLD_BOUND)
  check.outlives(cid, rule.survives(e, group, kit, nums)) -- (arcs only round units she outlives)
  local hit = unseen.hit(cid, e, #wide.units)
  if worm_hit.answer(cid, e, rec, rule.fought_worm(cid, rec), flee) then
    return -- (a worm's spit on her: out of its range by the shortest way, whatever she did)
  end
  local stood, hers, from, out = still.check(cid, e, rec, wide.units)
  if from then
    return flee(cid, e, from, "still", nil, out) -- (standing in a worm's keep-off: out of it)
  end
  local function refuge() return kit and check.at_refuge(cid, e, nest_clear.backed(cid), M.STAND, may_arm) end
  group = still.read_of(stood, rec, group, hers, refuge) -- (units that come for her: her fight's)
  if rec and rec.state == "flee" then
    flee_on(cid, e, rec, group, nums, kit)
    still.break_out(cid, e, records()[cid]) -- (her steps out failed: another side)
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
    else
      recall.clear(cid) -- (no fight possible: no walk home of hers stands)
      stranded.clear(cid)
      if M.busy(cid) or nest_clear.owns(cid) then
        M.stop(cid, e) -- (dead, a role that does not fight, or the map turned peaceful)
      end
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

-- The companions' combat loop (factorio-ai docs/combat.md 3.4 Seline the guard, 3.7 Nyara under
-- attack; P28: she fights, keeps her distance and flees from large numbers). The mod owns it: a
-- state per companion, looked at every EVERY ticks, what a role does in a fight from ROLES -- a
-- guard reads her whole sight and walks a spiral, which is held while she is in any state but
-- idle and resumes from its kept point (commands/scout_spiral.lua); a builder (a companion of no
-- role: Nyara) answers what comes within her gun's range (her whole sight unarmed). A fight holds
-- her task step, which starts afresh once she is idle again (task_pool.lua). Her shooting and
-- stepping are renewed every tick (renew_all). Every change is logged (commands/combat_log.lua).
-- Every enemy number comes from the prototypes (commands/combat_threat.lua,
-- commands/combat_numbers.lua); the shares and margins below are the design's.
--   idle    -- no record; any threat read starts engage or flee (never on a peaceful surface)
--   engage  -- the group is killable (time to kill x its damage a second < health - RESERVE, her
--              ammo holds its rounds): she shoots the nearest unit within her gun's range and
--              steps away from the threat she stands deepest within the keep of (combat_threat
--              .keep), else closes in on the nearest unit beyond her gun's range; the group gone
--              -> heal or idle; its deadline (time to kill and her run to range) renewed while
--              the group's rounds to kill fall, past it with none falling (a stalemate) -> flee
--   flee    -- not killable, health below RESERVE or no ammo: she walks away from the group's
--              centre towards her haven (commands/combat_flight.lua) until she is the units'
--              pursuit distance from where the flight began, their pursuit time has passed and
--              none is in sight; she shoots the nearest unit on the way. Past its deadline -> heal
--   heal    -- she stands while no unit is within her watch (combat_threat.WATCH) until health >=
--              HEAL_SHARE -- after a flight from a group she could not kill, also until no unit
--              was within her watch for QUIET_TICKS (she resumes only once it is gone); a unit
--              near -> engage or flee; past its deadline -> idle
--   storage.combat_loop[cid] = {state, since, deadline, why, target, step, flight}
--   storage.combat_counts[cid] = {engage, flee, heal, late}  (times entered; deadlines passed)
--
-- /fac_combat_status <cid>  -> {id, state, since, deadline, health, max_health, rounds, target,
--                               counts}
local u = require("commands.init")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local combat_log = require("commands.combat_log")
local nest_clear = require("commands.nest_clear")
local defend = require("commands.combat_defend")
local errand = require("commands.combat_errand")

local M = {}

-- what each role does in a fight (module header); a companion of no role is a builder
M.ROLES = { scout = { guard = true }, rover = { guard = true }, builder = { guard = false } }
M.EVERY = 15 -- ticks between two looks (her spiral's)
M.RESERVE_SHARE = threat.RESERVE_SHARE
M.HEAL_SHARE = threat.HEAL_SHARE
M.STAND = 8 -- tiles from a refuge within which she stands and fights
M.PROGRESS_TICKS = 120 -- a flight's progress looked at this often
M.PROGRESS_SHARE = 0.5 -- under this share of the run she could have made: the flight turns
M.FLIGHT_TOLD = 300 -- ticks between two progress lines of a flight
M.QUIET_TICKS = 600 -- ticks with no unit in her watch before she resumes after such a flight
M.ENGAGE_SLACK = threat.ENGAGE_SLACK -- (an engagement ...)
M.ENGAGE_MIN_TICKS = 600 -- ... and at least this
M.WALK_SLACK = threat.WALK_SLACK -- (a flight: plus the pursuit time)
M.LEG_MIN = 2 -- tiles: a flight leg shorter than this is not walked (she is at its bound)
-- the states whose walk is a walking queue (her flight, a guard's errand), not a step
local WALKS = { flee = true, defend = true, clear = true }

-- What companion `c`'s role does in a fight (ROLES), nil for a role that does not fight.
function M.role(c)
  return M.ROLES[c.role or "builder"]
end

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
    rec = { state = state, since = game.tick, why = why, seen = old.seen, outnumbered = old.outnumbered }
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

-- Whether an armed flight to a refuge reached it with the group still on her.
local function arrived(e, flight, group, kit)
  return flight.refuge ~= nil
    and kit ~= nil
    and #group.units > 0
    and u.distance(e.position, flight.refuge) <= M.STAND
end

-- A new flight from `group`: its record entered (bounds, deadline; a group she cannot outrun:
-- her refuge, a gun turret or an armed guard, to fight there).
local function new_flight(cid, e, group, why)
  local was = records()[cid]
  if was and was.state == "defend" then
    defend.refuse(cid, was.wave) -- (that attack is the turrets')
  end
  nest_clear.interrupt(cid, storage.companions[cid], "fled: " .. why)
  local limit = flight_way.reach(e, group)
  local run_ticks = limit / prototypes.entity[e.name].running_speed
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
    refuge = caught and flight_way.refuge(cid, e, limit, may_arm) or nil,
  }
  return rec, rec.flight
end

-- Her walk to `target` as the flight's leg.
local function leg(cid, flight, target)
  flight.queue = { target = target, giveup_enabled = true }
  storage.walking_queues = storage.walking_queues or {}
  storage.walking_queues[cid] = flight.queue
end

-- A flight (or its next leg) started: her walk to her refuge, else to the flee goal, never
-- farther than the flight's reach (combat_flight.reach) from where the fight began; at that bound
-- she stands.
local function flee(cid, e, group, why)
  local rec = records()[cid]
  local flight = rec and rec.state == "flee" and rec.flight
  if not flight then
    rec, flight = new_flight(cid, e, group, why)
  end
  rec.step = nil
  if flight.refuge then
    leg(cid, flight, flight.refuge)
    return
  end
  local left = flight.limit - u.distance(e.position, rec.anchor)
  local goal = left >= M.LEG_MIN and flight_way.goal(cid, e, group, may_join, left, flight.turn)
  if not goal then
    -- (at the bound, or at her base with every way threatened: she stands, shooting what comes)
    flight.queue = nil
    stop_walk(cid, e)
    return
  end
  leg(cid, flight, goal)
end

-- The nearest unit within her gun's range she shoots, or none.
local function aim(rec, group, gun_range)
  local nearest = group.nearest
  rec.target = nearest and gun_range and nearest.distance <= gun_range and nearest.entity or nil
end

-- The step away from the threat she stands deepest within the keep of, or nil.
local function step_away(e, group, gun_range)
  local worst, depth = nil, 0
  for _, list in ipairs({ group.units, group.worms }) do
    for _, one in ipairs(list) do
      local inside = threat.keep(one, gun_range, M.EVERY) - one.distance
      if inside > depth then
        worst, depth = one, inside
      end
    end
  end
  if not worst then
    return nil
  end
  local p, from = e.position, worst.entity.position
  return u.get_direction(p, { x = 2 * p.x - from.x, y = 2 * p.y - from.y })
end

-- Whether she kills `group` with `kit` before it takes her below RESERVE.
local function killable(e, group, kit, nums)
  if not kit or group.immune or group.rounds > kit.rounds then
    return false
  end
  local seconds = group.rounds / nums.rate
  return seconds * group.dps < e.health - M.RESERVE_SHARE * e.max_health, seconds
end

-- Ticks an engagement may last from now: ENGAGE_SLACK x its time to kill plus WALK_SLACK x her
-- run to her gun's range of the nearest unit (at least ENGAGE_MIN_TICKS).
local function engage_ticks(e, group, nums, seconds)
  local nearest = group.nearest
  local gap = nearest and math.max(0, nearest.distance - nums.range) or 0
  local run = gap / prototypes.entity[e.name].running_speed
  return math.max(M.ENGAGE_MIN_TICKS, math.ceil(M.ENGAGE_SLACK * seconds * 60 + M.WALK_SLACK * run))
end

-- Her move in an engagement: away from a threat whose keep she stands in ("kite"), else towards
-- the nearest unit while it is beyond her gun's range ("close"), else none.
local function engage_move(e, group, nums)
  local away = step_away(e, group, nums.range)
  if away then
    return away, "kite"
  end
  local nearest = group.nearest
  if nearest and nearest.distance > nums.range then
    return u.get_direction(e.position, nearest.entity.position), "close"
  end
  return nil, nil
end

-- Engaged: her deadline renewed while the group's rounds to kill fall (a fight she wins is no
-- stalemate); past it with no progress -> flee.
local function engage(cid, e, group, nums, seconds)
  local rec = records()[cid]
  local going = rec and rec.state == "engage"
  local progress = going and group.rounds < (rec.rounds_left or math.huge)
  local deadline = going and not progress and rec.deadline
    or game.tick + engage_ticks(e, group, nums, seconds)
  local target = group.nearest and group.nearest.entity
  rec = enter(cid, e, "engage", deadline, combat_log.about(group, target), "killable")
  rec.deadline, rec.rounds_left = deadline, group.rounds
  if game.tick > rec.deadline then
    count(cid, "late")
    flee(cid, e, group, "stalemate")
    records()[cid].outnumbered = true
    return
  end
  aim(rec, group, nums.range)
  local move
  rec.step, move = engage_move(e, group, nums)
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

-- Healed, or out of time: idle; else she stands.
local function heal(cid, e)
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
  rec = enter(cid, e, "heal", deadline, "threats=0", "no threat")
  rec.target, rec.step = nil, nil
  if game.tick > rec.deadline then
    count(cid, "late")
    leave(cid, e, "heal past its deadline")
  end
end

-- The flight `flight` ended (its bounds passed, or its deadline: counted late): her walk stopped,
-- she heals.
local function land(cid, e, rec, flight)
  if game.tick > rec.deadline then
    count(cid, "late")
  end
  if storage.walking_queues[cid] == flight.queue then
    stop_walk(cid, e)
  end
  rec.flight = nil
  heal(cid, e)
end

-- Whether the flight made under PROGRESS_SHARE of the run she could have made over the last
-- PROGRESS_TICKS (a goal behind her buildings, water or no path): it turns -- a new leg straight
-- away from the group, turned once more (combat_flight.goal's `turn`), no refuge. Every
-- FLIGHT_TOLD ticks a progress line.
local function stalled(cid, e, flight, group)
  local p = e.position
  flight.check = flight.check or { tick = game.tick, x = p.x, y = p.y }
  flight.told = flight.told or { tick = game.tick, x = p.x, y = p.y }
  if game.tick - flight.told.tick >= M.FLIGHT_TOLD then
    combat_log.flight(cid, e, flight.queue and flight.queue.target, u.distance(p, flight.told), group)
    flight.told = { tick = game.tick, x = p.x, y = p.y }
  end
  local span = game.tick - flight.check.tick
  if span < M.PROGRESS_TICKS then
    return false
  end
  local could = prototypes.entity[e.name].running_speed * span
  local moved = u.distance(p, flight.check)
  flight.check = { tick = game.tick, x = p.x, y = p.y }
  return flight.queue ~= nil and moved < M.PROGRESS_SHARE * could
end

-- A stalled flight turned: her walk stopped, a new leg straight away from the group turned once
-- more (no refuge) follows.
local function turn_if_stalled(cid, e, flight, group)
  if stalled(cid, e, flight, group) then
    flight.turn, flight.refuge = (flight.turn or 0) + 1, nil
    stop_walk(cid, e)
    flight.queue = false -- (not hers: flee_on starts the new leg)
  end
end

-- The flight goes on, a new leg when her walk ended or it stalled (a turn); done: heal. Past its
-- deadline: heal.
local function flee_on(cid, e, rec, group, nums, kit)
  local flight = rec.flight
  aim(rec, group, nums and nums.range)
  if arrived(e, flight, group, kit) then
    decide(cid, e, group, kit, nums) -- (at her refuge: she fights there)
    return
  end
  turn_if_stalled(cid, e, flight, group)
  local far = u.distance(e.position, flight.from) >= flight.distance
  local long = game.tick - flight.started >= flight.ticks
  -- (a flight off a wave ends her sight beyond the margin it began at: no flip at its edge)
  local danger = flight_way.in_danger(e.surface, e.position, flight.why == "wave" and threat.SIGHT or nil)
  if (far and long and #group.units == 0 and not danger) or game.tick > rec.deadline then
    land(cid, e, rec, flight)
    return
  end
  if storage.walking_queues[cid] ~= flight.queue then
    local from = #group.units == 0 and (danger or flight.from)
    flee(cid, e, from and { x = from.x, y = from.y, pursue_distance = 0 } or group, flight.why)
  end
end

-- No threat round her: she heals where she stands, or -- within a seen nest's reach -- flees
-- towards her base first.
local function calm(cid, e, rec)
  local danger = flight_way.in_danger(e.surface, e.position, nil, nest_clear.owns(cid))
  if not (rec or (danger and danger.wave)) then
    return -- (out of a fight only a wave at the base moves her: she waits off it)
  end
  if danger then
    local why = danger.wave and "wave" or "nest"
    -- (off a wave: beyond its area, her watch and her sight -- combat_flight.reach)
    local spread = danger.wave and danger.spread + threat.SIGHT or 0
    flee(cid, e, { x = danger.x, y = danger.y, pursue_distance = 0, pursue_ticks = 0, spread = spread }, why)
  else
    heal(cid, e)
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

-- Engage a group she kills (or one she cannot outrun, at a refuge), else flee from it (a fight
-- that outnumbered her is marked so: she resumes only once it is gone -- heal).
decide = function(cid, e, group, kit, nums)
  local can, seconds = killable(e, group, kit, nums)
  if can then
    engage(cid, e, group, nums, seconds)
    return
  end
  if kit and at_refuge(cid, e, group) then
    engage(cid, e, group, nums, group.rounds / nums.rate)
    return
  end
  flee(cid, e, group, kit and "outnumbered" or "unarmed")
  local rec = records()[cid]
  rec.outnumbered, rec.seen = true, game.tick
end

-- What a guard's errand (commands/combat_errand.lua) uses of the loop.
M.errand_loop = {
  enter = enter,
  leave = leave,
  flee = flee,
  stop_walk = stop_walk,
  guards = M.guards,
}

-- No threat round her: her errand (commands/combat_errand.lua), else calm -- within a seen nest's
-- reach she gets off it before any errand (a wave is the errand's).
local function quiet(cid, c, e, rec, nums)
  local danger = flight_way.in_danger(e.surface, e.position, nil, nest_clear.owns(cid))
  if (danger and not danger.wave) or not errand.run(cid, c, e, rec, nums, M.errand_loop) then
    calm(cid, e, rec)
  end
end

-- One look at companion `cid` (reach).
local function look(cid, c)
  local e = c.entity
  threat.arm(e)
  local kit = threat.loadout(e)
  local nums = kit and numbers.for_her(kit.gun, kit.ammo, kit.armor, e.force)
  local rec = records()[cid]
  local kinds = nums and nums.by_name
  local group, wide = threat.read(e, kinds, reach(c, nums, rec), nest_clear.owns(cid))
  local outnumbered = #wide.units > 0 and not killable(e, wide, kit, nums)
  if not rec and (#group.units + #group.worms > 0 or outnumbered) then
    -- (a fight starts on all she watches: never one biter of a wave engaged, a group she cannot
    -- kill fled from at first sight)
    group = wide
  end
  if rec and #group.units > 0 then
    rec.seen = game.tick
  end
  if rec and rec.state == "flee" then
    flee_on(cid, e, rec, group, nums, kit)
    return
  end
  if #group.units == 0 and #group.worms == 0 then
    quiet(cid, c, e, rec, nums)
    return
  end
  decide(cid, e, group, kit, nums)
end

function M.tick()
  if not storage.companions then
    return
  end
  local looks = game.tick % M.EVERY == 0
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

-- Every fighting guard's states renewed (on_tick: a character's walking state lasts one tick,
-- lua-api LuaControl.walking_state; her shooting state is renewed with it).
function M.renew_all()
  for cid, rec in pairs(storage.combat_loop or {}) do
    local c = storage.companions and storage.companions[cid]
    local e = c and c.entity
    if rec and e and e.valid then
      M.renew(cid, e)
    end
  end
end

-- Her shooting and stepping as the look decided (the game takes a character's states afresh).
function M.renew(cid, e)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  if not rec then
    return
  end
  if rec.target and rec.target.valid then
    e.shooting_state = { state = defines.shooting.shooting_enemies, position = rec.target.position }
  else
    e.shooting_state = { state = defines.shooting.not_shooting }
  end
  if rec.step then
    e.walking_state = { walking = true, direction = rec.step }
  elseif not WALKS[rec.state] then
    e.walking_state = { walking = false }
  elseif e.walking_state.walking then
    e.walking_state = e.walking_state -- (her walk, steered every 5 ticks, kept between)
  end
end

-- Her flight's or errand's walk set again (a held step's stop cleared her walk: task_pool.lua).
function M.keep_flight(cid)
  local rec = records()[cid]
  local walk = rec and (rec.flight and rec.flight.queue or rec.walk)
  if walk then
    storage.walking_queues = storage.walking_queues or {}
    storage.walking_queues[cid] = walk
  end
end

-- The loop stopped for `cid` (her stop command, or no fight possible any more).
function M.stop(cid, e)
  nest_clear.interrupt(cid, storage.companions and storage.companions[cid], "stopped")
  if M.busy(cid) and e and e.valid then
    leave(cid, e, "stopped")
  elseif storage.combat_loop then
    storage.combat_loop[cid] = nil
  end
end

commands.add_command("fac_combat_status", nil, function(cmd)
  u.safe_command(function()
    local id, c = u.find_companion(u.words(cmd.parameter)[1] or "")
    if not id then
      u.not_found()
      return
    end
    local rec = records()[id] or { state = "idle" }
    local kit = threat.loadout(c.entity)
    local target = rec.target and rec.target.valid and rec.target
    u.json_response({
      id = id,
      state = rec.state,
      since = rec.since,
      deadline = rec.deadline,
      why = rec.flight and rec.flight.why,
      health = c.entity.health,
      max_health = c.entity.max_health,
      rounds = kit and kit.rounds or 0,
      target = target and { name = target.name, x = target.position.x, y = target.position.y },
      counts = (storage.combat_counts or {})[id],
    })
  end)
end)

return M

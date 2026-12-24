-- A flight that cannot go on among the units in her watch: renewed, held or turned (factorio-ai
-- docs/combat.md 3.7; P28: never standing in a fight) -- for commands/combat_loop.lua's flight.
--
-- Why: a flight whose walk is stuck, past its deadline or among units again needs a new plan from
-- where she stands, bounded (RENEWALS a fight, then a hold: HOLD_BOUND, B2); one place for that
-- plan keeps the loop to its states.
-- What: replanned(cid, e, rec, flight, group, kit, loop) -> whether the flight was renewed, held,
-- or she stands held with nothing changed; else its leg turned when it stalls. `loop`: the combat
-- loop's own (combat_loop.flight_loop: records, count, flee, leg, stop_walk, quiet_ticks, renewals).
local threat = require("commands.combat_threat")
local combat_log = require("commands.combat_log")
local nest_clear = require("commands.nest_clear")
local rule = require("commands.combat_engage_rule")
local check = require("commands.combat_flight_check")
local flight_way = require("commands.combat_flight")
local guards = require("commands.combat_guards")

local M = {}

-- No safe way on (counted "hold", bounded: HOLD_BOUND; P28: never standing): where hold_goal
-- sends her ("disengage"), looked at again in QUIET_TICKS; with none she circles the units in her
-- watch out of their reach ("arcs"; not once disengaged), else mills -- held (rec.held.stand: none
-- of this again until the threats' count or her place changes, she loses health or STAND_LOOKS pass).
local function hold(cid, e, rec, group, kit, loop)
  loop.count(cid, "hold")
  local arcs = #group.units > 0 and not rec.disengaged
  local about = combat_log.about(group)
  combat_log.change(cid, e, arcs and "arcs" or "disengage", about, "no safe way on, or RENEWALS spent")
  rec.held = rec.held or { since = game.tick }
  local flight, may = rec.flight, kit and guards.may_join or guards.may_arm
  flight.unarmed = kit == nil
  local far, away = flight_way.hold_goal(cid, e, rec, group, may, nest_clear.backed(cid))
  flight.refuge = far
  if away then
    flight.goal, flight.goal_cost = away, math.huge -- (kept until reached: away is the way on)
  end
  rec.deadline, rec.held.stand = game.tick + loop.quiet_ticks, nil
  if far or away then
    loop.leg(cid, e, flight, far or away)
    return
  end
  local p = e.position
  rec.held.stand = { units = #group.units, x = p.x, y = p.y, health = e.health, since = game.tick }
  flight.queue = nil
  loop.stop_walk(cid, e)
  rec.step = arcs and rule.circling(cid, e, group) or rule.mill(cid, e, rec.held.stand)
end

-- A flight that cannot go on among units in her watch (`about` why; stuck: `turn`, its turns): a
-- new flight bounded from where she stands, at most RENEWALS a fight; spent, or no goal: hold.
local function renew_flight(cid, e, rec, group, kit, about, turn, loop)
  if game.tick > rec.deadline then
    loop.count(cid, "late")
  end
  rec.renewals = (rec.renewals or 0) + 1
  if rec.renewals > loop.renewals then
    hold(cid, e, rec, group, kit, loop)
    return
  end
  local why, last = rec.flight.why, rec.flight
  check.remember_failed(rec, about, rec.flight, loop.renewals + 1)
  rec.flight = nil
  combat_log.change(cid, e, "flee", combat_log.about(group), about .. ", units in her watch")
  -- (one way kept: a renewal that was not stuck goes on to the goal it had while that is safe)
  local kept = not turn and last.goal and { goal = last.goal, cost = last.goal_cost } or nil
  loop.flee(cid, e, group, why, turn, kept)
  local flight = loop.records()[cid].flight
  if not (flight.refuge or flight.queue) then
    hold(cid, e, loop.records()[cid], group, kit, loop)
  end
end

-- Whether the flight was renewed (renewal, renew_flight) or she stands held with nothing changed
-- (check.standing: her deadline kept ahead -- no heal among them --, no new hold, no search); else
-- a walk under PROGRESS_SHARE turns. Out of ammo in flight, her goal is picked again at once.
function M.replanned(cid, e, rec, flight, group, kit, loop)
  if not kit and not flight.unarmed then
    -- (towards her base, an armed guard or along her trail: combat_flight.goal's `unarmed`)
    flight.goal, flight.refuge, flight.queue = nil, nil, false
    loop.stop_walk(cid, e)
    if rec.held then
      rec.held.stand = nil -- (armed she stood; unarmed her havens differ: searched again)
    end
  end
  if check.standing(rec, group, e) then
    rec.deadline = math.max(rec.deadline, game.tick + threat.LOOK_TICKS)
    local arcs = #group.units > 0 and not rec.disengaged -- (P28: arcs round them, else she mills)
    rec.step = arcs and rule.circling(cid, e, group) or rule.mill(cid, e, rec.held.stand)
    flight.check = nil -- (her progress measured afresh once she moves again)
    return true
  end
  local moved, could = check.progress(cid, e, flight, group)
  local about, turn = check.renewal(rec, flight, group, moved)
  if about then
    renew_flight(cid, e, rec, group, kit, about, turn, loop)
    return true
  end
  if moved and flight.queue ~= nil and moved < check.PROGRESS_SHARE * could then
    -- (a goal behind her buildings, water or no path: a new leg straight away from the group,
    -- turned once more -- combat_flight.goal's `turn` --, no refuge; flee_on starts it)
    flight.turn, flight.refuge, flight.goal = (flight.turn or 0) + 1, nil, nil
    check.turn_told(cid, e, flight, group, moved, could)
    loop.stop_walk(cid, e)
    flight.queue = false
  end
  return false
end

return M

-- The checks of a companion's flight (commands/combat_loop.lua; factorio-ai docs/combat.md 3.7):
-- its progress, why it cannot go on among units in her watch, and the bound of a fight's hold (B2:
-- a hold past its bound is a fault).
--   progress(cid, e, rec, flight, group) -- her move over the last PROGRESS_TICKS and the run she
--                               could have made (nil between two checks); every FLIGHT_TOLD ticks
--                               of the fight's flights a progress line
--   told(cid, e, rec, word, detail, group) -- a progress line of her fight every FLIGHT_TOLD ticks
--                               (combat_log.progress; `rec.told`: the last one's tick and place)
--   stalled(cid, e, flight) -- a walk that left her in place STALL_TICKS: a fault, path asked again
--   refuge_of(e, rec, flight, group, backed) -- a flight's refuge from units (P28): her backline
--                               (`backed`), else our armed turret -- any in reach once a flight
--                               was renewed; none for a flight off a place (a nest's reach, acid:
--                               its goal is off it)
--   at_haven(cid, e, rec, flight, group, stand_tiles, bound) -- at her refuge from units that do
--                               not catch her: "circle" (she runs round it, units in her watch,
--                               at most `bound` ticks a fight -- rec.refuge_since, kept across
--                               its flights --: past it a [HOLD FAULT] and "fight", her
--                               engagement there) or "land" (no unit, escaped); off it, held by
--                               adjacent units: "break" (combat_breakout); else nil
--   arcs(cid, e, rec, flight, group, circling, bound) -- armed, units faster than her that she
--                               outlives, no refuge: she circles (no goal), every look, at
--                               most `bound` ticks a fight (past it a [HOLD FAULT]: she
--                               disengages, a flight out of their sight)
--   way_off(e) -- with no flight goal (the seen map cut it), standing in a seen structure's
--                               keep-off: the point straight out of it (its reach and ARRIVE off
--                               it) -- out of a worm's range whatever the map beyond, never
--                               standing in it; else nil
--   fight_health(was, e) -- her health when the fight's first flight began (`was`: her record;
--                               a renewal keeps it), else now: rule.doomed's measure of her bites
--   reachable(e, refuge) -- `refuge` while her walk to it makes progress on the seen map (cut at
--                               its edge farther than ARRIVE from her, or she is at it), else nil
--   ended(e, rec, flight, group, danger) -- whether the flight ends: escaped off any danger
--                               (`danger`: the one she stands in), disengaged from units now out of
--                               her sight (one in a nest's danger too: her heal flees it afresh),
--                               or past its deadline
--   at_refuge(cid, e, home, stand, may) -- whether she stands within `stand` tiles of a refuge:
--                               her backline's home (`home`), an armed guard she may join (`may`)
--                               or a gun turret -- there she fights, whatever the units' speed
--                               (P28: the turrets kill them)
--   hold_goal(cid, e, rec, group, may, ours) -- a held flight's refuge, its way off, and whether
--                               the units outrun her (module body)
--   standing(rec, group, e)  -- whether she stands held (the hold found no haven and no escape
--                               spot: rec.held.stand) and nothing changed since -- the same count
--                               of units in her watch, her place within ARRIVE, no health lost --
--                               for under STAND_LOOKS looks: no new hold then
--   renewal(rec, flight, group, moved) -- why the flight is renewed, and a stuck one's turn
--   hold_bound(cid, e, rec, bound) -- a fault logged once when the fight's hold passed `bound`
--   books(cid, e, rec, bound)  -- a look's books: hold_bound; out of a fight (no `rec`) or on a
--                               clearing's walk, her trail (combat_flight.note_trail) off every
--                               seen danger
--   remember_failed(rec, about, flight, kept) -- a renewal's failed goal booked in the fight's
--                               `failed` list (its newest `kept`): the flight's goal or haven --
--                               "no way on": reached among units; "stuck": not reachable
local u = require("commands.init")
local combat_log = require("commands.combat_log")
local flight_way = require("commands.combat_flight")
local threat = require("commands.combat_threat")
local way_walk = require("commands.combat_way_walk")
local dodge = require("commands.combat_dodge")
local spots = require("commands.nest_turret_spots")
local breakout = require("commands.combat_breakout")
local seen_map = require("commands.seen_map")

local M = {}

M.PROGRESS_TICKS = way_walk.CHECK_TICKS -- a flight's progress looked at this often
M.PROGRESS_SHARE = 0.5 -- under this share of the run she could have made: the flight turns
M.STUCK_TILES = 1 -- under this moved over a check with units in her watch: she is stuck
M.FLIGHT_TOLD = 300 -- ticks between two progress lines of a flight
M.STAND_LOOKS = 4 -- looks a held stand lasts at most before she searches again
M.STALL_TICKS = 60 -- ticks her flight's walk may leave her in place before it is a fault
M.STALL_TILES = 0.2 -- under this moved over STALL_TICKS: her walk did not move her

function M.told(cid, e, rec, word, detail, group)
  local p = e.position
  rec.told = rec.told or { tick = game.tick, x = p.x, y = p.y }
  if game.tick - rec.told.tick >= M.FLIGHT_TOLD then
    combat_log.progress(cid, e, word, detail, u.distance(p, rec.told), group)
    rec.told = { tick = game.tick, x = p.x, y = p.y }
  end
end

function M.progress(cid, e, rec, flight, group)
  local p = e.position
  flight.check = flight.check or { tick = game.tick, x = p.x, y = p.y }
  local goal = flight.queue and flight.queue.target
  local detail = goal and string.format("goal=(%.1f,%.1f)", goal.x, goal.y) or "goal=none"
  M.told(cid, e, rec, "fleeing", detail, group)
  M.stalled(cid, e, flight)
  local span = game.tick - flight.check.tick
  if span < M.PROGRESS_TICKS then
    return nil
  end
  local moved = u.distance(p, flight.check)
  flight.check = { tick = game.tick, x = p.x, y = p.y }
  return moved, threat.run_speed(e) * span
end

function M.standing(rec, group, e)
  local stand = rec.held and rec.held.stand
  return stand ~= nil
    and rec.flight.queue == nil
    and stand.units == #group.units
    and u.distance(e.position, stand) <= u.ARRIVE
    and e.health >= stand.health
    and game.tick - stand.since < M.STAND_LOOKS * threat.LOOK_TICKS
end

-- A flight's walk that left her in place for STALL_TICKS: a fault, logged, and its path asked
-- afresh (the walking queue set anew: the walker plans its route again).
function M.stalled(cid, e, flight)
  local p = e.position
  local still = flight.still
  local walking = flight.queue and storage.walking_queues and storage.walking_queues[cid] == flight.queue
  if not walking or not still or u.distance(p, still) > M.STALL_TILES then
    flight.still = { tick = game.tick, x = p.x, y = p.y }
    return
  end
  if game.tick - still.tick < M.STALL_TICKS then
    return
  end
  local goal = flight.queue.target
  combat_log.change(cid, e, "walk-stalled", string.format("goal=(%.1f,%.1f)", goal.x, goal.y),
    string.format("FAULT: her walk left her in place %d ticks; its path asked again", game.tick - still.tick))
  local queue = {}
  for key, value in pairs(flight.queue) do
    queue[key] = value
  end
  flight.queue, flight.still = queue, nil
  storage.walking_queues = storage.walking_queues or {}
  storage.walking_queues[cid] = queue
end

function M.refuge_of(e, rec, flight, group, backed)
  if not (group.units and #group.units > 0) then
    return nil
  end
  local turret = rec.renewals and flight_way.turret_refuge(e, flight.limit)
  return backed or turret or flight_way.caught_refuge(e, group, flight.limit)
end

-- At her flight's refuge (within `stand_tiles`) from units that do not catch her: "circle" -- she
-- runs round the refuge at a turret spot's gap, never a new goal off it (P28: at our turrets she
-- stays, moving) -- while units are in her watch, at most `bound` ticks from the flight's start
-- (B2: past it a [HOLD FAULT], logged once, and "fight": the flight ends in an engagement there,
-- round the refuge, never a new flight to it); "land" once no unit is in her watch
-- (nothing for the turrets to kill: worms or a nest's reach are no reason to circle) or the flight
-- escaped. Off it, held by units next to her: "break" (combat_breakout.move: she steps out of
-- their ring). nil elsewhere, or with units on her at it (her turn decides the fight there).
function M.at_haven(cid, e, rec, flight, group, stand_tiles, bound)
  local refuge = flight.refuge
  if not refuge or u.distance(e.position, refuge) > stand_tiles then
    return breakout.move(cid, e, rec, flight, group)
  end
  if #group.units > 0 and not flight_way.escapes(e, group) then
    return nil
  end
  if #group.units == 0 or flight_way.escaped(e, flight, group) then
    return "land"
  end
  rec.refuge_since = rec.refuge_since or game.tick -- (the fight's first circle: B2, the total counts)
  if game.tick - rec.refuge_since > bound then
    local text = "[ai-companion] [HOLD FAULT] combat: #%d circled her refuge at (%.1f,%.1f) %d ticks,"
      .. " past its bound %d -- released: she fights there"
    log(string.format(text, cid, refuge.x, refuge.y, game.tick - rec.refuge_since, bound))
    return "fight"
  end
  storage.walking_queues = storage.walking_queues or {}
  if storage.walking_queues[cid] == flight.queue then
    storage.walking_queues[cid] = nil
  end
  rec.step = dodge.orbit(cid, e, refuge, spots.SPOT_GAP).step
  rec.deadline = math.max(rec.deadline, game.tick + threat.LOOK_TICKS)
  flight.check, flight.still = nil, nil
  return "circle"
end

-- Whether units in her watch are faster than her run (the prototypes' speeds): whatever their
-- pursuit, a flight from them ends where they catch her (P28).
local function faster(e, group)
  return #(group.units or {}) > 0 and (group.speed or 0) > threat.run_speed(e)
end

-- Whether she disengages from the fight's units for the rest of it (rec.disengaged, logged once):
-- she does not outlive them (outlives: read each look), or she
-- has circled them past the arcs' bound `bound` (from her first arc, rec.arcs_since: B2, the
-- total counts; a [HOLD FAULT]) -- a flight out of their sight with no shot at them (combat_loop's
-- aim: a shot draws them on), units off their camp or nest following only to their pursuit's leash.
local function arcs_spent(cid, e, rec, group, bound)
  rec.arcs_since = rec.arcs_since or game.tick
  if rec.disengaged then
    return true
  end
  local past = game.tick - rec.arcs_since > bound
  if not (past or (storage.combat_outlives or {})[cid] == false) then
    return false
  end
  rec.disengaged = true
  if past then
    local text = "[ai-companion] [HOLD FAULT] combat: #%d circled units on arcs at (%.1f,%.1f) %d ticks, "
      .. "past its bound %d -- she disengages out of their sight"
    log(string.format(text, cid, e.position.x, e.position.y, game.tick - rec.arcs_since, bound))
  else
    local why = "she does not outlive them, no turret near"
    combat_log.change(cid, e, "disengage", combat_log.about(group), why)
  end
  return true
end

-- Whether she outlives the units of her look (combat_engage_rule.survives), booked each look
-- (storage.combat_outlives[cid]) before her flight is decided.
function M.outlives(cid, yes)
  storage.combat_outlives = storage.combat_outlives or {}
  storage.combat_outlives[cid] = yes
end

-- Whether her flight turns on arcs (P28), looked at every look of it: armed, units in her watch
-- faster than her that she outlives, no refuge of ours in reach, the arcs' bound not spent
-- (arcs_spent; else she disengages) -- a run
-- off them cannot succeed and a far goal only adds their bites; her walk stopped, her step
-- circles the nearest unit out of its reach (`circling`: combat_engage_rule's) while she shoots,
-- until they are gone.
function M.arcs(cid, e, rec, flight, group, circling, bound)
  if flight.refuge or flight.unarmed or not faster(e, group) then
    return false
  end
  if arcs_spent(cid, e, rec, group, bound) then
    return false
  end
  storage.walking_queues = storage.walking_queues or {}
  if storage.walking_queues[cid] == flight.queue then
    storage.walking_queues[cid] = nil
  end
  -- (no walk of hers: flee_on asks the flight again at every look, her progress measured afresh)
  flight.queue, flight.check, flight.still = false, nil, nil
  rec.step = circling(cid, e, group)
  rec.deadline = math.max(rec.deadline, game.tick + threat.LOOK_TICKS)
  return true
end

-- Where a held flight goes (combat_loop's hold): `ours` (her backline's home) or our armed gun
-- turret in the flight's reach (P28: first); else -- from units no faster than her, or unarmed
-- (her base or an armed guard: no fight of her own) -- her
-- nearest haven on known safe ground (combat_flight.haven, `may`: the guards she may join), else
-- off the group's densest side (off_mass). Its refuge (farther than ARRIVE) or nil, its way off
-- or nil, and whether units faster than her face her armed (then no far goal: she circles them).
function M.way_off(e)
  local rec = flight_way.nest_danger(e, e.position)
  return rec and u.toward(rec, e.position, threat.structure_reach(rec.name, e) + u.ARRIVE) or nil
end

function M.fight_health(was, e)
  local flight = was and was.state == "flee" and was.flight
  return flight and flight.health or e.health
end

function M.reachable(e, refuge)
  if not refuge or u.distance(e.position, refuge) <= u.ARRIVE then
    return refuge
  end
  return seen_map.seen_goal(e.surface.index, e.position, refuge) and refuge or nil
end

function M.ended(e, rec, flight, group, danger)
  local out_of_sight = rec.disengaged and flight.threat ~= nil and #group.units == 0
  return (flight_way.escaped(e, flight, group) and not danger) or out_of_sight or game.tick > rec.deadline
end

function M.at_refuge(cid, e, home, stand, may)
  return (home and u.distance(e.position, home) <= stand)
    or (flight_way.refuge(cid, e, stand, may) or flight_way.turret_refuge(e, stand)) ~= nil
end

function M.hold_goal(cid, e, rec, group, may, ours)
  local flight = rec.flight
  local outrun = not (flight.unarmed or rec.disengaged) and faster(e, group)
  local haven = ours or flight_way.turret_refuge(e, flight.limit)
  if not (haven or outrun) then
    haven = flight_way.haven(cid, e, flight.limit, may, group.units, rec.failed)
  end
  local far = haven and u.distance(e.position, haven) > u.ARRIVE and haven or nil
  local away = not (far or outrun) and flight_way.off_mass(e, group.units, flight.limit) or nil
  return far, away, outrun
end

-- Why a flight among units in her watch cannot go on, and a stuck one's turn, or nil: stuck (under
-- STUCK_TILES over a check: turned), at its bound or with no goal, or past its deadline (no heal
-- among them).
function M.renewal(rec, flight, group, moved)
  if #group.units == 0 then
    return nil
  end
  if moved ~= nil and moved < M.STUCK_TILES then
    return "stuck", (flight.turn or 0) + 1
  end
  if flight.queue == nil then
    return "no way on"
  end
  return game.tick > rec.deadline and "past its deadline" or nil
end

function M.remember_failed(rec, about, flight, kept)
  local place = (about == "no way on" or about == "stuck") and (flight.goal or flight.refuge)
  if not place then
    return
  end
  rec.failed = rec.failed or {}
  table.insert(rec.failed, { x = place.x, y = place.y })
  if #rec.failed > kept then
    table.remove(rec.failed, 1)
  end
end

function M.hold_bound(cid, e, rec, bound)
  local held = rec and rec.held
  if not held or held.told or game.tick - held.since <= bound then
    return
  end
  held.told = true
  log(
    string.format(
      "[ai-companion] [FAULT] combat: #%d held in a fight for %d ticks (bound %d) at (%.1f,%.1f)",
      cid,
      game.tick - held.since,
      bound,
      e.position.x,
      e.position.y
    )
  )
end

function M.books(cid, e, rec, bound)
  M.hold_bound(cid, e, rec, bound)
  if (not rec or rec.state == "clear") and not flight_way.in_danger(e, e.position) then
    flight_way.note_trail(cid, e)
  end
end

return M

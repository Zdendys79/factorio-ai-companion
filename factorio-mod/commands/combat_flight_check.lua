-- The checks of a companion's flight (commands/combat_loop.lua; factorio-ai docs/combat.md 3.7):
-- its progress, why it cannot go on among units in her watch, and the bound of a fight's hold (B2:
-- a hold past its bound is a fault).
--   progress(cid, e, flight, group) -- her move over the last PROGRESS_TICKS and the run she
--                               could have made at the speed she had at each look -- her gun slows
--                               her while she shoots -- (nil between two checks); at each check a progress
--                               line with her walk's state (combat_still_line.walk_of)
--   told(cid, e, rec, word, detail, group) -- a progress line of her fight every TOLD_TICKS ticks
--                               (combat_log.progress; `rec.told`: the last one's tick and place)
--   route_told(cid, e, rec)  -- the ticks its first answered walk waited for its route and whether the
--                               answer was one, one line a flight: how long she runs before she
--                               knows her way
--   route_bends(e, flight, group) -- once its walk has a route: whether that route brings her
--                               nearer to units the straight way to its goal keeps off
--                               (combat_flight_ground.bends): that goal is given up, a `failed` place of
--                               the flight -- once a flight (another goal's route may bend too, and with
--                               none left she would stand), and never one at our turrets, where she lives
--   turn_told(cid, e, flight, group, moved, could) -- one line of a flight turned for the little way it
--                               made
--   stalled(cid, e, flight) -- a walk that left her in place STALL_TICKS: a fault (on a route the
--                               walker asks another: walk_steer.lua; without one it asks again at its
--                               own pace: walk_path.lua)
--   runs(cid, e, rec) -- whether her flight's walk carries her on: under way, and not two looks and more
--                               in which it left her in place (`rec.stood`, kept over the flight's
--                               renewals; asked at every look: combat_engage_rule.shoot)
--   at_haven(cid, e, rec, flight, group, stand_tiles, bound) -- at her refuge from units that do
--                               not catch her, or unarmed: "circle" (she runs round it, units in her watch,
--                               at most `bound` ticks a fight -- rec.refuge_since, kept across
--                               its flights --: past it a [HOLD FAULT] and "fight", her
--                               engagement there) or "land" (no unit sees her, escaped); off it,
--                               held by adjacent units: "break" (combat_breakout); else nil
--   arcs(cid, e, rec, flight, group, circling, bound) -- armed, units faster than her that see her
--                               and she outlives, no refuge: she circles (no goal), every look, at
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
--   flight_of(e, group, why, turn, bounds) -- a new flight's record from `group` (`bounds`:
--                               its limit, her health at the fight's first flight, the fight's
--                               failed goals): bounded from where it begins; its refuge is
--                               combat_flight.refuge_of's to choose
--   standing(rec, group, e)  -- whether she stands held (the hold found no haven and no escape
--                               spot: rec.held.stand) and nothing changed since -- the same count
--                               of units in her watch, her place within ARRIVE, no health lost --
--                               for under STAND_LOOKS looks: no new hold then
--   renewal(rec, flight, group, moved) -- why the flight is renewed, and a stuck one's turn
--   hold_bound(cid, e, rec, bound) -- a fault logged once when the fight's hold passed `bound`
--   books(cid, e, rec, bound)  -- a look's books: hold_bound; out of a fight (no `rec`) or on a
--                               clearing's walk, her trail (combat_trail.note) off every
--                               seen danger
--   remember_failed(rec, about, flight, kept) -- a renewal's failed goal booked in the fight's
--                               `failed` list (its newest `kept`): the flight's goal or haven --
--                               "no way on": reached among units; "stuck": not reachable
local u = require("commands.init")
local combat_log = require("commands.combat_log")
local bounded_hold = require("commands.bounded_hold")
local flight_way = require("commands.combat_flight")
local threat = require("commands.combat_threat")
local way_walk = require("commands.combat_way_walk")
local dodge = require("commands.combat_dodge")
local breakout = require("commands.combat_breakout")
local still = require("commands.combat_still")
local still_line = require("commands.combat_still_line")
local seen_map = require("commands.seen_map")
local trail = require("commands.combat_trail")
local walks = require("commands.walk")

local M = {}

M.PROGRESS_TICKS = way_walk.CHECK_TICKS -- a flight's progress looked at this often
M.PROGRESS_SHARE = 0.5 -- under this share of the run she could have made: the flight turns
M.STUCK_TILES = 1 -- under this moved over a check with units in her watch: she is stuck
M.TOLD_TICKS = 300 -- ticks between two progress lines of an engagement
M.STAND_LOOKS = 4 -- looks a held stand lasts at most before she searches again
M.STALL_TICKS = 60 -- ticks her flight's walk may leave her in place before it is a fault
M.STALL_TILES = 0.2 -- under this moved over STALL_TICKS: her walk did not move her

function M.told(cid, e, rec, word, detail, group)
  local p = e.position
  rec.told = rec.told or { tick = game.tick, x = p.x, y = p.y }
  if game.tick - rec.told.tick >= M.TOLD_TICKS then
    combat_log.progress(cid, e, word, detail, u.distance(p, rec.told), group)
    rec.told = { tick = game.tick, x = p.x, y = p.y }
  end
end

function M.progress(cid, e, flight, group)
  local p = e.position
  flight.check = flight.check or { tick = game.tick, x = p.x, y = p.y }
  M.stalled(cid, e, flight)
  local last = flight.check
  last.could = (last.could or 0) + threat.run_speed(e) * (game.tick - (last.looked or last.tick))
  last.looked = game.tick
  if game.tick - last.tick < M.PROGRESS_TICKS then
    return nil
  end
  local moved = u.distance(p, last)
  flight.check = { tick = game.tick, x = p.x, y = p.y }
  combat_log.progress(cid, e, "fleeing", still_line.walk_of(cid), moved, group)
  return moved, last.could
end

-- what the first answer to a walk's route request was (walk_path.lua: q.route_answer)
local ANSWERS = { found = "was answered", none = "found no route", later = "was put off (try again later)" }

function M.route_told(cid, e, rec)
  local walk = rec.flight.queue
  if rec.route_told or not (walk and walk.route_wait) then
    return
  end
  rec.route_told = true
  local goal = string.format("goal=(%.1f,%.1f)", walk.target.x, walk.target.y)
  local answer = ANSWERS[walk.route_answer]
  local why = string.format("its route request %s after %d ticks", answer, walk.route_wait)
  combat_log.change(cid, e, "flee-route", goal, why)
end

function M.route_bends(e, flight, group)
  local walk, haven = flight.queue, flight.refuge ~= nil and flight.guard == nil
  if #group.units == 0 or haven or flight.bent or not (walk and walk.path) then
    return false
  end
  local points = {}
  for i = walk.path_idx or 1, #walk.path do
    points[#points + 1] = walk.path[i].position
  end
  if not flight_way.bends(e, points, walk.target, group.units) then
    return false
  end
  flight.bent = true
  flight.failed = flight.failed or {}
  table.insert(flight.failed, { x = walk.target.x, y = walk.target.y })
  return true
end

function M.turn_told(cid, e, flight, group, moved, could)
  local about = string.format("turn=%d %s", flight.turn, combat_log.about(group))
  local why = "she moved %.1f tiles since the last check, could have made %.1f: a new leg"
  combat_log.change(cid, e, "flee-turn", about, string.format(why, moved, could))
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

-- A flight's walk that left her in place for STALL_TICKS: a fault, logged.
function M.stalled(cid, e, flight)
  local stood = walks.is_mine(cid, flight.queue) and flight.still or {}
  flight.still = stood
  if walks.moved_since(stood, e.position, M.STALL_TILES) or game.tick - stood.since < M.STALL_TICKS then
    return
  end
  local goal = flight.queue.target
  local why = "FAULT: her walk left her in place %d ticks"
  combat_log.change(cid, e, "walk-stalled", string.format("goal=(%.1f,%.1f)", goal.x, goal.y),
    string.format(why, game.tick - stood.since))
  flight.still = nil
end

function M.runs(cid, e, rec)
  rec.stood = rec.stood or {}
  walks.moved_since(rec.stood, e.position, M.STALL_TILES)
  local stands = game.tick - rec.stood.since >= 2 * threat.LOOK_TICKS
  return not stands and rec.flight ~= nil and walks.is_mine(cid, rec.flight.queue)
end

-- At her flight's refuge (within `stand_tiles`) from units that do not catch her -- or from any,
-- unarmed: she has no turn to fight there, and never stands --: "circle" -- she
-- runs round the refuge at a turret spot's gap, never a new goal off it (P28: at our turrets she
-- stays, moving) -- while a unit in her watch sees her, at most `bound` ticks from the flight's start
-- (B2: past it a [HOLD FAULT], logged once, and "fight": the flight ends in an engagement there,
-- round the refuge, never a new flight to it); "land" once no unit in her watch sees her (a group
-- that stood still or lost her: none comes for the turrets to kill; worms or a nest's reach are no
-- reason to circle) or the flight escaped. Off it, held by units next to her: "break"
-- (combat_breakout.move: she steps out of their ring). nil elsewhere, or with units on her at it (her
-- turn decides the fight there).
function M.at_haven(cid, e, rec, flight, group, stand_tiles, bound)
  local refuge = flight.refuge
  if not refuge or u.distance(e.position, refuge) > stand_tiles then
    return breakout.move(cid, e, rec, flight, group)
  end
  if #group.units > 0 and not (flight.unarmed or flight_way.escapes(e, group)) then
    return nil
  end
  if not still.sees_her(group) or flight_way.escaped(e, flight, group) then
    return "land"
  end
  rec.refuge_since = rec.refuge_since or game.tick -- (the fight's first circle: B2, the total counts)
  if game.tick - rec.refuge_since > bound then
    local what = string.format("#%d circled her refuge at (%.1f,%.1f)", cid, refuge.x, refuge.y)
    bounded_hold.fault("combat", what, game.tick - rec.refuge_since, bound, "she fights there")
    return "fight"
  end
  walks.drop(cid, flight.queue)
  rec.step = dodge.round_refuge(cid, e, refuge)
  rec.deadline = math.max(rec.deadline, game.tick + threat.LOOK_TICKS)
  flight.check, flight.still = nil, nil
  return "circle"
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
    local what = string.format("#%d circled units on arcs at (%.1f,%.1f)", cid, e.position.x, e.position.y)
    local after = "she disengages out of their sight"
    bounded_hold.fault("combat", what, game.tick - rec.arcs_since, bound, after)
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
-- faster than her that see her (round those that do not, a nest's at home, she would never come away)
-- and that she outlives, no refuge of ours in reach, the arcs' bound not spent
-- (arcs_spent; else she disengages) -- a run
-- off them cannot succeed and a far goal only adds their bites; her walk stopped, her step
-- circles the nearest unit out of its reach (`circling`: combat_engage_rule's) while she shoots,
-- until they are gone.
function M.arcs(cid, e, rec, flight, group, circling, bound)
  if flight.refuge or flight.unarmed or not still.sees_her(group) or not flight_way.faster(e, group) then
    return false
  end
  if arcs_spent(cid, e, rec, group, bound) then
    return false
  end
  walks.drop(cid, flight.queue)
  -- (no walk of hers: flee_on asks the flight again at every look, her progress measured afresh)
  flight.queue, flight.check, flight.still = false, nil, nil
  rec.step = circling(cid, e, group)
  rec.deadline = math.max(rec.deadline, game.tick + threat.LOOK_TICKS)
  return true
end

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

function M.flight_of(e, group, why, turn, bounds)
  return {
    from = { x = e.position.x, y = e.position.y },
    threat = threat.units_fled(group, why), -- (whose units: nest_gather.unsafe)
    source = threat.fled_from(group),
    started = game.tick,
    limit = bounds.limit,
    distance = math.min(group.pursue_distance or 0, bounds.limit),
    ticks = group.pursue_ticks or 0,
    health = bounds.health, -- (her bites since the fight's first flight: doomed)
    why = why,
    turn = turn,
    failed = bounds.failed,
  }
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
  if not held or game.tick - held.since <= bound then
    return
  end
  local what = string.format("#%d held in a fight at (%.1f,%.1f)", cid, e.position.x, e.position.y)
  bounded_hold.fault_once(held, "combat", what, game.tick - held.since, bound, "the fight goes on")
end

function M.books(cid, e, rec, bound)
  M.hold_bound(cid, e, rec, bound)
  if (not rec or rec.state == "clear") and not flight_way.in_danger(e, e.position) then
    trail.note(cid, e)
  end
end

return M

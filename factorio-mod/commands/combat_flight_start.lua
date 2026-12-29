-- How a flight of a companion begins and how its legs are walked (factorio-ai docs/combat.md 3.7; P28: she
-- flees from large numbers of enemies) -- for commands/combat_loop.lua, which decides that she flees and what
-- the flight does at each look.
--
-- Why: that she flees is the loop's one decision; what is booked with a flight and where its walk leads is
-- the same for each of them.
-- What:
-- - begin(cid, e, group, why, turn, kept): a new flight from `group`: its record entered (bounds, deadline),
--   the units' place a danger for a while; the record and its flight. `turn`, `kept`: combat_loop's flee;
-- - leg(cid, e, flight, target): her walk to `target` as the flight's leg;
-- - take_refuge(cid, e, rec, flight, group): the flight's refuge chosen, or kept, and the companions who can
--   help her called.
local allies = require("commands.combat_allies")
local book = require("commands.combat_record")
local check = require("commands.combat_flight_check")
local combat_log = require("commands.combat_log")
local flight_way = require("commands.combat_flight")
local guards = require("commands.combat_guards")
local nest_clear = require("commands.nest_clear")
local recall = require("commands.home_recall")
local roam_book = require("commands.roam_book")
local seen_map = require("commands.seen_map")
local stranded = require("commands.combat_stranded")
local u = require("commands.init")
local walks = require("commands.walk")

local M = {}

-- A new flight from `group`: its record entered (bounds, deadline).
function M.begin(cid, e, group, why, turn, kept)
  local was = book.all()[cid]
  if not (was and was.state == "flee") then -- (a renewal is the same flight: told once)
    nest_clear.fled(cid, storage.companions[cid], "fled: " .. why, group)
    -- (its place a danger for a while: task_pool, flights, ways -- a camp only by its knots' judge,
    -- combat_still.threat)
    roam_book.note(e.surface.index, group, false, e.position)
    stranded.fled(cid, e, group) -- (her stranded way home met them: planned again, off them)
  end
  local since = check.fight_health(was, e)
  local limit = flight_way.reach(e, group)
  local deadline = game.tick + flight_way.flight_ticks(e, limit, group)
  local rec = book.enter(cid, e, "flee", deadline, combat_log.about(group.units and group or nil), why)
  -- (each flight is bounded from where it begins, never from an earlier flight of the fight)
  rec.anchor = { x = e.position.x, y = e.position.y }
  rec.flight = check.flight_of(e, group, why, turn, { limit = limit, health = since, failed = rec.failed })
  if kept then -- (a renewed flight keeps its last goal while that stays safe: leg_goal)
    rec.flight.goal, rec.flight.goal_cost = kept.goal, kept.cost
  end
  rec.flight.homeward = stranded.stands(cid) or recall.stands(cid) -- (her flight leads towards home)
  return rec, rec.flight
end

-- Her walk to `target` as the flight's leg (moving at once), cut at the seen map's edge (unseen
-- may hold a nest); her step dropped (combat_renew: a step steers her over any walk), her gun silent as she
-- begins to run (combat_engage_rule.shoot).
function M.leg(cid, e, flight, target)
  local rec = book.all()[cid]
  rec.step = nil
  target = seen_map.seen_end(e.surface.index, e.position, target)
  local walk = { target = target, giveup_enabled = true, moves_at_once = true, no_clearing = true,
    flees = flight.source }
  flight.queue = walks.set(cid, walk, "combat flight")
  if check.runs(cid, e, rec) then
    rec.target = nil
  end
end

-- Her flight's refuge chosen, or kept on her way to it (combat_flight.refuge_of) -- one beyond the flight's
-- reach gives it the time to run there --, and the companions who can help her called.
function M.take_refuge(cid, e, rec, flight, group)
  local last, backed = flight.refuge, nest_clear.backed(cid)
  local refuge = check.reachable(e, flight_way.refuge_of(cid, e, rec, flight, group, backed, guards.may_arm))
  flight.refuge = refuge -- (none past the seen map's edge: her goal instead)
  if refuge and refuge ~= last then
    local ends = game.tick + flight_way.flight_ticks(e, u.distance(e.position, refuge), group)
    rec.deadline = math.max(rec.deadline, ends)
  end
  allies.meet(cid, e, group, flight)
  flight.mate = allies.mate(cid)
end

return M

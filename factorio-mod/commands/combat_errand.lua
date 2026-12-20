-- A companion's errands in her combat loop (factorio-ai docs/combat.md 3.5, 3.6;
-- commands/combat_loop.lua), while no threat is on her and she is out of any fight but her
-- errand's: a guard's defence of the base first (commands/combat_defend.lua: she walks to the
-- attack hitting it; its units in her sight are the engage rule's) unless the group's clearing
-- holds her, then the group's nest clearing, every member's (commands/nest_clear.lua: her next
-- move -- walk to the gather point or her stand, shoot a structure, stand, flee, or a step in
-- turns in a worm's range: commands/nest_worm_fight.lua).
--   run(cid, c, e, rec, nums, loop) -- whether she has one (done with none: the loop's record
--                                      left); `loop`: the loop's enter, leave, flee, stop_walk
--                                      and guards (combat_loop.errand_loop)
-- An errand's walk is a walking queue (rec.walk), set again only once its goal moved farther than
-- her walk's arrival (u.ARRIVE: a nearer move ends the walk at the same place).
local u = require("commands.init")
local combat_log = require("commands.combat_log")
local nest_clear = require("commands.nest_clear")
local defend = require("commands.combat_defend")
local flight_way = require("commands.combat_flight")

local M = {}

-- Her walk to `goal` as the errand's (module header).
local function walk_to(cid, rec, goal)
  local queues = storage.walking_queues or {}
  storage.walking_queues = queues
  local walk = rec.walk
  if walk and queues[cid] == walk and u.distance(walk.target, goal) < u.ARRIVE then
    return
  end
  rec.walk = { target = { x = goal.x, y = goal.y }, giveup_enabled = true }
  queues[cid] = rec.walk
end

-- The base's defence: she walks to the attack hitting it (combat_defend.goal) by a way a flight
-- may take (combat_flight.way_clear: known ground off every seen nest); its units in her sight are
-- the engage rule's. Whether she has one.
local function defend_errand(cid, e, nums, loop)
  local wave = defend.goal(cid, e, nums)
  if not wave then
    return false
  end
  if u.distance(e.position, wave) <= wave.spread + u.ARRIVE then
    defend.refuse(cid, wave.id) -- (at its area with no unit in sight: nothing left to answer)
    return false
  end
  if not flight_way.way_clear(e, wave) then
    return false -- (no safe way from here: looked at again as she moves)
  end
  local rec =
    loop.enter(cid, e, "defend", wave.deadline, string.format("attack=%d", wave.id), "the base attacked")
  rec.wave, rec.target, rec.step, rec.deadline = wave.id, nil, nil, wave.deadline
  walk_to(cid, rec, wave)
  return true
end

-- A nest clearing's next move (nest_clear.step). Whether she has one.
local function clear_errand(cid, c, e, nums, loop)
  local move = nest_clear.step(cid, c, nums)
  if not move then
    return false
  end
  if move.flee then
    loop.flee(cid, e, { x = move.flee.x, y = move.flee.y, pursue_distance = 0, pursue_ticks = 0 }, "nest")
    return true
  end
  local target = move.target
  local about = target and combat_log.about(nil, target) or "walk"
  local rec = loop.enter(cid, e, "clear", nest_clear.deadline(cid), about, "ordered")
  rec.target, rec.step = target, move.step
  if move.walk then
    walk_to(cid, rec, move.walk)
  elseif rec.walk then
    loop.stop_walk(cid, e)
    rec.walk = nil
  end
  return true
end

function M.run(cid, c, e, rec, nums, loop)
  if rec and not (rec.state == "defend" or rec.state == "clear") then
    return false
  end
  -- (the defence is a guard's own; a clearing is every member's -- the group's trip first)
  local defends = loop.guards(c) and not nest_clear.owns(cid) and defend_errand(cid, e, nums, loop)
  if defends or clear_errand(cid, c, e, nums, loop) then
    return true
  end
  if not rec then
    return false
  end
  loop.leave(cid, e, "errand done")
  return true
end

return M

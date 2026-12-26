-- The task pool's "remove" step: picking up one of her own buildings with real mining
-- time (the rule: nothing is mined or moved instantly). She stands within reach of it and
-- mines it with the engine's own mining (commands/clearing.lua step_target: the walk
-- closer, her mining speed, the full-inventory relief); the engine puts the item and a
-- chest's contents into her inventory. A damaged gun turret -- one a clearing or a stand left
-- behind -- is repaired first while she holds a repair pack (commands/nest_backline_repair.lua, the
-- one repair of every pick-up; P28: before they are picked up). The step's active state is
-- "removing"; this module polls it.
local u = require("commands.init")
local clearing = require("commands.clearing")
local job_release = require("commands.job_release")
local repair = require("commands.nest_backline_repair")
local tools = require("commands.combat_tools")
local step_cause = require("commands.step_cause")

local M = {}

-- the longest one pick-up lasts in all (clearing's own bound of one target)
M.DEADLINE_TICKS = clearing.TARGET_TICKS

-- Start the pick-up of `target` in the active step.
function M.begin(_c, active, target)
  active.state = "removing"
  active.remove_target = target
  active.remove_st = {}
  active.remove_repair = {}
  active.remove_deadline = game.tick + M.DEADLINE_TICKS
end

-- Whether she repairs the damaged turret `target` this cycle, in her reach; not when none is due, or
-- when she still has to come nearer: her mining's own walk brings her into it.
local function repairs(cid, c, active, target)
  if target.name ~= tools.TURRET then
    return false
  end
  local move = repair.move(active.remove_repair, cid, c.entity, target)
  return move ~= nil and move.stand == true
end

-- One cycle of the pick-up.
-- @return boolean true while it goes on; else false, ok (boolean), err (string or nil) and a failure's
--   cause (step_cause.lua; nil: none known)
function M.tick(cid, c, active)
  local target = active.remove_target
  local over = game.tick >= active.remove_deadline
  if
    target
    and target.valid
    and not over
    and (repairs(cid, c, active, target) or clearing.step_target(cid, c, active.remove_st, target) == "busy")
  then
    return true
  end
  job_release.release(cid, c.entity, "step")
  local ok = not (target and target.valid)
  local st = active.remove_st
  active.remove_target, active.remove_st, active.remove_deadline = nil, nil, nil
  active.remove_repair = nil
  if ok then
    return false, true, nil
  end
  -- (still standing: her inventory could not take it, or she never got to it / it did not
  -- come down in time)
  if over or not (st and st.room_failed) and st and next(st.skip or {}) then
    local left = u.distance(c.entity.position, target.position)
    return false, false, "could not reach: not reached or not mined in time",
      step_cause.unreached(target.position, left)
  end
  return false, false, "Cannot remove (inventory full?)", step_cause.no_room(target.name)
end

return M

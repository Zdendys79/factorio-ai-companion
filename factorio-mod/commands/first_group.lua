-- Whether the base has its first whole turret group (factorio-ai P28: the defence first, arming is part of
-- the opening; docs/combat.md 3.9 "Arming in the opening").
--
-- Why: the companions' own magazines and gear are topped up above every build, and while no group stood
-- their plates were the first group's: the group was never made and the next wave met a base with no
-- turret. The iron for arms has one order while no whole group stands: her gun's magazines, then the
-- group turret by turret with its first magazines, then the rest of her keep.
-- What:
-- - stands(e): whether GROUP gun turrets of the base (a fight's own are none: clearing_turrets) hold
--   ammo on the surface of `e`;
-- - goes_first(e): whether an open task of any helper sets a gun turret up (arms_kept.sets_turret) while
--   no whole group stands. No hold: it ends with that task, whose submitter bounds it;
-- - to_load(e): {[unit_number] = true} of the turrets those tasks still load themselves -- no fill of the
--   upkeep's (upkeep_turret), whose larger one would take the next turret's plates.
local arms_kept = require("commands.arms_kept")
local base_map = require("commands.base_map")
local clearing_turrets = require("commands.clearing_turrets")
local task_book = require("commands.task_book")
local tools = require("commands.combat_tools")

local M = {}

M.GROUP = 4 -- the turrets of a group (factorio-ai src/rl/defence_arming.py GROUP)

-- The gun turrets of the force of `e` on its surface.
local function gun_turrets(e)
  local out = {}
  for _, turret in ipairs(base_map.find({ surface = e.surface, force = e.force, type = "ammo-turret" })) do
    if turret.name == arms_kept.TURRET then
      out[#out + 1] = turret
    end
  end
  return out
end

function M.stands(e)
  local fights, count = clearing_turrets.units(), 0
  for _, turret in ipairs(gun_turrets(e)) do
    if not fights[turret.unit_number] and tools.armed(turret) then
      count = count + 1
    end
  end
  return count >= M.GROUP
end

function M.goes_first(e)
  for _, t in task_book.open_of() do
    if arms_kept.sets_turret(t.steps) then
      return not M.stands(e)
    end
  end
  return false
end

-- Whether task `t` has a load of `turret` ahead (a step names the middle of the turret it loads).
local function loads(t, turret)
  for i = t.cursor, #t.steps do
    local step = t.steps[i]
    if step.type == "insert" and step.entity == turret.name and step.x and step.y then
      local at = turret.position
      if math.abs(step.x - at.x) < 1 and math.abs(step.y - at.y) < 1 then
        return true
      end
    end
  end
  return false
end

function M.to_load(e)
  local out = {}
  if not M.goes_first(e) then
    return out
  end
  for _, t in task_book.open_of() do
    if arms_kept.sets_turret(t.steps) then
      for _, turret in ipairs(gun_turrets(e)) do
        out[turret.unit_number] = out[turret.unit_number] or loads(t, turret) or nil
      end
    end
  end
  return out
end

return M

-- Where a task's "fill" goes, judged as her walk to it begins (task_pool_dispatch.lua start_step).
--
-- Why: a chest that is removed is emptied in one task -- a "take_out", then the "fill" of the chest its
-- items go into --, asked for long before she comes to it. A chest that had room then may be full by the
-- time she has the items in hand (a belt fills it, its limit was lowered); they would come back to the
-- chest being removed, the walk made for nothing (factorio-ai P9).
-- What: aim(c, t) -- the task's current step, a "fill" of what the task took out before, turned to the
-- chest that takes its count now (surplus_target.chest_for_taken); any other fill stays as it was asked
-- for. Returns why the step is not to be walked to, and its cause (step_cause.no_chest): no chest has room
-- for any of it -- what she took goes back where it came from, or stays with her until her put-away finds
-- one --; nil: it is. The step's `not_into` names the chests its removal may not fill, each
-- by a role ("store"), a surplus chest's place ("central") or its position ("x,y": map_keys.pos_key);
-- a step without it (a removal that bars none, a save made before) bars none.
local base_map = require("commands.base_map")
local Target = require("commands.surplus_target")
local load_step = require("commands.load_step")
local step_cause = require("commands.step_cause")
local pos_key = require("commands.map_keys").pos_key

local M = {}

local LOADS = { fill = true, insert = true }

-- What the "fill" at the cursor of the task `t` may not go into (module header): the places the task took
-- its item out of ({<pos_key> = true}) and its `not_into`; nil: the task took none of the item out.
local function barred_of(t, fill)
  local places = nil
  for i = 1, t.cursor - 1 do
    local step = t.steps[i]
    if step.type == "take_out" and step.item == fill.item then
      places = places or {}
      places[pos_key(step)] = true
    end
  end
  for _, named in ipairs(places and fill.not_into or {}) do
    places[named] = true
  end
  return places
end

function M.aim(c, t)
  local step = t.steps[t.cursor]
  if step.type ~= "fill" or not (step.x and step.y) then
    return nil
  end
  local barred = barred_of(t, step)
  if not barred or barred[pos_key(step)] then
    return nil
  end
  local meant = base_map.chest_at(c.entity.surface, step)
  local count = tonumber(step.count) or 1
  local chest = Target.chest_for_taken(c, step.item, count, meant, barred)
  if not chest then
    local text = "fill: no chest has room for any of the %d %s she took out (asked for: (%.1f,%.1f))"
    return string.format(text, count, step.item, step.x, step.y), step_cause.no_chest(step.item, count)
  elseif chest == meant then
    return nil
  end
  local text = "[ai-companion] the %s for the chest at (%.1f,%.1f) goes to (%.1f,%.1f): no room there now"
  log(string.format(text, step.item, step.x, step.y, chest.position.x, chest.position.y))
  step.x, step.y, step.entity = chest.position.x, chest.position.y, nil
  return nil
end

-- Why the current step of the task `t`, a load of a machine or a chest ("insert", "fill"), is not walked to,
-- and its cause (step_cause): she has nothing to give it, or no chest has room; nil: it is, a "fill" turned
-- to the chest with room first (aim), and so is every other step.
function M.refused(c, t)
  local step = t.steps[t.cursor]
  if not (LOADS[step.type] and prototypes.item[step.item or ""]) then
    return nil
  end
  local have, why, cause = load_step.to_give(c, t, step)
  if not have then
    return why, cause
  end
  return M.aim(c, t)
end

return M

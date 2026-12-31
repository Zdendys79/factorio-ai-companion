-- Where a task's "fill" goes, judged as her walk to it begins (task_pool_dispatch.lua start_step).
--
-- Why: a chest that is removed is emptied in one task -- a "take_out", then the "fill" of the chest its
-- items go into --, asked for long before she comes to it. A chest that had room then may be full by the
-- time she has the items in hand (a belt fills it, its limit was lowered); they would come back to the
-- chest being removed, the walk made for nothing (factorio-ai P9).
-- What: aim(c, t) -- the task's current step, a "fill" of what the task took out before, turned to the
-- chest that takes its count now (surplus_target.chest_for_taken); any other fill, and one no chest has
-- room for, stays as it was asked for. The step's `not_into` names the chests its removal may not fill, each
-- by a role ("store"), a surplus chest's place ("central") or its position ("x,y": map_keys.pos_key);
-- a step without it (a removal that bars none, a save made before) bars none.
local base_map = require("commands.base_map")
local Target = require("commands.surplus_target")
local pos_key = require("commands.map_keys").pos_key

local M = {}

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
    return
  end
  local barred = barred_of(t, step)
  if not barred or barred[pos_key(step)] then
    return
  end
  local meant = base_map.chest_at(c.entity.surface, step)
  local count = tonumber(step.count) or 1
  local chest = Target.chest_for_taken(c, step.item, count, meant, barred)
  if not chest or chest == meant then
    return
  end
  local text = "[ai-companion] the %s for the chest at (%.1f,%.1f) goes to (%.1f,%.1f): no room there now"
  log(string.format(text, step.item, step.x, step.y, chest.position.x, chest.position.y))
  step.x, step.y, step.entity = chest.position.x, chest.position.y, nil
end

return M

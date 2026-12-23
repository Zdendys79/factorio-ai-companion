-- The task pool's "splitter_set" step -- the output side and the filter of a STANDING splitter set
-- (factorio-ai game principle P20: splitters only split; the filter splitter stays, parting one
-- item from a mixed belt; a splitter being placed gets its settings from its build instead).
-- Why a step: set by a command of its own after a walk, she had been sent on in between.
--
-- {type="splitter_set", x=, y=, output="left"|"right", filter=ITEM}: the nearest splitter within 1
-- tile of (x, y). It must be of her force, have no settings a build set on purpose
-- (splitter_settings.set_on_purpose: a sorter's filter, a priority -- never fought) and no player
-- as its last user. Its input priority is left as it is. Result {entity, output, filter}.
local targeting = require("commands.task_pool_targeting")
local entity_at = require("commands.entity_at")
local nearest = require("commands.nearest")
local splitter_settings = require("commands.splitter_settings")

local M = {}

-- Why `splitter` is not hers to change, or nil. The texts are read by factorio-ai's
-- base_faults_ops.NOT_OURS.
local function not_ours(c, splitter)
  if splitter.force ~= c.entity.force then
    return "Not her force"
  end
  if splitter_settings.set_on_purpose(splitter) then
    return "set on purpose by its build"
  end
  if entity_at.player_built(splitter) then
    return "placed by a player"
  end
  return nil
end

-- @return boolean ok, string|nil err, table|nil result
function M.run(c, t, step)
  local pos = targeting.step_target_pos(t, step)
  if not pos or step.filter == nil then
    return false, "splitter_set: x, y and a filter are needed"
  end
  local around = { type = "splitter", position = pos, radius = 1 }
  local splitter = nearest.closest_in(c.entity.surface.find_entities_filtered(around), pos)
  if not splitter then
    return false, "Not found: no splitter at the target"
  end
  local settings = { output = step.output, filter = step.filter }
  local err = splitter_settings.problem(splitter.name, settings)
    or not_ours(c, splitter)
    or splitter_settings.set(splitter, settings)
  if err then
    return false, err
  end
  return true, nil, { entity = splitter.name, output = step.output, filter = step.filter }
end

return M

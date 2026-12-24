-- The task pool's "place" step (task_pool.lua acting state): the build of its piece started
-- exactly where its plan puts it (factorio-ai P7: Python decides the place) -- polled to its end
-- in the "building" state.
local u = require("commands.init")
local targeting = require("commands.task_pool_targeting")
local queues = require("commands.queues")
local escape = require("commands.escape")
local rail_parts = require("commands.rail_parts")
local lane_check = require("commands.lane_check")
local common = require("commands.task_pool_tick_common")
local ArmsKept = require("commands.arms_kept")
local step_cause = require("commands.step_cause")

local M = {}

-- The engine direction of the step: its step.dir16 (a rail's 16 directions), else its step.dir
-- (simple 0-3) translated, north without one; nil for one out of range.
local function place_direction(step)
  if step.dir16 ~= nil then
    return rail_parts.valid_index(step.dir16) and rail_parts.direction(step.dir16) or nil
  end
  return step.dir == nil and 0 or u.dir_map[step.dir]
end

-- The place step acted on: its build started, or the step failed with the reason it cannot be.
-- Returns true when the step's tick ends here (it failed).
function M.run(cid, c, active, t, step)
  local pos = targeting.step_target_pos(t, step)
  if not pos then
    common.fail_step(cid, active, "place: no target position resolved")
    return true
  end
  local place_dir = place_direction(step)
  if not place_dir then
    common.fail_step(cid, active, "place: no such direction (dir 0-3, dir16 0-15)")
    return true
  end
  -- (a belt piece's planned lanes against the belts ahead of it now: lane_check.lua)
  local dir = math.floor(place_dir / 4) % 4
  local piece = { entity = step.entity, x = pos.x, y = pos.y, dir = dir, ug = step.ug, lanes = step.lanes }
  local lane = lane_check.first(c.entity.surface, { piece })
  if lane then
    step.lane_refusal = lane
    common.fail_step(cid, active, lane_check.reason(lane))
    return true
  end
  -- (her own arms are placed by no build: arms_kept.givable -- the piece waits for its own item)
  local item, count = rail_parts.item_of(step.entity)
  local held = c.entity.get_main_inventory().get_item_count(item)
  if held >= count and ArmsKept.givable(c, item, held, t.steps) < count then
    local why = "place: no " .. item .. " to give but her own arms"
    common.fail_step(cid, active, why, step_cause.short(item, count))
    return true
  end
  -- (the whole plan's bounds: a piece must not close her in them -- escape.lua, rule 93)
  t.escape_bounds = t.escape_bounds or escape.bounds(t.steps)
  local r = queues.start_build(
    cid,
    step.entity,
    pos,
    place_dir,
    step.mirror,
    step.filter,
    step.ug,
    step.chest,
    t.escape_bounds,
    step.splitter
  )
  if r.error then
    common.fail_step(cid, active, r.error, r.cause)
    return true
  end
  active.state = "building"
  return false
end

return M

-- The task pool's "place" step (task_pool.lua acting state): the build of its piece started
-- exactly where its plan puts it (factorio-ai P7: Python decides the place) -- polled to its end
-- in the "building" state. What goes into it at once, a gun turret's magazines (the step's `loads`:
-- build_plan.lua), is in her hand before it is set down, and put in as it stands (load); shot in a
-- fight since it was gathered, it is gathered anew (gather_anew).
local u = require("commands.init")
local activity = require("commands.activity")
local targeting = require("commands.task_pool_targeting")
local queues = require("commands.queues")
local escape = require("commands.escape")
local rail_parts = require("commands.rail_parts")
local lane_check = require("commands.lane_check")
local common = require("commands.task_pool_tick_common")
local ArmsKept = require("commands.arms_kept")
local Free = require("commands.free_stock")
local step_cause = require("commands.step_cause")
local steps = require("commands.task_pool_steps")

local M = {}

-- a step's loads are gathered anew this many times at most, then the step fails
local GATHERS_ANEW = 3

-- The engine direction of the step: its step.dir16 (a rail's 16 directions), else its step.dir
-- (simple 0-3) translated, north without one; nil for one out of range.
local function place_direction(step)
  if step.dir16 ~= nil then
    return rail_parts.valid_index(step.dir16) and rail_parts.direction(step.dir16) or nil
  end
  return step.dir == nil and 0 or u.dir_map[step.dir]
end

-- Why: a fight that holds the task takes the magazines gathered for the turret, and a failed step sends the
-- whole build back to the queue, its side open. What: task `t` put back to its gather of `item`, among the
-- gathers right before its step now -- nothing placed is done again; whether it was.
local function gather_anew(cid, active, t, step, item)
  local at = t.cursor - 1
  while at >= 1 and t.steps[at].type == "ensure_item" and t.steps[at].item ~= item do
    at = at - 1
  end
  local gather = t.steps[at]
  if not gather or gather.type ~= "ensure_item" or (step.gathered_anew or 0) >= GATHERS_ANEW then
    return false
  end
  step.gathered_anew = (step.gathered_anew or 0) + 1
  t.cursor = at
  active.step_start_tick, active.step_start_walked = game.tick, activity.walked(cid)
  local told = "[ai-companion] [WHY] #%d gathers %s for task %d anew: none is left to load the %s with"
  log(string.format(told, cid, item, active.task_id, step.entity))
  return true
end

-- What of the step's `loads` she has none to give of, in words with its cause (step_cause.lua) and
-- the item, or nil.
local function load_lacked(c, t, step)
  for _, load in ipairs(step.loads or {}) do
    local held = c.entity.get_main_inventory().get_item_count(load.item)
    if Free.givable(t, c, load.item, held) <= 0 then
      local why = string.format("place: no %s to load the %s with", load.item, step.entity)
      return why, step_cause.short(load.item, load.count), load.item
    end
  end
  return nil
end

-- The step's `loads` put into its piece, which stands at `position` now; one that did not go in is told as a
-- failed step of the task (task_end_line.lua), whose piece stands.
function M.load(c, t, step, position)
  for _, load in ipairs(step.loads or {}) do
    local fill = { type = "insert", entity = step.entity, item = load.item, count = load.count }
    fill.x, fill.y = position.x, position.y
    local ok, why, cause = steps.run_insert(c, t, fill)
    if not ok then
      t.step_errors = t.step_errors or {}
      t.step_errors[#t.step_errors + 1] = { step = t.cursor, error = why, cause = cause }
    end
  end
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
  -- (her own arms are placed by no build: arms_kept.givable -- the piece waits for its own item; what is
  -- reserved for the task was no arm of hers as it was, whatever a clearing asks of her since)
  local item, count = rail_parts.item_of(step.entity)
  local held = c.entity.get_main_inventory().get_item_count(item)
  local own = Free.own_of(t, item)
  if held >= count and own < count and ArmsKept.givable(c, item, held, t.steps) < count then
    local why = "place: no " .. item .. " to give but her own arms"
    common.fail_step(cid, active, why, step_cause.short(item, count))
    return true
  end
  local lacked, cause, item_lacked = load_lacked(c, t, step)
  if lacked and gather_anew(cid, active, t, step, item_lacked) then
    return true
  elseif lacked then
    common.fail_step(cid, active, lacked, cause)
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
    step.splitter,
    step.restores
  )
  if r.error then
    common.fail_step(cid, active, r.error, r.cause)
    return true
  end
  active.state = "building"
  return false
end

return M

-- The task pool's diagnostic (task_pool.lua get_diag): why a companion's pool work might be
-- stuck, in one read-only reply.
local queues = require("commands.queues")
local dispatch = require("commands.task_pool_dispatch")

local M = {}

-- the active step's state and deadlines
local function active_part(active)
  if not active then
    return nil
  end
  local t = storage.tasks[active.task_id]
  return {
    task_id = active.task_id,
    state = active.state,
    approach_deadline = active.approach_deadline,
    ticks_until_deadline = active.approach_deadline and (active.approach_deadline - game.tick) or nil,
    candidate_retry_deadline = active.candidate_retry_deadline,
    candidates_cleared = active.candidates_cleared,
    ensuring_kind = active.ensuring_kind,
    fetch_deadline = active.fetch_deadline,
    craft_queue_until = active.craft_queue_until,
    fetch_target = t and t.ctx and t.ctx.fetch or nil,
  }
end

-- whether companion `cid` has an entry in the queue book `name` of storage
local function has_entry(name, cid)
  return (storage[name] and storage[name][cid]) and true or false
end

-- which of the busy_* entries actually hold the pool (busy_elsewhere / holds_pool:
-- running, or a gather / build ended within its read window) -- busy_* alone is
-- true for any entry, also a long-finished one
local function holds_part(cid)
  return {
    gather = dispatch.holds_pool(storage.gather_queues and storage.gather_queues[cid], true),
    fuel = dispatch.holds_pool(storage.fuel_queues and storage.fuel_queues[cid], false),
    build = dispatch.holds_pool(storage.build_queues and storage.build_queues[cid], true),
    belt = dispatch.holds_pool(storage.belt_queues and storage.belt_queues[cid], false),
    -- the controller's walk just ended (controller_walk_held)
    controller_walk = dispatch.controller_walk_held(cid),
  }
end

-- the build queue's own state (where a place step stands: approaching, clearing,
-- building, stepping_away, escaping -- and its bounded counters)
local function build_part(bq)
  return {
    state = bq.state,
    entity = bq.entity,
    position = bq.position,
    step_away_count = bq.self_collision_step_away_count,
    escape_moves = bq.escape_moves,
    reapproach_count = bq.reapproach_count,
    step_away_target = bq.step_away_target,
    approach = bq.approach,
    approach_deadline = bq.approach_deadline,
    step_away_deadline = bq.step_away_deadline,
    collision_retry_deadline = bq.collision_retry_deadline,
    collision_clear_until = bq.collision_clear_until,
    clearing = bq.clear ~= nil,
    failed = bq.failed,
  }
end

-- the active step's task: its status, cursor, needs and current step type (nil: none)
local function task_part(active)
  local t = active and active.task_id and storage.tasks[active.task_id]
  if not t then
    return nil
  end
  return {
    status = t.status,
    cursor = t.cursor,
    total_steps = #t.steps,
    needs = t.needs,
    step_type = t.steps[t.cursor] and t.steps[t.cursor].type,
  }
end

-- Last few entries of the errors ring buffer (task #46): surfaces recent silent
-- pcall failures (u.error_response/u.log_error, storage.errors, capped 50 total)
-- right alongside the queue/task state that was active when they happened, instead
-- of needing a separate /fac_get_errors call and manually correlating timestamps.
-- Capped at 5 here (not all 50) to keep this diagnostic response focused on what's
-- actionable RIGHT NOW rather than dumping the whole history every time.
local function recent_errors()
  local errs = storage.errors or {}
  local recent = {}
  for i = math.max(1, #errs - 4), #errs do
    recent[#recent + 1] = errs[i]
  end
  return recent
end

-- Diagnostic (2026-07-09, task pool investigation): dumps everything relevant to WHY a
-- companion's task-pool work might be stuck -- active_step state/deadline, the task's
-- own status/cursor/needs, walking_queues entry, and the busy_elsewhere flags -- in one
-- call, so a live stall can be root-caused without guessing from static code reading.
-- Read-only, no side effects.
function M.get_diag(cid)
  local active = storage.active_step and storage.active_step[cid]
  local walk = storage.walking_queues and storage.walking_queues[cid]
  local out = {
    active_step = active_part(active),
    walk_preempts = storage.walk_preempts and storage.walk_preempts[cid] or 0,
    walking_queue = walk and { target = walk.target } or nil,
    busy_gather = has_entry("gather_queues", cid),
    busy_fuel = has_entry("fuel_queues", cid),
    busy_build = has_entry("build_queues", cid),
    busy_belt = has_entry("belt_queues", cid),
    -- 3 queue types added 2026-07-09 (task #46, "faster error diagnosis"): get_diag
    -- otherwise silently omitted these 3 of the 7 async queue types that
    -- companion_queue_status (init.lua) already knows about, so a companion stuck
    -- specifically on a harvest/craft/combat queue looked indistinguishable from
    -- "not busy at all" through this diagnostic.
    busy_harvest = has_entry("harvest_queues", cid),
    busy_craft = has_entry("craft_queues", cid),
    busy_combat = has_entry("combat_queues", cid),
    holds_pool = holds_part(cid),
  }
  local bq = storage.build_queues and storage.build_queues[cid]
  if bq then
    out.build = build_part(bq)
  end
  out.task = task_part(active)
  -- Merge in gather's own richer engine-level diagnostics (state/selected/
  -- mining_state_mining/entity_pos, added 2026-07-09 for the #41 stall investigation)
  -- so a stuck-on-gather companion doesn't need a SEPARATE /fac_gather_status round
  -- trip on top of this call (task #46). peek=true (2026-07-11): this function is
  -- explicitly documented as read-only/no-side-effects -- must NOT consume+clear a
  -- gather queue's terminal "done" state (see get_gather_status's own "peek" comment
  -- for why that would silently discard the final gathered count).
  if out.busy_gather then
    out.gather = queues.get_gather_status(cid, true)
  end
  out.recent_errors = recent_errors()
  return out
end

return M

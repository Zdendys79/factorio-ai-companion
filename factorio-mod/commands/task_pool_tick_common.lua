-- The one end and the one teardown of a task pool step (task_pool*.lua).
--
-- Why: every state of a step ends the same way, and whoever drops a step halfway -- a cancel,
-- a task ended through the ledger, a fight's hold, an ensure step past its bound -- must stop
-- the same things it left running.
-- What:
--   fail_step   -- the step failed: the task's own failure handling, the active step released
--   finish_step -- the step is done: the cursor on, the task completed after its last step
--   drop_step   -- the step given up halfway: her mining, its own walk, the hand gather or the
--                  build it started stop
--   release     -- what the step has her hands and feet do stops, the step itself goes on
--   end_gather  -- her hand gather ended: its mining, its own walk
local ledger = require("commands.task_pool_ledger")
local clearing = require("commands.clearing")
local queues = require("commands.queues")
local rail_parts = require("commands.rail_parts")
local walks = require("commands.walk")

local M = {}

-- The step of `active` failed with `why`: the task's own failure handling (ledger.step_failed),
-- the companion's active step released.
function M.fail_step(cid, active, why)
  ledger.step_failed(active.task_id, why, active.step_start_tick, active.step_start_walked)
  storage.active_step[cid] = nil
end

-- The step of `active` is done: its time recorded (step_ticks, keyed by the pre-increment
-- cursor), what it moved (`result`, nil for a step that moves nothing: a fill's {inserted, item,
-- into}, a take_out's {extracted, item}) reported in the task's step_results, the cursor on, a
-- passed fuel / insert step's need recomputed for the steps ahead, the active step released, the
-- task completed after its last step.
function M.finish_step(cid, active, t, step, result)
  ledger.step_record(t, step, active.step_start_tick, active.step_start_walked)
  if result then
    result.step = t.cursor
    t.step_results = t.step_results or {}
    t.step_results[#t.step_results + 1] = result
  end
  t.cursor = t.cursor + 1
  ledger.step_passed(t, step)
  storage.active_step[cid] = nil
  if t.cursor > #t.steps then
    ledger.complete_task(active.task_id)
  end
end

-- Whether the step of `active` has her mining (a build's clearing, a pick-up, a chop): dropped,
-- it must stop.
local function holds_mining(active)
  return active.state == "building"
    or active.state == "removing"
    or (active.state == "ensuring" and active.ensuring_kind == "chop")
end

-- What a job of hers left running stops: her mining and the walk set as `by` (a clearing's of the job
-- too); `c` is nil when she is gone.
local function end_job(cid, c, by)
  if c then
    clearing.release(cid, c, by)
  else
    walks.stop_of(cid, by)
  end
end

-- The setter's name of the step's own walk (commands/walk.lua), by its state; nil: it walks her not
-- itself.
local STATE_WALKS = { walking = "pool step", laying = "pool lay" }
local function own_walk(active)
  if active.state == "ensuring" and active.ensuring_kind == "fetch_walk" then
    return "pool fetch"
  end
  return STATE_WALKS[active.state]
end

-- Her mining and the walk the step of `active` set stop; a walk of another job -- a fight that took
-- her -- goes on.
function M.release(cid, c, active)
  clearing.release(cid, c, own_walk(active))
end

-- Her hand gather ended (an ensuring step's with the step, any with a stop of all she does): the
-- queue done, its mining and its own walk stopped. Ended, not only its walk stopped, so it does not
-- judge its tile unreachable. Not stamped with an end tick: no reader waits for it. `c` is nil when
-- the companion is gone. Returns whether one ran.
function M.end_gather(cid, c)
  local g = storage.gather_queues and storage.gather_queues[cid]
  if not g or g.state == "done" then
    return false
  end
  g.state = "done"
  end_job(cid, c, "gather approach")
  return true
end

-- the names a build sets its walks by (queues_build.lua, queues_build_spots.lua)
local BUILD_WALKS = { "build approach", "build step-away" }

-- The build a place step of task `t` started, ended: nothing is placed after it, and a piece it
-- had already placed is recorded as the task's (t.placed: what to pick up again).
local function end_step_build(cid, c, t)
  local st = queues.get_build_status(cid)
  if t and st.placed and st.position then
    local step = t.steps[t.cursor]
    local rec = rail_parts.record(step and step.entity, st.position, st.direction)
    rec.adopted = st.adopted or nil -- (it stood before: a pick-up leaves it)
    t.placed = t.placed or {}
    t.placed[#t.placed + 1] = rec
  end
  storage.build_queues[cid] = nil
  for _, by in ipairs(BUILD_WALKS) do
    walks.stop_of(cid, by, c and c.entity)
  end
end

-- The active step dropped halfway: what it left running stops and the active step is released.
-- `c` is nil when the companion is gone (only her queues are left to end), `t` when its task is.
-- A craft queue a step started ends by itself.
function M.drop_step(cid, c, active, t)
  if holds_mining(active) or own_walk(active) then
    end_job(cid, c, own_walk(active))
  end
  if active.state == "ensuring" and active.ensuring_kind == "gather" then
    M.end_gather(cid, c)
  end
  if active.state == "building" then
    end_step_build(cid, c, t)
  end
  storage.active_step[cid] = nil
end

return M

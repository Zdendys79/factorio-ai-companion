-- The one end and the one teardown of a task pool step (task_pool*.lua).
--
-- Why: every state of a step ends the same way, and whoever ends a step before it is done -- its
-- failure, a cancel, a task ended through the ledger, a fight's hold, a better step, an ensure step
-- past its bound -- must stop the same things it left running: a walk of its own nobody stops holds
-- her from every other work.
-- What (no other module empties storage.active_step):
--   fail_step   -- the step failed: dropped, then the task's own failure handling
--   finish_step -- the step is done: the cursor on, the task completed after its last step
--   drop_step   -- the step given up halfway: her mining, its own walk, the hand gather or the
--                  build it started stop
--   release     -- what the step has her hands and feet do stops, the step itself goes on
--   end_gather  -- her hand gather ended: its mining, its own walk
local activity = require("commands.activity")
local ledger = require("commands.task_pool_ledger")
local job_release = require("commands.job_release")
local queues = require("commands.queues")
local u = require("commands.init")

local M = {}

-- The step of `active` is done: its time recorded (step_ticks, keyed by the pre-increment
-- cursor), what it moved (`result`, nil for a step that moves nothing: a fill's {inserted, item,
-- into}, a take_out's {extracted, item}) reported in the task's step_results, the cursor on, a
-- passed fuel / insert step's need recomputed and what a take_out brought booked for the steps
-- ahead, the active step released, the task completed after its last step.
function M.finish_step(cid, active, t, step, result)
  ledger.step_record(t, step, active.step_start_tick, active.step_start_walked)
  if result then
    result.step = t.cursor
    t.step_results = t.step_results or {}
    t.step_results[#t.step_results + 1] = result
  end
  t.cursor = t.cursor + 1
  ledger.step_passed(t, step, result)
  storage.active_step[cid] = nil
  if t.cursor > #t.steps then
    ledger.complete_task(active.task_id)
  end
end

-- Her mining and the walks of her step stop, whatever its state; a walk of another job -- a fight that
-- took her -- goes on. `c` is nil when she is gone.
function M.release(cid, c)
  job_release.release(cid, c and c.entity, "step")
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
  job_release.release(cid, c and c.entity, "gather")
  return true
end

-- The build a place step of task `t` started, ended: nothing is placed after it, and a piece it
-- had already placed is recorded as the task's (t.placed: what to pick up again).
local function end_step_build(cid, c, t)
  local st = queues.get_build_status(cid)
  local step = t and t.steps[t.cursor]
  if step and st.placed then
    local piece = { name = step.entity, position = st.position, direction = st.direction }
    ledger.record_piece(t, piece, st.adopted)
  end
  storage.build_queues[cid] = nil
  job_release.release(cid, c and c.entity, "build")
end

-- The active step dropped halfway: what it left running stops and the active step is released.
-- `c` is nil when the companion is gone (only her queues are left to end), `t` when its task is.
-- A craft queue a step started ends by itself. `why`: what ended it, in a word, for the count of the walks
-- that led nowhere (activity.cut_short).
function M.drop_step(cid, c, active, t, why)
  -- (dropped before by who fails it now: counted once)
  local standing = storage.active_step[cid] == active
  if standing and active.state == "walking" then
    activity.cut_short(cid, why, active.step_start_tick, active.step_start_walked)
  elseif standing and active.state == "ensuring" and active.ensuring_kind == activity.SITE_WALK then
    activity.cut_short(cid, why, active.site_start_tick, active.site_start_walked)
  end
  M.release(cid, c)
  if active.state == "ensuring" and active.ensuring_kind == "gather" then
    M.end_gather(cid, c)
  end
  if active.state == "building" then
    end_step_build(cid, c, t)
  end
  storage.active_step[cid] = nil
end

-- The step of `active` failed with `why`, in words, and its `cause` in fields (step_cause.lua; nil:
-- none known): dropped, then the task's own failure handling (ledger.step_failed).
function M.fail_step(cid, active, why, cause)
  M.drop_step(cid, { entity = u.body(cid) }, active, storage.tasks[active.task_id], "failed")
  ledger.step_failed(active.task_id, why, active.step_start_tick, active.step_start_walked, cause)
end

return M

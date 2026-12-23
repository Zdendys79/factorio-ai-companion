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

-- Whether the step of `active` walks her itself (its own walk, a lay's, a fetch walk).
local function walks_own(active)
  return active.state == "walking"
    or active.state == "laying"
    or (active.state == "ensuring" and active.ensuring_kind == "fetch_walk")
end

-- The hand gather an ensuring step started, ended with the step: the gather queue done
-- and its own walk stopped (queues_gather q.walk: only that walk; a gather saved by an
-- older version keeps no q.walk -- her walk then is its own, the step holding her). Ended, not
-- only its walk stopped, so it does not judge its tile unreachable. Not stamped with an end
-- tick: no reader waits for it.
local function end_step_gather(cid, c)
  local g = storage.gather_queues and storage.gather_queues[cid]
  if not g or g.state == "done" then
    return
  end
  g.state = "done"
  -- (her mining stops with it: a done gather no longer runs the step that stops it)
  if c and c.entity.mining_state.mining then
    c.entity.mining_state = { mining = false }
  end
  local walk = walks.get(cid)
  if walk and (g.walk == nil or walk == g.walk) then
    walks.stop(cid, c and c.entity)
  end
end

-- The build a place step of task `t` started, ended: nothing is placed after it, and a piece it
-- had already placed is recorded as the task's (t.placed: what to pick up again).
local function end_step_build(cid, t)
  local st = queues.get_build_status(cid)
  if t and st.placed and st.position then
    local step = t.steps[t.cursor]
    local rec = rail_parts.record(step and step.entity, st.position, st.direction)
    rec.adopted = st.adopted or nil -- (it stood before: a pick-up leaves it)
    t.placed = t.placed or {}
    t.placed[#t.placed + 1] = rec
  end
  storage.build_queues[cid] = nil
end

-- The active step dropped halfway: what it left running stops and the active step is released.
-- `c` is nil when the companion is gone (only her queues are left to end), `t` when its task is.
-- A craft queue a step started ends by itself.
function M.drop_step(cid, c, active, t)
  if holds_mining(active) or walks_own(active) then
    if c then
      clearing.release(cid, c)
    else
      walks.stop(cid)
    end
  end
  if active.state == "ensuring" and active.ensuring_kind == "gather" then
    end_step_gather(cid, c)
  end
  if active.state == "building" then
    end_step_build(cid, t)
  end
  storage.active_step[cid] = nil
end

return M

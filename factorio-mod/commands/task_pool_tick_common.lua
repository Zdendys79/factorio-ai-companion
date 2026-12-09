-- The task pool's step bookkeeping shared by its tick parts (task_pool_tick*.lua) and its
-- cancel (task_pool.lua): a step failed or finished (the active step released, the cursor
-- moved on, the task completed), and what a dropped step leaves running -- her mining, her
-- own walk, a hand gather it started.
local u = require("commands.init")
local clearing = require("commands.clearing")
local ledger = require("commands.task_pool_ledger")

local M = {}

-- The step of `active` failed with `why`: the task's own failure handling (ledger.step_failed),
-- the companion's active step released.
function M.fail_step(cid, active, why)
  ledger.step_failed(active.task_id, why, active.step_start_tick, active.step_start_walked)
  storage.active_step[cid] = nil
end

-- The step of `active` is done: its time recorded (step_ticks, keyed by the pre-increment
-- cursor), the cursor on, the active step released, the task completed after its last step.
function M.finish_step(cid, active, t, step)
  ledger.step_record(t, step, active.step_start_tick, active.step_start_walked)
  t.cursor = t.cursor + 1
  storage.active_step[cid] = nil
  if t.cursor > #t.steps then
    ledger.complete_task(active.task_id)
  end
end

-- Whether the step of `active` has her mining (a build's or a candidate's clearing, a
-- pick-up, a chop): dropped, it must stop.
function M.holds_mining(active)
  return active.state == "building"
    or (active.state == "acting" and active.cand_clear)
    or active.state == "removing"
    or (active.state == "ensuring" and active.ensuring_kind == "chop")
end

-- Whether the step of `active` walks her itself (its own walk, a lay's, a fetch walk).
function M.walks_own(active)
  return active.state == "walking"
    or active.state == "laying"
    or (active.state == "ensuring" and active.ensuring_kind == "fetch_walk")
end

-- The hand gather an ensuring step started, ended with the step: the gather queue done
-- and its own walk stopped (queues_gather q.walk: only that walk; a gather saved by an
-- older version keeps no q.walk -- her walk then is its own, the step holding her). Not
-- stamped with an end tick: no reader waits for it.
function M.end_step_gather(cid)
  local g = storage.gather_queues and storage.gather_queues[cid]
  if not g or g.state == "done" then
    return
  end
  g.state = "done"
  local c = u.get_companion(cid)
  -- (her mining stops with it: a done gather no longer runs the step that stops it)
  if c and c.entity.mining_state.mining then
    c.entity.mining_state = { mining = false }
  end
  local walk = storage.walking_queues and storage.walking_queues[cid]
  if walk and (g.walk == nil or walk == g.walk) then
    if c then
      clearing.release(cid, c)
    else
      storage.walking_queues[cid] = nil
    end
  end
end

-- The hand gather of an ensuring step of `active`, ended (end_step_gather) -- when it has one.
function M.end_own_gather(cid, active)
  if active.state == "ensuring" and active.ensuring_kind == "gather" then
    M.end_step_gather(cid)
  end
end

return M

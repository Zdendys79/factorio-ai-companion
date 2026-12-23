-- The task pool's book of its tasks (storage.tasks): which are open, and what stays of an ended
-- one.
--
-- Why: the pool runs without a time limit and every task it ever got stays in storage.tasks (its
-- submitter asks how it ended, a later try resumes its pieces: task_resumes.lua). A reader of the
-- open tasks never walks the ended ones, and an ended one does not keep its whole step list.
-- What: open_of(cid) -- the open (active) tasks, the one reading of them; submitted / ended -- told by
-- the ledger alone (task_pool_ledger.lua) at a task's start and end; an ended submitted task
-- (the upkeep's own are removed by their parts) is slimmed KEEP_WHOLE_TICKS after its end to what
-- its status and a resume need; forget_old() removes, at a controller's start on a loaded save, the
-- ended submitted tasks past that time. A younger one stays: the run context kept beside the save
-- may still name it (factorio-ai run_context_file: a swap under way), and its end is asked for.
--
-- storage.open_tasks = {[task_id] = true}; storage.ended_tasks = {first, last, ids = {[n] = task_id}},
-- the ended submitted tasks still whole, in the order they ended. Both are made anew from
-- storage.tasks when missing (a save of an older version).
local priority = require("commands.priority")

local M = {}

-- how long an ended task stays whole: the longest its submitter waits before it tries again
-- (factorio-ai retry_memo.STRIKE_RETRY_TICKS)
M.KEEP_WHOLE_TICKS = 72000

local function is_ended_submitted(t)
  return t.status ~= "active" and t.kind ~= priority.UPKEEP_KIND
end

-- Whether an ended task is past the time its submitter may still need the whole of it.
local function is_old(t)
  return game.tick - (t.done_tick or 0) >= M.KEEP_WHOLE_TICKS
end

local function open_index()
  if not storage.open_tasks then
    local open = {}
    for task_id, t in pairs(storage.tasks or {}) do
      if t.status == "active" then
        open[task_id] = true
      end
    end
    storage.open_tasks = open
  end
  return storage.open_tasks
end

local function ended_queue_from_tasks()
  local ids = {}
  for task_id, t in pairs(storage.tasks) do
    if is_ended_submitted(t) then
      ids[#ids + 1] = task_id
    end
  end
  table.sort(ids)
  return { first = 1, last = #ids, ids = ids }
end

-- An ended task cut to what its status (task_pool_ledger.get_task_status) and a resume
-- (task_resumes.lua: `placed`) read.
local function slim(t)
  if not t.steps then
    return
  end
  local step = t.steps[t.cursor]
  t.last_step = step and { type = step.type, lane_refusal = step.lane_refusal } or nil
  t.total_steps = #t.steps
  t.steps, t.step_ticks, t.ctx, t.step_results = nil, nil, nil, nil
end

local function slim_old(queue)
  while queue.first <= queue.last do
    local t = storage.tasks[queue.ids[queue.first]]
    if t and not is_old(t) then
      return
    end
    if t then
      slim(t)
    end
    queue.ids[queue.first] = nil
    queue.first = queue.first + 1
  end
end

-- The open tasks of companion `cid` (nil: of every companion), as an iterator of (task_id, task).
-- The loop may end the task it is at; it submits none.
function M.open_of(cid)
  local open, task_id = open_index(), nil
  return function()
    task_id = next(open, task_id)
    while task_id do
      local t = storage.tasks[task_id]
      if t and t.status == "active" and (cid == nil or t.cid == cid) then
        return task_id, t
      end
      task_id = next(open, task_id)
    end
    return nil
  end
end

-- Task `task_id` was just put into storage.tasks, active.
function M.submitted(task_id)
  open_index()[task_id] = true
end

-- Task `t` (id `task_id`) just ended: its status and done_tick are set.
function M.ended(task_id, t)
  open_index()[task_id] = nil
  if not is_ended_submitted(t) then
    return
  end
  local queue = storage.ended_tasks
  if queue then
    queue.last = queue.last + 1
    queue.ids[queue.last] = task_id
  else
    queue = ended_queue_from_tasks()
    storage.ended_tasks = queue
  end
  slim_old(queue)
end

-- The ended submitted tasks past KEEP_WHOLE_TICKS removed. For a controller that starts on a loaded
-- save: it resumes no build of the former run, and what its context names ended lately.
function M.forget_old()
  for task_id, t in pairs(storage.tasks or {}) do
    if is_ended_submitted(t) and is_old(t) then
      storage.tasks[task_id] = nil
    end
  end
end

-- The book made anew at its next use: a version of the mod without it may have run this save.
function M.reset()
  storage.open_tasks, storage.ended_tasks = nil, nil
end

return M

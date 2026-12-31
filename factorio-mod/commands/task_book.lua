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
-- A step a wave or a camp holds (commands/wave_guard.lua) holds only its own task: hold(t, look,
-- told) -- held until it starts or is found free (release), looked at again from the tick `look` on
-- (look_due), held (held) meanwhile; the pick leaves it out until its look, and no walk of hers is
-- dropped for it (task_pool_pick). Its turn is told as held by the wave (held_now) only until the
-- tick `told`: a hold not looked at since -- the wave may be over, her chores winning the pick --
-- lets its submitter see whose step holds her and mark its turn due (task_pool_dispatch.turn_holder).
--
-- A task whose waiting step gave her away is parked: park(t, ticks) -- resting that long, left out of
-- the picks (task_pool_pick), and parked until it starts again or what it waits for is there (unpark):
-- meanwhile it waits for its items, not for its turn (task_pool_dispatch.turn_holder).
-- A step that would walk her out of the base while she is called home is passed over
-- (pass_over(task_id, t), told once a step, until it is taken_up): kept with its place, it may
-- go to a partner meanwhile (passed_over: commands/team.lua, task_pool_ledger.movable).
-- turn_waited(t) -- the ticks since its wait for its items was over (unpark), told once: at its step's next
-- look they are the wait for its turn, no time of the step's own (task_pool_ensure_step.count_on).
-- waits(t) -- whether `t` waits for one of these three: she can do no step of it now.
-- waits_since(t) -- since when `t` waits for its turn: it was given, she acted on it last, or what it was
-- parked for came; end_turn(t) -- its turn came: she acts on its step (the mark of its submitter is over:
-- task_pool_pick.mark_turn_due); from the first such step on the task is begun (begun_tick(t): that step's
-- tick, nil before it), and goes on before another of its rank (task_pool_pick.before_equal).
-- storage.open_tasks = {[task_id] = true}; storage.ended_tasks = {first, last, ids = {[n] = task_id}},
-- the ended submitted tasks still whole, in the order they ended. Both are made
-- from storage.tasks at their first use.
local priority = require("commands.priority")
local R = require("commands.reservations")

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

-- (what a held task claims of her stock is free for the tasks below it, and claimed again after:
-- task_pool_claims -- they look at their needs anew)
function M.hold(t, look, told)
  if not t.wave_held then
    R.look_again()
  end
  t.wave_held, t.wave_look, t.wave_told = true, look, told
end

function M.release(t)
  if t.wave_held then
    R.look_again()
  end
  t.wave_held, t.wave_look, t.wave_told = nil, nil, nil
end

function M.look_due(t)
  return not (t.wave_look and game.tick < t.wave_look)
end

function M.held(t)
  return t.wave_held == true
end

function M.held_now(t)
  return M.held(t) and t.wave_told ~= nil and game.tick < t.wave_told
end

function M.park(t, ticks)
  t.parked, t.wait_held_until = true, game.tick + ticks
end

local function end_park(t)
  t.parked, t.wait_held_until = nil, nil
  t.waits_from = game.tick
end

function M.unpark(t)
  if t.parked then
    end_park(t)
    t.turn_from = game.tick
  end
end

function M.turn_waited(t)
  local from = t.turn_from
  t.turn_from = nil
  return from and game.tick - from or 0
end

function M.waits_since(t)
  return t.waits_from or t.created_tick
end

function M.end_turn(t)
  t.turn_due, t.turn_over_chores = nil, nil
  t.waits_from = game.tick
  t.begun_tick = t.begun_tick or game.tick
end

function M.begun_tick(t)
  return t.begun_tick
end

function M.parked(t)
  return t.parked == true
end

function M.pass_over(task_id, t)
  if M.passed_over(t) then
    return
  end
  t.passed_over = t.cursor
  log(string.format("[ai-companion] [combat] #%d passes task %d over: called home first", t.cid, task_id))
end

function M.passed_over(t)
  return t.passed_over ~= nil and t.passed_over == t.cursor
end

-- Whether task `t` waits for something other than her hands: its items, or the end of what keeps her from
-- its step (a wave, a camp, a call home).
function M.waits(t)
  return M.parked(t) or M.held(t) or M.passed_over(t)
end

-- Task `t` taken up, by a step's start or by another helper: neither parked nor passed over any more.
function M.taken_up(t)
  if t.parked then
    end_park(t) -- (it waited for its items till now, not for its turn)
  end
  t.passed_over = nil
end

-- Whether task `t` is left out of the picks for now: parked lately, or its round lets a dry burner go
-- first (upkeep_fetch).
function M.resting(t)
  return t.wait_held_until ~= nil and game.tick < t.wait_held_until
end

return M

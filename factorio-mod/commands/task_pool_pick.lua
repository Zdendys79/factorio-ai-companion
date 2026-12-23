-- The task pool's choice of the next step (task_pool.lua): which ready task's step -- or the
-- controller's queued direct command -- goes next for a companion, and whether a walk or a
-- wait in progress gives way to a better step.
--
-- Picks the single best (task, step) to advance right now: among all ACTIVE, READY
-- tasks whose companion is currently IDLE, the one whose current step has the highest
-- priority raised by nearness (commands/priority.lua: p ^ (1 / (distance + 1)), p the
-- task's base priority by its kind -- build < relocate < dismantle, Zdendys); ties
-- broken by task_id (older task wins -- Zdendys: "stari kroku odpovida cca poradi
-- taskID"). With every task of one kind this is the nearest step, as before.
-- Every task's priority ages (priority.task_aged: times log2 of the ticks since it was
-- given -- Zdendys: every command and task; a put-away of her surplus by its own exponential
-- rule), and the controller's pending direct
-- command competes on the same scale (controller_requests.lua: never refused, queued
-- while a step holds her) -- picked, it is started instead of a step (M.CONTROLLER).
local u = require("commands.init")
local targeting = require("commands.task_pool_targeting")
local priority = require("commands.priority")
local requests = require("commands.controller_requests")
local picklog = require("commands.task_pool_pick_log")
local claims = require("commands.task_pool_claims")
local task_book = require("commands.task_book")

local M = {}

M.CONTROLLER = "controller"

-- While she walks to a step, the choice is re-evaluated every PREEMPT_CHECK_TICKS from
-- where she stands (factorio-ai docs/architecture_roles.md, Zdendys: the queue changes
-- its order dynamically by the priorities): a step whose effective priority beats the
-- walked-to one's by PREEMPT_MARGIN times takes over -- the walk is dropped, the walked-to
-- task keeps its place (its cursor), the next pick starts the better one. A step being
-- acted on is never preempted. (the margin: no flapping between two near equals)
M.PREEMPT_CHECK_TICKS = 60
local PREEMPT_MARGIN = 1.05

local step_target_pos = targeting.step_target_pos
local task_ready = targeting.task_ready

-- A task's current step's effective priority from where she stands.
local function task_eff(t, c)
  -- (an ensure_item step ranks from where the task delivers: targeting.rank_pos)
  local pos = targeting.rank_pos(t)
  local dist = pos and u.distance(c.entity.position, pos) or 0 -- instant steps: distance 0
  local p, age = priority.task_aged(t)
  -- (the distance shrinks with the waiting time: a far task is not starved by near ones for ever)
  return priority.effective_aged(p, dist, age)
end
M.task_eff = task_eff

-- Whether her open task `t` (id `task_id`) can go next. (`exclude`: a task id, or a set of them;
-- a step a wave or a camp holds is left out until its next look: task_book.look_due)
local function ready_for(task_id, t, exclude)
  local left_out = type(exclude) == "table" and exclude[task_id] or task_id == exclude
  return task_ready(t) and t.cursor <= #t.steps and not left_out and task_book.look_due(t)
end

-- Whether `eff` of task `id` beats the best so far (`best_eff` of `best_id`); a tie goes
-- to the older task.
local function beats(eff, id, best_eff, best_id)
  return eff > best_eff or (eff == best_eff and (not best_id or id < best_id))
end

-- The pick log's row of a candidate task (`held`: a waiting step that gave way, distance 0).
local function cand_row(task_id, t, c, eff, held)
  local d = 0
  if not held then
    local pos = targeting.rank_pos(t)
    d = pos and u.distance(c.entity.position, pos) or 0
  end
  return {
    id = task_id,
    kind = t.kind,
    p = t.priority or 0,
    age = select(2, priority.task_aged(t)),
    d = d,
    eff = eff,
    held = held or nil,
  }
end

-- Whether task `t`'s turn is due: its submitter found it waiting for its turn past its bound
-- (/fac_task_turn, M.mark_turn_due) and its step has not started since.
local function turn_due(t)
  return t.turn_due ~= nil and t.turn_due == t.cursor
end

-- The ready tasks of `cid` whose turn is due (a list), not in `exclude`.
local function due_tasks(cid, exclude)
  local out = {}
  for task_id, t in task_book.open_of(cid) do
    if turn_due(t) and ready_for(task_id, t, exclude) then
      out[#out + 1] = t
    end
  end
  return out
end

-- Why: her upkeep's chores and the submitted tasks share one order (priority.chore_below), and a
-- stream of chores, each fresh and near her, would hold a task's turn for good by nearness and
-- age alone. What: whether task `t` is an upkeep chore below a task whose turn is due (`dues`:
-- due_tasks) -- it then goes only when nothing else is ready.
local function below_due(t, dues)
  for _, due in ipairs(dues) do
    if priority.chore_below(t, due) then
      return true
    end
  end
  return false
end

-- The best ready task of `cid` and the best of those held out (t.wait_held_until, or an upkeep
-- chore below a task whose turn is due: below_due): their ids, effective priorities and
-- positions; each candidate into `cands` when that is a table.
local function scan(cid, c, exclude, cands)
  local best_task_id, best_eff, best_pos = nil, -math.huge, nil
  local held_id, held_eff, held_pos = nil, -math.huge, nil
  local dues = due_tasks(cid, exclude)
  for task_id, t in task_book.open_of(cid) do
    local ready = ready_for(task_id, t, exclude)
    local held = ready
      and ((t.wait_held_until and game.tick < t.wait_held_until) or below_due(t, dues))
    if ready then
      local eff = task_eff(t, c)
      if cands then
        cands[#cands + 1] = cand_row(task_id, t, c, eff, held and true or false)
      end
      if held and beats(eff, task_id, held_eff, held_id) then
        held_id, held_eff = task_id, eff
        held_pos = step_target_pos(t, t.steps[t.cursor])
      elseif not held and beats(eff, task_id, best_eff, best_task_id) then
        best_task_id, best_eff = task_id, eff
        best_pos = step_target_pos(t, t.steps[t.cursor])
      end
    end
  end
  return best_task_id, best_eff, best_pos, held_id, held_eff, held_pos
end

-- The controller's pending command into the pick log's candidates, and the log written.
local function log_pick(cid, c, chosen, cands, req_eff)
  local r = requests.pending(cid)
  if r then
    cands[#cands + 1] = {
      id = M.CONTROLLER,
      kind = r.kind,
      p = priority.base(priority.DEFAULT_KIND),
      age = game.tick - r.tick,
      d = r.pos and u.distance(c.entity.position, r.pos) or 0,
      eff = req_eff,
    }
  end
  if #cands > 0 then
    picklog.write(cid, chosen, cands)
  end
end

-- (task_id or M.CONTROLLER, its effective priority, its position) of the best step, or nil.
-- `record`: the idle dispatch's pick -- written to the pick log when that is on
-- (task_pool_pick_log.lua; not the walk takeover's checks every PREEMPT_CHECK_TICKS);
-- `exclude`: a task id or a set of them left out (the waiting step's own task --
-- wait_preempted; the steps a wave holds back -- task_pool_dispatch); a task
-- whose waiting step gave way is left out until its wait_held_until -- unless no other
-- task is ready (review: she stood idle the rest of the hold).
local function pick_next(cid, c, record, exclude)
  local cands = record and picklog.enabled() and {} or nil
  local best_task_id, best_eff, best_pos, held_id, held_eff, held_pos = scan(cid, c, exclude, cands)
  local req_eff, req_pos = requests.effective(cid, c)
  -- (a held task only when neither another task nor the controller's command is there --
  -- live: chosen before the command was weighed, the yielded wait came back at once and
  -- the queued fuel round never started)
  if not best_task_id and held_id and not req_eff then
    best_task_id, best_eff, best_pos = held_id, held_eff, held_pos
  end
  local chosen = best_task_id
  if req_eff and req_eff >= best_eff then -- (a tie: the controller's command)
    chosen, best_eff, best_pos = M.CONTROLLER, req_eff, req_pos
  end
  if cands then
    log_pick(cid, c, chosen, cands, req_eff)
  end
  return chosen, best_eff, best_pos
end
M.pick_next = pick_next

-- Whether the walk of `active` (task t, its step) gives way to a better step now -- only
-- a step with a position of its own (review: a position-less step counts as distance 0,
-- its full priority -- an ensure_item / the coal fetch's mining, whose gather walks far
-- itself, would drop every walk; it waits for her to be free, as before) and never a step a wave
-- or a camp held (task_book.held: taken up when she is free, so she does not swing between
-- the two at the edge of a camp's sight).
function M.walk_preempted(cid, c, active, t)
  local best_id, best_eff, best_pos = pick_next(cid, c)
  if not best_id or best_id == active.task_id or not best_pos then
    return false
  end
  if best_id ~= M.CONTROLLER and task_book.held(storage.tasks[best_id]) then
    return false
  end
  return best_eff > task_eff(t, c) * PREEMPT_MARGIN
end

-- Task `task_id`'s turn marked due (/fac_task_turn: its submitter found it waiting for its turn
-- past its bound) until its step starts or its cursor moves; `over_chores`: it goes over her
-- upkeep chores whatever their rank (priority.chore_below). Returns whether it was marked (an
-- active task with a step left).
function M.mark_turn_due(task_id, over_chores)
  local t = storage.tasks[task_id]
  if not (t and t.status == "active" and t.cursor <= #t.steps) then
    return false
  end
  t.turn_due = t.cursor
  t.turn_over_chores = over_chores or nil
  return true
end

-- Why: a fetch by hand-mining runs long (each chunk mined, then the next), and a task waiting
-- for its turn past its bound must get her then; a task marked over the chores (the plant's
-- power, its lab, the restart of a plate or fuel with no living maker: P23, P25) gets her at once
-- -- a round of her upkeep run to its end held such a restart for thousands of ticks. What: the
-- id of her running step's task when it is an upkeep chore that goes below the task `task_id`
-- whose turn is due (priority.chore_below: never a burner about to go dry) and is mining by hand
-- (an ensure_item step with `raw`) or the due task goes over every chore -- the caller ends it,
-- the due task notes it (t.chore_ended: priority.chore_below) -- or nil.
function M.chore_to_end(task_id)
  local due = storage.tasks[task_id]
  local active = due and storage.active_step[due.cid]
  local chore = active and active.task_id ~= task_id and storage.tasks[active.task_id]
  local step = chore and chore.steps[chore.cursor]
  if not step then
    return nil
  end
  local mining = step.type == "ensure_item" and step.raw
  if not (mining or due.turn_over_chores) or not priority.chore_below(chore, due) then
    return nil
  end
  due.chore_ended = true
  return active.task_id
end

-- A ready task of `cid` that makes `item` (its submit's "makes": a dead plate's restart), of
-- those not in `exclude` (a set of task ids) and not held out after its own wait gave way
-- (t.wait_held_until: no turn passed round a ring of waits), or nil.
local function maker_ready(cid, item, exclude)
  for id, other in task_book.open_of(cid) do
    local held = other.wait_held_until and game.tick < other.wait_held_until
    if not held and ready_for(id, other, exclude) and claims.makes(other, item) then
      return id
    end
  end
  return nil
end

-- Task `task_id` and the tasks whose waits gave way to it while it has not moved since
-- (t.yielded_to: the task given way to and its cursor then): left out of its own wait's
-- takeover, so two waits never pass her back and forth.
local function gave_way_to(task_id)
  local out = { [task_id] = true }
  local t = storage.tasks[task_id]
  if not t then
    return out
  end
  for id, other in task_book.open_of(t.cid) do
    local mark = other.yielded_to
    if mark and mark.task == task_id and mark.cursor == t.cursor then
      out[id] = true
    end
  end
  return out
end

-- Whether a step waiting (an ensure_item's smelt, raw or room wait -- it does nothing until a
-- furnace, the drills or a free slot come) gives way: to a ready task that makes the item it
-- waits for, whatever its rank (factorio-ai P25: the first failing link first -- a restart of a
-- dead plate is what the wait waits for), else to the best other ready step: the
-- controller's direct command, a step with a position of its own (one doing real work), a
-- step of a higher effective priority than the waiting one's (a position-less one too: an
-- upkeep's hand mining of coal), and any step at all when the wait is a stock top-up's (the
-- option `stock`: a part made ahead never holds her from other work, factorio-ai P8). A
-- position-less step of no higher priority does not take a wait over: two waits of equal rank
-- would only pass her between them; nor does a wait give way to a task whose wait gave way to it
-- while it has not moved since (gave_way_to). Returns whether it gives way, and to which task
-- (nil: the controller's command).
function M.wait_preempted(cid, c, active)
  local t = storage.tasks[active.task_id]
  local exclude = gave_way_to(active.task_id)
  local stack = t and t.ctx and t.ctx.ensure_stack
  local need = stack and stack[#stack]
  local maker = need and need.item and maker_ready(cid, need.item, exclude)
  if maker then
    return true, maker
  end
  local best_id, best_eff, best_pos = pick_next(cid, c, nil, exclude)
  if best_id == nil then
    return false
  end
  local to = best_id ~= M.CONTROLLER and best_id or nil
  if best_id == M.CONTROLLER or best_pos ~= nil or not t then
    return true, to
  end
  local step = t.steps[t.cursor]
  return (step ~= nil and step.stock == true) or best_eff > task_eff(t, c), to
end

return M

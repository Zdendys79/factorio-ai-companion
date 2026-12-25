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

-- Whether her open task `t` (id `task_id`) can go next. (`exclude`: a set of task ids, or nil;
-- a step a wave or a camp holds is left out until its next look: task_book.look_due)
local function ready_for(task_id, t, exclude)
  local left_out = exclude and exclude[task_id]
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
-- (/fac_task_turn, M.mark_turn_due) and she has not acted on its step since (a walk there keeps it:
-- nearer work would turn her back at once).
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

-- the steps that put a piece down (a swap_belt takes a chest up and puts its belt down in one)
local PUTS_DOWN = { place = true, replace = true, lay = true, swap_belt = true }

-- Whether task `t` is in the middle of a take-down: past a remove step, with one that puts a piece down
-- still ahead. Left there for another build, what it took up would lie open that long. A remove at the
-- cursor has taken nothing up yet: a step she is acting on is never given up for another.
local function ground_open(t)
  local taken = false
  for i = 1, t.cursor - 1 do
    taken = taken or t.steps[i].type == "remove"
  end
  for i = t.cursor, taken and #t.steps or 0 do
    if PUTS_DOWN[t.steps[i].type] then
      return true
    end
  end
  return false
end

-- Whether the build `t` goes after the task `due`: it ranks below it, or as high with no turn due itself (of
-- two of one rank the one that waited past its bound, never one marked early). Not while `due` rests after
-- its wait gave her away: it waits for its items then, and `t` may be what makes them (factorio-ai P25).
-- Never the restart of an item nobody makes (t.restarts: dead_restart), the first failing link, nor a build
-- in the middle of a take-down (ground_open).
local function build_below(t, due)
  if (t.kind or priority.DEFAULT_KIND) ~= priority.DEFAULT_KIND or t.restarts ~= nil then
    return false
  end
  local rank, due_rank = priority.task_rank(t), priority.task_rank(due)
  local after = rank < due_rank or (rank == due_rank and not due.turn_early and not turn_due(t))
  return after and not task_book.resting(due) and not ground_open(t)
end

-- Why: her upkeep's chores and the submitted tasks share one order (priority.chore_below), and a
-- stream of chores, each fresh and near her, or one build given long before, would hold a task's turn
-- for good by nearness and age alone. What: whether task `t` is an upkeep chore or a build below a task
-- whose turn is due (`dues`: due_tasks) -- it then goes only when nothing else is ready. Only the pick
-- holds a build back: its step under way is never ended for the due task (M.chore_to_end: chores alone).
local function below_due(t, dues)
  for _, due in ipairs(dues) do
    if priority.chore_below(t, due) or build_below(t, due) then
      return true
    end
  end
  return false
end

-- Whether the chore `other` is fuel that comes before the task `t`: a burner about to go dry or the
-- plant's own (its comes_first), but no burner that goes after an open restart when `t` is one.
local function fuel_before(other, t)
  return other.comes_first ~= nil and not (other.comes_first == priority.FIRST_DRY_YIELDS and t.restarts)
end

-- Whether the ready task `other` goes before the waiting task `t`: any one when the wait is a stock
-- top-up's (the option `stock`: a part made ahead never holds her from other work, factorio-ai P8);
-- one whose step has a position (real work); fuel that comes first (fuel_before); one of the same rank
-- or a higher one, whatever their ages; one of a higher effective priority. A lower position-less step
-- does not: it would only gather in the wait's place.
local function goes_before(other, t, c)
  if t.steps[t.cursor].stock or step_target_pos(other, other.steps[other.cursor]) then
    return true
  end
  return fuel_before(other, t)
    or priority.task_rank(other) >= priority.task_rank(t)
    or task_eff(other, c) > task_eff(t, c)
end

-- The item the ensure_item step of task `t` works on now, or nil.
local function item_awaited(t)
  local stack = t.ctx and t.ctx.ensure_stack
  local need = stack and stack[#stack]
  return need and need.item
end

-- Why: a gather that can take no step must not keep her from work as high as it, nor lose her to work
-- below it. What: whether the ready task `other` may go while the tasks `waiting` wait for their items:
-- one that makes an item awaited, whatever its rank (factorio-ai P25: the first failing link first -- a
-- restart of a dead plate is what the wait waits for), else one that goes before each of them.
local function may_go(other, waiting, c)
  for _, t in ipairs(waiting) do
    local item = item_awaited(t)
    if item and claims.makes(other, item) then
      return true
    end
  end
  for _, t in ipairs(waiting) do
    if not goes_before(other, t, c) then
      return false
    end
  end
  return true
end

-- The ready tasks of `cid` that rest after their wait gave her away (a list), not in `exclude`; the
-- waiting task `also` (nil: none) first.
local function waiting_tasks(cid, exclude, also)
  local out = { also }
  for task_id, t in task_book.open_of(cid) do
    if task_book.parked(t) and task_book.resting(t) and ready_for(task_id, t, exclude) then
      out[#out + 1] = t
    end
  end
  return out
end

-- The best ready task of `cid` that may go (may_go; `also`: a waiting task beside the parked ones) and
-- the best of those held out (resting: task_book, or a chore or a build below a task whose turn is due:
-- below_due): their ids, effective priorities and positions; each candidate into `cands` when that is
-- a table.
local function scan(cid, c, exclude, cands, also)
  local best_task_id, best_eff, best_pos = nil, -math.huge, nil
  local held_id, held_eff, held_pos = nil, -math.huge, nil
  local dues, waiting = due_tasks(cid, exclude), waiting_tasks(cid, exclude, also)
  for task_id, t in task_book.open_of(cid) do
    local resting = task_book.resting(t)
    if ready_for(task_id, t, exclude) and (resting or may_go(t, waiting, c)) then
      local held = resting or below_due(t, dues)
      local eff = task_eff(t, c)
      if cands then
        cands[#cands + 1] = cand_row(task_id, t, c, eff, held)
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
-- `exclude`: a set of task ids left out (the steps a wave holds back -- task_pool_dispatch); a parked
-- task rests until its next look -- unless no other task may go before it (may_go): then it is taken
-- up again at once.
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

-- The task whose step holds the helper of task `task_id` (`t`) now, its id and record, or nil:
-- none runs, or `task_id`'s own does.
local function running_beside(task_id, t)
  local active = (storage.active_step or {})[t.cid]
  if not active or active.task_id == task_id then
    return nil
  end
  return active.task_id, storage.tasks[active.task_id]
end

-- Why the chore that holds the helper of task `t` (id `task_id`) goes before `t` (priority.chore_below), and
-- whether for its one trip only; nil when none does.
local function chore_first(task_id, t)
  local chore_id, chore = running_beside(task_id, t)
  if not chore or chore.kind ~= priority.UPKEEP_KIND then
    return nil
  end
  local below, why, one_trip = priority.chore_below(chore, t)
  if below then
    return nil
  end
  return string.format("task %d (%s) %s", chore_id, chore.kind, why), one_trip
end

-- Whether companion `cid` acts on a step of the task `task_id` now: its turn came since its submitter's
-- last look, and a mark set then would hold her chores back while the task waits for its items.
local function acts_now(task_id, cid)
  local active = (storage.active_step or {})[cid]
  return active ~= nil and active.task_id == task_id and active.state ~= "walking"
end

-- Task `task_id`'s turn marked due (/fac_task_turn: its submitter found it waiting for its turn past its
-- bound, or a turret group in an attack at once) until she acts on its step or its cursor moves: the
-- chores and the builds not above it wait for it (below_due); `over_chores`: it goes over her upkeep
-- chores whatever their rank (priority.chore_below), the restart of an item nobody makes (t.restarts:
-- dead_restart) over a dry burner that does not feed it too; `early`: marked before that bound, it goes
-- before the builds of a lower rank alone, so two far builds of one rank never swap her, and changes
-- nothing of a full mark that stands. Never marked while a chore that does not go below it holds her: a
-- mark would renew its submitter's wait for nothing -- but for one that goes first for its one trip
-- (chore_first): the mark holds every other chore, the task is not stuck. Returns whether it was marked,
-- and why the chore that holds her goes first or the task has no turn.
function M.mark_turn_due(task_id, over_chores, early)
  local t = storage.tasks[task_id]
  if not (t and t.status == "active" and t.cursor <= #t.steps) then
    return false, "the task is not active"
  end
  if (early and turn_due(t) and not t.turn_early) or acts_now(task_id, t.cid) then
    return true
  end
  local was_over, was_early = t.turn_over_chores, t.turn_early
  t.turn_over_chores, t.turn_early = over_chores or nil, early or nil -- (priority.chore_below reads them)
  local first, one_trip = chore_first(task_id, t)
  if first and not one_trip then
    if early then -- (a full ask is its submitter's word of now, an early one changes nothing)
      t.turn_over_chores, t.turn_early = was_over, was_early
    end
    return false, first
  end
  t.turn_due = t.cursor
  return true, first
end

-- Why: a fetch by hand-mining runs long (each chunk mined, then the next), and a task waiting
-- for its turn past its bound must get her then; a task marked over the chores (the plant's
-- power, its lab, the restart of a plate or fuel with no living maker: P23, P25) gets her at once
-- -- a round of her upkeep run to its end held such a restart for thousands of ticks. What: the
-- id of her running step's task when it is an upkeep chore that goes below the task `task_id`
-- whose turn is due (priority.chore_below: never a burner about to go dry, but for the restart of an
-- item nobody makes) and is mining by hand (an ensure_item step with `raw`) or the due task goes
-- over every chore -- the caller ends it, the due task notes it (t.chore_ended:
-- priority.chore_below) -- or nil.
function M.chore_to_end(task_id)
  local due = storage.tasks[task_id]
  if not due then
    return nil
  end
  local chore_id, chore = running_beside(task_id, due)
  local step = chore and chore.steps[chore.cursor]
  if not step then
    return nil
  end
  local mining = step.type == "ensure_item" and step.raw
  if not (mining or due.turn_over_chores) or not priority.chore_below(chore, due) then
    return nil
  end
  due.chore_ended = true
  return chore_id
end

-- Whether a step waiting (an ensure_item's smelt, raw, room or craft wait -- it does nothing until a
-- furnace, the drills, a free slot or her crafting queue come) gives way: to the controller's direct
-- command, or to a ready task that may go before it (may_go). Never to a task whose own wait gave way
-- lately (task_book.resting): two waits do not pass her back and forth at every look, and each still
-- gets its look.
function M.wait_preempted(cid, c, active)
  if requests.effective(cid, c) then
    return true
  end
  return scan(cid, c, { [active.task_id] = true }, nil, storage.tasks[active.task_id]) ~= nil
end

return M

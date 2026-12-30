-- The task pool's choice of the next step (task_pool.lua): which ready task's step -- or the
-- controller's queued direct command -- goes next for a companion, and whether a walk or a
-- wait in progress gives way to a better step.
--
-- Picks the single best (task, step) to advance right now: among all ACTIVE, READY
-- tasks whose companion is currently IDLE, the one whose current step has the highest
-- priority raised by nearness (commands/priority.lua: p ^ (1 / (distance + 1)), p the
-- task's base priority by its kind -- build < relocate < dismantle, Zdendys); ties
-- broken by task_id (older task wins -- Zdendys: "stari kroku odpovida cca poradi
-- taskID"). A build that waited its patience goes before every build of a lower rank, however
-- near and old those are (goes_after); of builds of one rank the one she began goes on until it
-- ends (before_equal). One half built goes before every other whatever their ranks (half_built.lua), the load
-- of a turret that holds nothing before that one too (priority.loads_empty).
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
local half_built = require("commands.half_built")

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

-- the steps she walks about for herself, wherever their first place lies
local WALKS_ON = { ensure_item = true, lay = true, wire_chain = true, walk = true }

-- Whether she is about to end task `t` from where she stands: nothing of it is still to be got, every step
-- left lies within her reach, and there are no more of them than ticks to her next look (a step takes one
-- at least). Work beside her is done in passing (factorio-ai P2), never left for a second walk.
local function ends_here(t, c)
  if next(t.needs or {}) ~= nil or #t.steps - t.cursor >= M.PREEMPT_CHECK_TICKS then
    return false
  end
  for i = t.cursor, #t.steps do
    local step = t.steps[i]
    local pos = step_target_pos(t, step)
    if WALKS_ON[step.type] or not (pos and targeting.in_reach(c.entity, step, pos, c.entity.position)) then
      return false
    end
  end
  return true
end

-- Whether the turn of task `t` counts against her chores: a build's of a rank (factorio-ai P25: rank
-- decides), any task's that is due, the load of an empty turret.
local function has_turn(t)
  return (t.kind or priority.DEFAULT_KIND) == priority.DEFAULT_KIND or turn_due(t) or priority.loads_empty(t)
end

-- Whether the ready task `t` takes its turn before others: it has one, or is half built and lacks nothing
-- still being made. Not one parked or resting: it waits for its items, and another may make them.
local function in_line(t)
  return (has_turn(t) or half_built.can_end(t)) and not task_book.parked(t) and not task_book.resting(t)
end

-- Whether the task `first` (in_line), which waited `waited` ticks, goes now before what ranks below it, near
-- or not: its turn is due, it waited PATIENCE_TICKS, or it has the highest rank of a build (factorio-ai
-- P15: the power plant's repair).
local function past_patience(first, waited)
  return turn_due(first)
    or priority.task_rank(first) >= priority.BUILD_MAX
    or waited >= priority.PATIENCE_TICKS
end

-- Whether the take-down `t` goes after `build`: a task of removals alone ranks above every build, yet goes
-- after one of their highest rank (factorio-ai P15: the power plant's repair): its next removal can wait, a
-- dark base makes nothing meanwhile.
local function repair_over(t, build)
  return t.kind == priority.TAKE_DOWN_KIND
    and build.kind == priority.DEFAULT_KIND
    and priority.task_rank(build) >= priority.BUILD_MAX
end

-- Why: several builds taken in turns all end late, each turn a walk and a gather of its own, and what the
-- first of them would make is missing in the next. What: whether the build `first` goes before `t`, one of
-- its rank or half built like it: she began it and not `t`, or before `t`; with neither begun, only the turn
-- of `first` is due. One that waits for its items is not in_line and holds nobody. A partner's own is hers
-- to end.
local function before_equal(first, t)
  local first_begun, begun = task_book.begun_tick(first), task_book.begun_tick(t)
  if first_begun or begun then
    return first_begun ~= nil and first.cid == t.cid and first_begun < (begun or math.huge)
  end
  return turn_due(first) and not turn_due(t)
end

-- Whether the build `t` goes after the build `first` by their ranks: it ranks below it and that one is past
-- its patience, counted once in its life -- an unfinished build never waits anew at each step --, or as high
-- (priority.turn_rank: the growth and its supply are one rank) by before_equal.
local function rank_below(t, first)
  local rank, first_rank = priority.turn_rank(t), priority.turn_rank(first)
  if rank == first_rank then
    return before_equal(first, t)
  end
  return rank < first_rank and past_patience(first, select(2, priority.task_aged(first)))
end

-- Whether the task `t`, no chore, goes after the task `first`: a take-down by repair_over, and then never
-- the other way round; any by priority.load_before for the load of an empty turret; any where
-- one of the two is half built by half_built.before, of two half built the
-- one begun later, once she began either; else a build by its rank (rank_below). Never the restart of an item
-- nobody makes (t.restarts: dead_restart), the first failing link.
local function build_below(t, first)
  if priority.loads_empty(first) then
    return priority.load_before(t)
  end
  if repair_over(t, first) or t.restarts ~= nil or repair_over(first, t) then
    return repair_over(t, first)
  end
  if half_built.before(first, t) or half_built.before(t, first) then
    return half_built.before(first, t)
  end
  if half_built.alike(first, t) and (task_book.begun_tick(first) or task_book.begun_tick(t)) then
    return before_equal(first, t)
  end
  return (t.kind or priority.DEFAULT_KIND) == priority.DEFAULT_KIND and rank_below(t, first)
end

-- Whether she ends task `t` in passing though `first` goes before it: from where she stands (ends_here), but
-- not once the turn of `first` is due, nor a task with nothing on the ground yet while `first` is half
-- built.
local function in_passing(t, first, c)
  if turn_due(first) then
    return false
  end
  local begins = t.kind ~= priority.UPKEEP_KIND and not half_built.is(t)
  return not (begins and half_built.can_end(first)) and ends_here(t, c)
end

-- Why: which task she works for is decided by rank (factorio-ai P25). By nearness and age alone a stream of
-- chores, each fresh and near her, or every build given before it, held a task of a high rank for good.
-- What: whether her task `t` goes after the task `first` (in_line): any but a chore by build_below; a chore
-- by the one order of priority.chore_below once `first` is past its patience, the patience counted from her
-- last step of `first`, so her upkeep goes on beside a long build (P4; which builds a chore is weighed
-- against: order_of). What she can end from where she stands is ended first (in_passing).
local function goes_after(t, first, c)
  if t == first then
    return false
  end
  local below
  if t.kind == priority.UPKEEP_KIND then
    below = has_turn(first)
      and past_patience(first, game.tick - task_book.waits_since(first))
      and priority.chore_below(t, first)
  else
    below = build_below(t, first)
  end
  return below and not in_passing(t, first, c)
end

-- Whether the task `t` (id `task_id`) of a partner can go now and goes before `own`, the task companion `c`
-- is about to take (commands/team.lua take_higher).
function M.goes_before_own(task_id, t, own, c)
  return ready_for(task_id, t) and in_line(t) and goes_after(own, t, c)
end

-- Whether task `t` goes after one of `firsts`.
local function after_any(t, firsts, c)
  for _, first in ipairs(firsts) do
    if goes_after(t, first, c) then
      return true
    end
  end
  return false
end

-- Why: a build that goes after another one does not go now, and a chore that waits for it waits for nothing:
-- with two builds open her upkeep got no turn beside the first (P4). But a turn marked over her chores
-- (M.mark_turn_due: the first lab, the plant's coal line) holds them behind a higher build too: a stream of
-- them, the plant's hand-mining first, would keep her from both for good (P15, P23) -- not while it waits for
-- the load of an empty turret, or the plant's fuel would wait for both. What: `firsts` (tasks
-- in_line) as {all, next}, `next` those that go after no other of them or whose due turn is over her chores.
local function order_of(firsts, c)
  local next_ones, loading = {}, false
  for _, first in ipairs(firsts) do
    loading = loading or priority.loads_empty(first)
  end
  for _, first in ipairs(firsts) do
    local held = loading and priority.load_before(first)
    local over_chores = turn_due(first) and first.turn_over_chores and not held
    next_ones[#next_ones + 1] = (over_chores or not after_any(first, firsts, c)) and first or nil
  end
  return { all = firsts, next = next_ones }
end

-- Whether task `t` goes after one of `order` (order_of), a chore of its `next` alone: it then goes only when
-- nothing else is ready.
local function outranked(t, order, c)
  return after_any(t, t.kind == priority.UPKEEP_KIND and order.next or order.all, c)
end

-- Whether the chore `other` is fuel that comes before the task `t`: a burner about to go dry or the
-- plant's own (its comes_first), but no burner that goes after an open restart when `t` is one.
local function fuel_before(other, t)
  return other.comes_first ~= nil and not (other.comes_first == priority.FIRST_DRY_YIELDS and t.restarts)
end

-- Whether the ready task `other` goes before the waiting task `t`: any one when the wait is a stock top-up's
-- (the option `stock`: a part made ahead never holds her from other work, factorio-ai P8) or a turret's fill
-- with no attack (`yields`: its magazines are made in her queue meanwhile), or `t` is half built (P2: one
-- that lacks an item holds nobody up); one that goes before it for what stands of it (half_built.before);
-- one whose step has a position (real work); fuel that comes first (fuel_before); one of the same rank or a
-- higher one, whatever their ages; one of a higher effective priority; a gather she left for a task that
-- goes before it (task_pool_ensure_step.leave_for_rank): it goes on, none new begins. Another lower
-- position-less step does not: it would only gather in the wait's place.
local function goes_before(other, t, c)
  if other.ctx and other.ctx.left_tick then
    return true
  end
  local step = t.steps[t.cursor]
  if step.stock or step.yields or step_target_pos(other, other.steps[other.cursor]) then
    return true
  end
  if half_built.is(t) or half_built.before(other, t) then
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

-- The ready tasks of `cid` that may go now (may_go; `also`: a waiting task beside the parked ones) or rest
-- ({[task_id] = task}), and those of them that take their turn before others (in_line, a list).
local function going(cid, c, exclude, also)
  local tasks, firsts = {}, {}
  local waiting = waiting_tasks(cid, exclude, also)
  for task_id, t in task_book.open_of(cid) do
    if ready_for(task_id, t, exclude) and (task_book.resting(t) or may_go(t, waiting, c)) then
      tasks[task_id] = t
      firsts[#firsts + 1] = in_line(t) and t or nil
    end
  end
  return tasks, firsts
end

-- The best ready task of `cid` that may go (going) and the best of those held out (resting: task_book, or
-- after a task that goes before it: outranked): their ids, effective priorities and positions; each
-- candidate into `cands` when that is a table.
local function scan(cid, c, exclude, cands, also)
  local best_task_id, best_eff, best_pos = nil, -math.huge, nil
  local held_id, held_eff, held_pos = nil, -math.huge, nil
  local tasks, firsts = going(cid, c, exclude, also)
  local order = order_of(firsts, c)
  for task_id, t in pairs(tasks) do
    local held = task_book.resting(t) or outranked(t, order, c)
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

-- Why: a build gets the raw items of all its parts in one step, and fuel for a burner about to go dry or arms
-- may not wait for the end of it. What: whether the best step now is such a chore's (its comes_first, an arms
-- step), ranked above every build and above the task of `active`, and none that waits for its items.
local function chore_cuts_in(cid, c, active)
  local best_id = pick_next(cid, c)
  local chore = best_id and best_id ~= active.task_id and storage.tasks[best_id]
  if not chore or chore.kind ~= priority.UPKEEP_KIND or not (chore.comes_first or chore.steps[1].arms) then
    return false
  end
  local above = math.max(priority.BUILD_MAX, priority.task_rank(storage.tasks[active.task_id]))
  return priority.task_rank(chore) > above and not task_book.waits(chore)
end

-- Why: a gather may take her for thousands of ticks in one step, a walk across the base for hundreds, and a
-- task that goes before it waited for its end (factorio-ai P25: rank decides). What: whether a ready task
-- goes before the task of `active` (goes_after) or a chore that may not wait cuts in (chore_cuts_in), so that
-- she leaves it with all it got. Never for one a wave or a camp held (task_book.held) or that a call home
-- passes over: that one is taken up when she is free, else she would drop her work and take it again at each
-- look.
function M.outranked(cid, c, active)
  local _, firsts = going(cid, c, { [active.task_id] = true })
  for i = #firsts, 1, -1 do
    if task_book.held(firsts[i]) or task_book.passed_over(firsts[i]) then
      table.remove(firsts, i)
    end
  end
  return outranked(storage.tasks[active.task_id], order_of(firsts, c), c) or chore_cuts_in(cid, c, active)
end

-- Whether the walk of `active` (task t, its step) gives way to a better step now: to a task that
-- goes before it (M.outranked), or to one of a higher effective priority -- the latter only
-- with a position of its own (a position-less step counts as distance 0,
-- its full priority -- an ensure_item / the coal fetch's mining, whose gather walks far
-- itself, would drop every walk; it waits for her to be free) -- and never to a step a wave
-- or a camp held (task_book.held: taken up when she is free, so she does not swing between
-- the two at the edge of a camp's sight).
function M.walk_preempted(cid, c, active, t)
  if M.outranked(cid, c, active) then
    return true
  end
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
-- bound, or a turret group in an attack at once) until she acts on its step or its cursor moves: the chores
-- below it and the builds of its own rank she has not begun wait for it too (goes_after); `over_chores`: it
-- goes over her upkeep chores whatever their rank (priority.chore_below), the restart of an item nobody makes
-- (t.restarts: dead_restart) over a dry burner that does not feed it too. Never marked while a chore that
-- does not go below it holds her: a mark would renew its submitter's wait for nothing -- but for one that
-- goes first for its one trip (chore_first): the mark holds every other chore, the task is not stuck. Returns
-- whether it was marked, and why the chore that holds her goes first or the task has no turn.
function M.mark_turn_due(task_id, over_chores)
  local t = storage.tasks[task_id]
  if not (t and t.status == "active" and t.cursor <= #t.steps) then
    return false, "the task is not active"
  end
  if acts_now(task_id, t.cid) then
    return true
  end
  t.turn_over_chores = over_chores or nil -- (priority.chore_below reads it)
  local first, one_trip = chore_first(task_id, t)
  if first and not one_trip then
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

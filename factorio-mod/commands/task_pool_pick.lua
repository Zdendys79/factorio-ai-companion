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

-- Whether task `t` (id `task_id`) is one of companion `cid`'s that can go next.
-- (`exclude`: a task id, or a set of them)
local function ready_for(task_id, t, cid, exclude)
  local left_out = type(exclude) == "table" and exclude[task_id] or task_id == exclude
  return t.cid == cid and t.status == "active" and task_ready(t) and t.cursor <= #t.steps and not left_out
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

-- The best ready task of `cid` and the best of those held out (t.wait_held_until): their ids,
-- effective priorities and positions; each candidate into `cands` when that is a table.
local function scan(cid, c, exclude, cands)
  local best_task_id, best_eff, best_pos = nil, -math.huge, nil
  local held_id, held_eff, held_pos = nil, -math.huge, nil
  for task_id, t in pairs(storage.tasks) do
    local ready = ready_for(task_id, t, cid, exclude)
    local held = ready and t.wait_held_until and game.tick < t.wait_held_until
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
-- itself, would drop every walk; it waits for her to be free, as before).
function M.walk_preempted(cid, c, active, t)
  local best_id, best_eff, best_pos = pick_next(cid, c)
  if not best_id or best_id == active.task_id or not best_pos then
    return false
  end
  return best_eff > task_eff(t, c) * PREEMPT_MARGIN
end

-- Whether a step waiting (an ensure_item's smelt, raw or room wait -- it does nothing until a
-- furnace, the drills or a free slot come) gives way to the best other ready step: the
-- controller's direct command, a step with a position of its own (one doing real work), a
-- step of a higher effective priority than the waiting one's (a position-less one too: an
-- upkeep's hand mining of coal), and any step at all when the wait is a stock top-up's (the
-- option `stock`: a part made ahead never holds her from other work, factorio-ai P8). A
-- position-less step of no higher priority does not take a wait over: two waits of equal rank
-- would only pass her between them.
function M.wait_preempted(cid, c, active)
  local best_id, best_eff, best_pos = pick_next(cid, c, nil, active.task_id)
  if best_id == nil then
    return false
  end
  if best_id == M.CONTROLLER or best_pos ~= nil then
    return true
  end
  local t = storage.tasks[active.task_id]
  if not t then
    return true
  end
  local step = t.steps[t.cursor]
  return (step ~= nil and step.stock == true) or best_eff > task_eff(t, c)
end

return M

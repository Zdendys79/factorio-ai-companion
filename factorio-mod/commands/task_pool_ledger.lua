-- The task pool's ledger: a task's life -- submitted, passed on to another companion, its steps passed or
-- failed, ended (failed, cancelled, done) --, with its status for the submitter. What its steps take:
-- commands/task_step_needs.lua; what of her stock is reserved for it: commands/task_stock.lua; which
-- tasks are open: commands/task_book.lua, told by this module alone.

local u = require("commands.init")
local faults = require("commands.faults")
local priority = require("commands.priority")
local build_plan = require("commands.build_plan")
local rail_parts = require("commands.rail_parts")
local events = require("commands.events")
local activity = require("commands.activity")
local journal = require("commands.task_journal")
local end_line = require("commands.task_end_line")
local Hold = require("commands.controller_hold")
local task_book = require("commands.task_book")
local recall = require("commands.home_recall")
local step_needs = require("commands.task_step_needs")
local stock = require("commands.task_stock")
local Gathered = require("commands.task_pool_ensure_gathered")
local LeftCraft = require("commands.task_pool_left_craft")
local dead_restart = require("commands.dead_restart")

local M = {}

-- The bound of a build's wait for its helper's turn: past it what she gathered for it holds it with her no
-- longer (factorio-ai build_queue_turn.TURN_BOUND_TICKS, past which its submitter counts it as stuck)
M.TURN_BOUND_TICKS = 13500

-- A standing piece is task `t`'s: it joins t.placed at its real position (what to pick up again
-- after a task that did not finish).
-- @param piece LuaEntity|table {name, position, direction}
-- @param adopted boolean|nil it stood before the task: marked, so a failed task's pick-up leaves it
function M.record_piece(t, piece, adopted)
  local rec = rail_parts.record(piece.name, piece.position, piece.direction)
  rec.adopted = adopted or nil
  t.placed = t.placed or {}
  t.placed[#t.placed + 1] = rec
end

-- A piece a step of task `t` put down (record_piece's arguments): its items leave the reservations,
-- and it is the task's.
function M.put_down(t, piece, adopted)
  stock.consume(t, rail_parts.item_of(piece.name))
  if not adopted then
    activity.put_down(t.cid)
  end
  M.record_piece(t, piece, adopted)
end

-- An open task's one end, `status` "done", "failed" or "cancelled" with its `reason` in words and its
-- `cause` in fields (step_cause.lua; nil: none known): what it held
-- is released -- its reservations, and the holds of the fetched stocks only it took over or
-- borrowed (controller_hold.release_owners: the rest is surplus now, P8) --, then it is written
-- into the journal and the book, told in the log (task_end_line.lua) and as an event.
local function end_task(task_id, status, reason, cause)
  local t = storage.tasks[task_id]
  if not t or t.status ~= "active" then
    return
  end
  stock.release(t)
  Hold.release_owners(t.cid, stock.sole_owners(task_id, t), task_id, t.created_tick or 0)
  t.status, t.error, t.cause, t.done_tick = status, reason, cause, game.tick
  journal.add(task_id, t)
  end_line.tell(task_id, t)
  task_book.ended(task_id, t)
  events.emit({
    kind = "task",
    id = task_id,
    cid = t.cid,
    status = status,
    error = reason,
    cause = cause,
  })
end

-- The `reason` a task or a step of it ends with, in words. None given is a code fault of ours: nobody
-- could tell why `what` did not go on.
local function given(reason, what)
  if reason ~= nil and reason ~= "" then
    return tostring(reason)
  end
  local why = what .. " without a reason"
  faults.fault(why, "task_pool")
  return why
end

local function fail_task(task_id, reason, cause)
  end_task(task_id, "failed", given(reason, "a task failed"), cause)
end

-- A task withdrawn by whoever submitted it (the mod's upkeep, commands/upkeep.lua: the need went away
-- or a bigger one replaced it; /fac_task_cancel): no error, its reason stands in the journal.
local function cancel_task(task_id, reason)
  end_task(task_id, "cancelled", given(reason, "a task was cancelled"))
end

-- What the running step of task `t` left undone though it is done: told in the task's end line.
function M.note_step(t, text)
  t.step_notes = t.step_notes or {}
  t.step_notes[#t.step_notes + 1] = text
end

local function complete_task(task_id)
  end_task(task_id, "done")
end

-- An ensure_item step ended (done, or an optional one failed), or its task goes to another companion: the
-- per-step state it left in the task's shared ctx cleared -- its ensure stack (left as {} the next
-- ensure_item step would run on an empty stack, crashing every tick), its smelt wait (a stale
-- deadline would make a later step for the same item skip its own wait), its fetch books
-- (task_pool_fetch: a later step judges the places afresh), the gather attempts and the wood chop count and
-- its bound (gather_attempts, wood_chop_count, wood_chop_max), the last search's reason (gather_none_why,
-- gather_none_cause): each ensure step gets its own bound, for a plan ensures each part twice, before and
-- after its removals. The trees found unreachable (wood_tried) stay excluded for the whole task.
local function clear_ensure_ctx(t)
  t.ctx.ensure_stack = nil
  t.ctx.ensure_since = nil
  t.ctx.gather_attempts, t.ctx.wood_chop_count, t.ctx.wood_chop_max = nil, nil, nil
  t.ctx.gather_none_why, t.ctx.gather_none_cause = nil, nil
  t.ctx.smelt_wait_deadline, t.ctx.raw_wait_deadline = nil, nil
  t.ctx.room_wait_deadline = nil
  t.ctx.crafts_look, t.ctx.rest_until = nil, nil
  t.ctx.fetch, t.ctx.fetch_tried, t.ctx.fetch_next_scan = nil, nil, nil
  t.ctx.fetch_misses, t.ctx.fetch_missed, t.ctx.fetch_walled_in = nil, nil, nil
  t.ctx.fetch_refused = nil
end

-- Whether a step of task `t` (id `task_id`) is the one its helper is on now, the walk to it too.
local function under_her_hands(task_id, t)
  local active = storage.active_step and storage.active_step[t.cid]
  return active ~= nil and active.task_id == task_id
end

-- Whether her fight holds the step of task `t` its helper was on (she takes it up again after it).
local function fight_holds(task_id, t)
  return storage.held_step ~= nil and storage.held_step[t.cid] == task_id
end

-- Whether anything of task `t` lies in its helper's hands: she is on a step of it (or a fight holds it) or
-- passed one, a piece of it stands, a part is reserved or got by its step, a craft of it runs in her
-- crafting queue.
local function in_hand(task_id, t)
  return under_her_hands(task_id, t)
    or fight_holds(task_id, t)
    or t.cursor > 1
    or LeftCraft.under_way(task_id)
    or Gathered.holds_any(t)
    or next(t.reserved or {}) ~= nil
    or next(t.placed or {}) ~= nil
end

-- Since when task `t` stands with nothing done for it: she began its step last (task_book.waits_since), ended
-- the one before it or left its gather for another task.
local function untouched_since(t)
  local passed = (t.step_ticks or {})[t.cursor - 1]
  return math.max(task_book.waits_since(t), passed and passed.done or 0, t.ctx and t.ctx.left_tick or 0)
end

-- Whether task `t` waited out the bound of a wait for her turn (M.TURN_BOUND_TICKS). Not one parked: it waits
-- for its items; nor one a wave, a camp or her fight holds: it goes on by itself.
local function waited_out(task_id, t)
  if task_book.parked(t) or task_book.held(t) or fight_holds(task_id, t) then
    return false
  end
  return game.tick - untouched_since(t) >= M.TURN_BOUND_TICKS
end

-- Whether task `t` only gathered so far, so that another helper may begin it anew: nothing of it is placed,
-- and every step passed is a plain gather (one that makes `more` is done for good).
local function only_gathered(t)
  for i = 1, t.cursor - 1 do
    if t.steps[i].type ~= "ensure_item" or t.steps[i].more then
      return false
    end
  end
  return next(t.placed or {}) == nil
end

-- Whether task `t` may pass to another helper (P2, P25: an idle helper gets the next build):
-- a team task given to no body in particular (t.shared) with nothing of it in its helper's hands
-- (in_hand) -- or, once it waited out its turn, or its helper is called home or stranded
-- (home_recall.away) or passes it over for a call (task_book.passed_over), one she only gathered for and is
-- not on now. A task moves at most once in its life, so none goes to and fro.
function M.movable(task_id, t)
  if not (t.status == "active" and t.shared and (t.moves or 0) == 0) then
    return false
  end
  if not in_hand(task_id, t) then
    return true
  end
  if under_her_hands(task_id, t) or not only_gathered(t) then
    return false
  end
  return recall.away(t.cid) or task_book.passed_over(t) or waited_out(task_id, t)
end

-- Task `task_id` passed to companion `cid` (M.movable checked by the caller): what its helper gathered
-- for it is free stock of hers again, and the controller's holds of its stock move to the new helper (the old
-- helper's parts of it are then surplus, put away into the stores at home, where the new helper's ensure
-- finds them: upkeep_surplus, task_pool_fetch); its ensure state (the old helper's resolution of her own
-- inventory) is dropped, its gathers begin anew and its needs are reserved from the new helper's
-- inventory. Its age and its wait go on: they are the build's. Returns whether it moved.
function M.move_task(task_id, cid)
  local t = storage.tasks[task_id]
  local c = u.get_companion(cid)
  if not (t and c) then
    return false
  end
  stock.release(t)
  if fight_holds(task_id, t) then
    storage.held_step[t.cid] = nil -- (the fight's hold of her step stays hers, not the task's)
  end
  Hold.move_owners(t.cid, cid, stock.sole_owners(task_id, t))
  if t.ctx then
    clear_ensure_ctx(t)
    t.ctx.left_tick = nil
  end
  task_book.taken_up(t) -- (the new helper has not looked at its items yet)
  t.cid, t.cursor, t.begun_tick = cid, 1, nil
  t.turn_due = t.turn_due and 1 -- (its turn is due still, at the step it begins with)
  t.reserved, t.needs = stock.reserve(t, c, step_needs.derive(t.steps))
  -- (no event: the mod's events end a job on the Python side, and the task goes on)
  t.moves = (t.moves or 0) + 1
  u.log_error(string.format("task %d passed to helper #%d", task_id, cid), "task_moved")
  return true
end

-- Submit a new list of `steps` (a plain Lua array) under a fresh task_id.
-- `kind` (commands/priority.lua: build / relocate / dismantle, default build) gives
-- the task its base priority -- the scheduler runs the step with the highest
-- priority raised by nearness. The mod's own upkeep (commands/upkeep.lua) submits
-- kind "upkeep" with its computed priority `p` (not open to /fac_task_submit). A build
-- request may carry its own `p` (already validated by priority.build_request).
-- `claim`: what decides its right to her stock, known before its needs are reserved -- {stock_owners: the
-- fetched stocks it takes over or borrows (controller_hold); comes_first, dry_tick: the burner it feeds
-- (upkeep_need); makes, later, restarts: what it makes, the parts of the build after it, the dead items
-- it restarts (task_pool_claims, dead_restart);
-- along: what she takes along (stock_along)} -- and given_tick: the tick the build ages from
-- (priority.task_aged; nil: from its own submit).
function M.submit_task(cid, steps, kind, p, claim)
  local c = u.get_companion(cid)
  if not c then
    return { error = "Invalid companion" }
  end
  if not steps or #steps == 0 then
    return { error = "Empty step list" }
  end
  kind = kind or priority.DEFAULT_KIND
  local base
  if kind == priority.UPKEEP_KIND then
    base = type(p) == "number" and p or nil
  else
    base = priority.base(kind)
    if kind == "build" and type(p) == "number" then
      base = p
    end
  end
  if not base then
    return { error = "Unknown task kind: " .. tostring(kind) }
  end

  claim = claim or {}
  local task_id = storage.next_task_id
  storage.next_task_id = task_id + 1
  local t = {
    id = task_id, -- (its steps know their own task by it)
    cid = cid,
    steps = steps,
    cursor = 1,
    ctx = {},
    status = "active",
    kind = kind,
    priority = base,
    stock_owners = claim.stock_owners,
    comes_first = claim.comes_first,
    dry_tick = claim.dry_tick,
    makes = claim.makes,
    later = claim.later,
    along = claim.along,
    goes_on = claim.goes_on,
    reserved = {},
    needs = {},
    created_tick = game.tick,
    given_tick = claim.given_tick,
    -- the record of each step passed, by its index (step_record)
    step_ticks = {},
    -- what its place steps put down, [{entity, x, y}] at the real positions
    -- (task_pool.lua's building state; commands/build_plan.lua M.placed)
    placed = {},
  }
  dead_restart.keep(t, claim.restarts or {})
  storage.tasks[task_id] = t
  task_book.submitted(task_id)
  t.reserved, t.needs = stock.reserve(t, c, step_needs.derive(steps))
  return { task_id = task_id, needs = t.needs, kind = kind, priority = base }
end

function M.get_task_status(task_id)
  local t = storage.tasks[task_id]
  if not t then
    return { active = false }
  end
  -- (a task ended long ago has no steps any more: task_book.lua)
  local step = (t.steps or {})[t.cursor] or t.last_step or {}
  return {
    active = t.status == "active",
    cid = t.cid, -- who has it now (it may have passed to a partner since its submit)
    status = t.status,
    error = t.error,
    cause = t.cause, -- (why in fields: step_cause.lua; nil: none known)
    cursor = t.cursor,
    -- the type of the step at the cursor: the one running, the one a failed task
    -- failed on, the one a cancelled task stopped in (nil once every step is done) --
    -- a controller tells a spot that does not work from parts it could not gather
    cursor_type = step.type,
    -- the lane check's refusal of the step at the cursor, {x, y, lane, has, brings}
    -- (lane_check.lua: the request is planned again; nil: none)
    lane = step.lane_refusal,
    total_steps = t.steps and #t.steps or t.total_steps,
    needs = Gathered.open_needs(t),
    -- whether she has anything of it in her hands: one with nothing gives its slot to a build of a higher
    -- rank (factorio-ai build_queue_slots.preempt)
    in_hand = t.status == "active" and in_hand(task_id, t),
    ctx = t.ctx, -- px/py/sx/sy/dir: useful for diagnosing placement failures externally
    -- when it was made and ended, and each step's record (step_record; nil: a task ended long ago)
    created_tick = t.created_tick,
    done_tick = t.done_tick,
    step_ticks = t.step_ticks,
    -- its kind and base priority (commands/priority.lua)
    kind = t.kind,
    priority = t.priority,
    -- the optional steps that failed, [{step = index, type, x, y, error = reason, cause}]
    -- (step_failed; nil: none failed)
    step_errors = t.step_errors,
    -- a build plan's name (commands/build_plan.lua; nil: a plain step list)
    name = t.name,
    -- the pieces its place steps put down, [{entity, x, y}] at their real positions (a
    -- task that did not finish: what to pick up again)
    placed = build_plan.placed(t),
    -- what the steps moved, [{step = index, ...}] (a fill's inserted / item / into, a
    -- take_out's extracted / item;
    -- nil: none, or a task ended long ago)
    step_results = t.step_results,
  }
end

-- The step at t.cursor's record in t.step_ticks (the run's timeline, task_journal): its
-- type, start and end tick, failed or not and why (`failed`: the reason; nil: done), where it acted
-- (the step's own x, y) and with what (item, count), where she stood at its end and the tiles she
-- walked during it (activity.walked since `walked_from`, nil: not known); earlier: the start, ticks
-- and tiles of its stretches before a wait gave her away (task_pool_ensure_step.note_stretch).
local function step_record(t, step, start_tick, walked_from, failed)
  t.step_ticks = t.step_ticks or {}
  local e = {
    type = step.type,
    start = start_tick,
    done = game.tick,
    failed = failed ~= nil or nil,
    error = failed,
    x = step.x,
    y = step.y,
    item = step.item,
    count = step.count,
    earlier = t.earlier,
  }
  t.earlier = nil
  if walked_from then -- (a record made again mid-step counts from 0: never below)
    e.walked = math.max(0, math.floor((activity.walked(t.cid) - walked_from) * 10 + 0.5) / 10)
  end
  local body = u.body(t.cid)
  if body then
    e.at = { math.floor(body.position.x * 10) / 10, math.floor(body.position.y * 10) / 10 }
  end
  t.step_ticks[t.cursor] = e
end

-- A step of an active task failed. An optional step (step.optional = true -- one
-- pick-up of a list, where one entity not found must not leave the rest standing) is
-- recorded in t.step_errors and the task goes on with its next step (done after the
-- last); any other step fails the task. The per-step state a failed step leaves in the
-- task's shared ctx is cleared (clear_ensure_ctx), as a step's success clears it --
-- else the next ensure_item step would run on the stale stack (independent review);
-- its step_ticks entry is written with failed = true and the reason; a passed fuel / insert step's
-- need is recomputed for the steps ahead (task_stock.step_passed). The caller clears the
-- companion's active step.
-- @param start_tick the tick the step started (active.step_start_tick), for step_ticks
-- @param cause the failure in fields (step_cause.lua), nil when none is known
local function step_failed(task_id, reason, start_tick, walked_from, cause)
  local t = storage.tasks[task_id]
  if not t or t.status ~= "active" then
    return
  end
  local step = t.steps[t.cursor]
  reason = given(reason, "a step failed (" .. tostring(step and step.type) .. ")")
  if step and step.optional then
    t.step_errors = t.step_errors or {}
    t.step_errors[#t.step_errors + 1] = { step = t.cursor, error = reason, cause = cause }
    Gathered.hand_over(t) -- (the step ended: what it gathered to the steps ahead)
    clear_ensure_ctx(t)
    step_record(t, step, start_tick, walked_from, reason)
    t.cursor = t.cursor + 1
    stock.step_passed(t, step)
    if t.cursor > #t.steps then
      complete_task(task_id)
    end
  else
    if step then
      step_record(t, step, start_tick, walked_from, reason)
    end
    fail_task(task_id, reason, cause)
  end
end

-- (the task's stock and needs, for those who hold the ledger)
M.derive_needs = step_needs.derive
M.reserve_needs = stock.reserve
M.consume = stock.consume
M.step_passed = stock.step_passed
M.required_missing = stock.required_missing
M.unreserve = stock.unreserve
M.clear_ensure_ctx = clear_ensure_ctx
M.fail_task = fail_task
M.cancel_task = cancel_task
M.complete_task = complete_task
M.step_failed = step_failed
M.step_record = step_record

return M

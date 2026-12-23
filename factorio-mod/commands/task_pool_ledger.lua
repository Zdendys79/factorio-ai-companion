-- AI Companion -- task pool needs derivation + reservation ledger (2026-07-12 split
-- out of task_pool.lua, which had grown to 1015 lines). This is the one piece of that
-- file that is genuinely self-contained: computing what a task's steps need, claiming
-- shared inventory stock against those needs, and releasing/finalizing a task once it
-- fails or completes. Everything else (step readiness/target-position, the 9 step
-- executors, the scheduler tick) stays in task_pool.lua, which requires this module
-- and calls into it for the functions below.

local u = require("commands.init")
local R = require("commands.reservations")
local priority = require("commands.priority")
local build_plan = require("commands.build_plan")
local rail_parts = require("commands.rail_parts")
local events = require("commands.events")
local activity = require("commands.activity")
local journal = require("commands.task_journal")
local Hold = require("commands.controller_hold")
local recall = require("commands.home_recall")
local Gathered = require("commands.task_pool_ensure_gathered")
local ArmsKept = require("commands.arms_kept")

local M = {}

-- ---- needs derivation + reservation ledger ----

-- A lay step's part of derive_needs.
-- (a run of belt pieces, task_pool_lay.lua: every piece, as place steps, for
-- "places" -- task_ready compares the cumulative reservation, which a laid piece
-- stays in; else the pieces not yet laid -- the steps ahead against the task's
-- unused reservation, which a laid piece left; at submit none is laid yet)
local function add_lay_needs(needs, s, mode)
  for j = (mode == "places") and 1 or ((s.laid or 0) + 1), #(s.pieces or {}) do
    local e = s.pieces[j].entity
    needs[e] = (needs[e] or 0) + 1
  end
end

-- The item a placing step puts down and how many, or nil: a place, a replace (its NEW
-- building's item -- the OLD one comes back to her, not needed; a rail by its placing item --
-- rail_parts.item_of) and a swap_belt (its belt's last tile; the chest comes back to her).
local function placed_item(s)
  if s.type == "place" or s.type == "replace" then
    return rail_parts.item_of(s.entity)
  elseif s.type == "swap_belt" then
    return s.belt, 1
  end
  return nil
end

-- One step's part of derive_needs (its modes there): added into `needs` in place.
local function add_step_needs(needs, s, mode)
  local placed, count = placed_item(s)
  if placed then
    needs[placed] = (needs[placed] or 0) + count
  elseif s.type == "lay" then
    add_lay_needs(needs, s, mode)
  elseif
    (s.type == "fuel" or s.type == "insert")
    and mode ~= "places"
    and not (mode == "required" and s.optional)
  then
    needs[s.item] = (needs[s.item] or 0) + (s.count or 1)
  elseif s.type == "remove" then
    local item, n = rail_parts.item_of(s.entity)
    needs[item] = (needs[item] or 0) - n
  end
end

-- "remove" steps (2026-07-07, coal_pair upgrade task) SUPPLY an item the task's
-- OWN later "place" steps then consume (e.g. picking up the 2 existing coal_pair
-- drills before repositioning them) -- netted against place/fuel demand here so
-- a task that fully supplies its own materials doesn't show a needs deficit for
-- items it was never actually short on. Without this, such a task would never
-- become "ready" (task_ready() compares the place / remove steps' needs so far with
-- the reservation) and its own remove
-- steps -- the very thing that would supply what it "needs" -- could never run:
-- a real catch-22, not just an inefficiency.
--
-- upto (2026-07-10, root-caused via live get_diag()/task_status() polling,
-- "upgrade_iron_furnace task-pool stall" -- NOT the earlier, already-fixed
-- concurrent-submission race): defaults to the WHOLE step list (unchanged caller
-- behavior for submit_task/refresh_needs' own reservation bookkeeping), but
-- task_ready() below passes t.cursor to get only the needs of steps executed SO
-- FAR (1..cursor) -- see that function's own comment for why this distinction is
-- the actual fix.
--
-- mode (0.16.173): nil -- every step (the reservation bookkeeping: an optional fill's
-- item is reserved for it too); "required" -- an OPTIONAL fuel / insert step (a build
-- plan's fills) left out (required_missing: the upkeep need not hold coal back for it);
-- "places" -- only the place / remove steps (task_ready: their entities' cumulative
-- count against the cumulative reservation; a fuel / insert step is judged by its own
-- unused reservation instead -- one that put in less than its count left the
-- cumulative sums apart, review).
local function derive_needs(steps, upto, mode)
  local needs = {}
  -- min()'d against #steps (defensive, 2026-07-10): task_ready() passes t.cursor,
  -- which SHOULD never exceed #steps while a task is still "active" (M.tick()
  -- calls complete_task() the moment cursor advances past the last step) -- but
  -- indexing steps[i] out of range would silently return nil and crash the very
  -- next line (s.type) rather than degrade gracefully, so this costs nothing and
  -- removes that risk entirely regardless of whether the invariant ever holds.
  for i = 1, math.min(upto or #steps, #steps) do
    add_step_needs(needs, steps[i], mode)
  end
  for item, count in pairs(needs) do
    if count <= 0 then
      needs[item] = nil
    end
  end
  return needs
end

local own_unused = R.own_unused

-- A task's step used up `n` of `item` (a fuel step's coal, a place step's entity): it
-- leaves the shared reservations at once (review: a task's used items stayed reserved
-- until it ended, so upkeep / ensure_item saw less free than she held). t.reserved stays
-- cumulative -- task_ready compares it with the place / remove steps' needs so far, and
-- a fuel / insert step with its own unused part (t.reserved - t.consumed, 0.16.173) --
-- and t.consumed records what release_reservations must not release twice.
function M.consume(t, item, n)
  if not item or not n or n <= 0 then
    return
  end
  t.consumed = t.consumed or {}
  local take = math.min(n, own_unused(t, item))
  if take > 0 then
    R.add(t.cid, item, -take)
    t.consumed[item] = (t.consumed[item] or 0) + take
  end
end

local function release_reservations(t)
  for item in pairs(t.reserved or {}) do
    R.add(t.cid, item, -own_unused(t, item))
  end
  Gathered.release(t)
  t.reserved = {}
  t.consumed = {}
  -- reservation_epoch (2026-07-09, root-caused via careful live log re-analysis, task
  -- pool investigation): refresh_needs() below only re-checks a task's needs when
  -- THAT COMPANION's raw inventory total changes -- it has no way to notice that a
  -- DIFFERENT task's release_reservations() call just freed up stock in the shared
  -- storage.reserved pool. Live-caught: task 1 (coal_pair) held a reservation on
  -- burner-mining-drill while task 2 (iron_drill_upgrade) was submitted concurrently
  -- with an outstanding need for the SAME item; by the time task 1 completed and
  -- released its reservation, the companion's inventory total had ALREADY stopped
  -- changing (a freshly-crafted drill sat idle in inventory, nothing else moved
  -- afterward) -- so refresh_needs() never re-evaluated task 2's needs again, even
  -- though the reservation blocking it had long since cleared, and the task sat
  -- "active" forever with a perfectly available drill sitting unused in inventory
  -- (confirmed live: episode's final inventory dump showed burner-mining-drill=1).
  -- A global epoch counter, bumped on every release, lets refresh_needs() detect
  -- "some reservation freed up, worth re-checking every pending task" independent of
  -- whether inventory itself moved this tick.
  storage.reservation_epoch = (storage.reservation_epoch or 0) + 1
end

-- The stock owners task `t` (id `task_id`) names that no other open task of its helper names
-- (a build lends one owner's stock to every task it submits: build_stock_keep.build_on_stock).
local function sole_owners(task_id, t)
  local out = {}
  for _, owner in ipairs(t.stock_owners or {}) do
    local shared = false
    for other_id, o in pairs(storage.tasks) do
      if other_id ~= task_id and o.cid == t.cid and o.status == "active" then
        for _, name in ipairs(o.stock_owners or {}) do
          shared = shared or name == owner
        end
      end
    end
    if not shared then
      out[#out + 1] = owner
    end
  end
  return out
end

-- What an ended task held released: its reservations, and the holds of the fetched stocks
-- only it took over or borrowed (controller_hold.release_owners: the rest is surplus now, P8).
local function release_ended(task_id, t)
  release_reservations(t)
  Hold.release_owners(t.cid, sole_owners(task_id, t), task_id, t.created_tick or 0)
end

local function fail_task(task_id, reason)
  local t = storage.tasks[task_id]
  if not t or t.status ~= "active" then
    return
  end
  release_ended(task_id, t)
  t.status = "failed"
  t.error = reason
  -- done_tick (2026-07-28, action-timing instrumentation): the tick this task
  -- reached a terminal state, whether by failure or success (see complete_task
  -- below) -- lets Python compute a whole-task wall duration (done_tick -
  -- created_tick) alongside the finer per-step breakdown in step_ticks.
  t.done_tick = game.tick
  journal.add(task_id, t)
  u.log_error(string.format("task %d failed: %s", task_id, tostring(reason)), "task_pool")
  events.emit({
    kind = "task",
    id = task_id,
    cid = t.cid,
    status = "failed",
    error = tostring(reason),
  })
end

-- A task withdrawn by its own submitter (the mod's upkeep, commands/upkeep.lua: the need
-- went away or a bigger one replaced it) -- like fail_task, but status "cancelled" and
-- not an error (review: the cancellations filled the 50-entry error ring and pushed the
-- real errors out of view).
local function cancel_task(task_id, reason)
  local t = storage.tasks[task_id]
  if not t or t.status ~= "active" then
    return
  end
  release_ended(task_id, t)
  t.status = "cancelled"
  t.error = reason
  t.done_tick = game.tick
  journal.add(task_id, t)
  events.emit({
    kind = "task",
    id = task_id,
    cid = t.cid,
    status = "cancelled",
    error = reason and tostring(reason) or nil,
  })
end

local function complete_task(task_id)
  local t = storage.tasks[task_id]
  if not t or t.status ~= "active" then
    return
  end
  release_ended(task_id, t)
  t.status = "done"
  t.done_tick = game.tick
  journal.add(task_id, t)
  events.emit({ kind = "task", id = task_id, cid = t.cid, status = "done" })
end

-- What companion `cid` (record `c`) can reserve of `needs` (item -> count) from her
-- inventory, reserved now: (reserved item -> count, still needed item -> count). Only what is
-- genuinely UNCLAIMED by another active task can be reserved (Zdendys: "it calculates what
-- it needs... it must not count amounts already reserved").
local function reserve_needs(cid, c, needs, steps)
  local inv = c.entity.get_main_inventory()
  local reserved, remaining = {}, {}
  for item, count in pairs(needs) do
    -- (her own arms are no task's: arms_kept.givable)
    local free = math.max(0, inv.get_item_count(item) - R.get(cid, item))
    local available = ArmsKept.givable(c, item, free, steps)
    local take = math.min(available, count)
    if take > 0 then
      R.add(cid, item, take)
      reserved[item] = take
    end
    if take < count then
      remaining[item] = count - take
    end
  end
  return reserved, remaining
end

-- Whether task `t` may pass to another helper (P2, P25: an idle helper gets the next build):
-- a team task given to no body in particular (t.shared), not started (its first step never
-- ran, nothing placed) and holding no reservation -- nothing of it lies in its helper's hands --
-- or, its helper called home or stranded (home_recall.away), nothing of it placed.
function M.movable(task_id, t)
  if not (t.status == "active" and t.shared and t.cursor == 1) then
    return false
  end
  if next(t.placed or {}) then
    return false
  end
  -- (her helper called home or stranded: what she holds of it, and a step begun and held by her
  -- fight, go with the task -- reserved anew from the partner, M.move_task)
  if not recall.away(t.cid) and (next(t.reserved or {}) or next(t.step_ticks or {})) then
    return false
  end
  local active = storage.active_step and storage.active_step[t.cid]
  return not (active and active.task_id == task_id)
end

-- Task `task_id` passed to companion `cid` (M.movable checked by the caller): its needs
-- reserved anew from her inventory. Returns whether it moved.
function M.move_task(task_id, cid)
  local t = storage.tasks[task_id]
  local c = u.get_companion(cid)
  if not (t and c) then
    return false
  end
  release_reservations(t)
  if storage.held_step and storage.held_step[t.cid] == task_id then
    storage.held_step[t.cid] = nil -- (the fight's hold of her step stays hers, not the task's)
  end
  Hold.move_owners(t.cid, cid, sole_owners(task_id, t))
  t.cid = cid
  t.reserved, t.needs = reserve_needs(cid, c, derive_needs(t.steps), t.steps)
  t.consumed = {}
  -- (no event: the mod's events end a job on the Python side, and the task goes on)
  t.moves = (t.moves or 0) + 1
  u.log_error(string.format("task %d passed to helper #%d (an idle helper)", task_id, cid), "task_moved")
  return true
end

-- Submit a new task_list under a fresh task_id (2026-07-07 design). `steps` is a
-- plain Lua array (already decoded from the caller's JSON via helpers.json_to_table).
-- `kind` (commands/priority.lua: build / relocate / dismantle, default build) gives
-- the task its base priority -- the scheduler runs the step with the highest
-- priority raised by nearness. The mod's own upkeep (commands/upkeep.lua) submits
-- kind "upkeep" with its computed priority `p` (not open to /fac_task_submit). A build
-- request may carry its own `p` (already validated by priority.build_request).
function M.submit_task(cid, steps, kind, p)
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

  local task_reserved, remaining_needs = reserve_needs(cid, c, derive_needs(steps), steps)

  local task_id = storage.next_task_id
  storage.next_task_id = task_id + 1
  storage.tasks[task_id] = {
    cid = cid,
    steps = steps,
    cursor = 1,
    ctx = {},
    reserved = task_reserved,
    needs = remaining_needs,
    status = "active",
    kind = kind,
    priority = base,
    created_tick = game.tick,
    -- step_ticks (2026-07-28, action-timing instrumentation): populated by
    -- task_pool.lua's M.tick at each cursor advance -- {[step_index] =
    -- {type=.., start=.., done=..}} -- see that file's own comment for the
    -- exact capture points. Starts empty; a step that never completes (task
    -- aborted mid-step) simply never gets an entry, same "absence means
    -- unresolved" convention Python's own -1/NaN padding already uses.
    step_ticks = {},
    -- what its place steps put down, [{entity, x, y}] at the real positions
    -- (task_pool.lua's building state; commands/build_plan.lua M.placed)
    placed = {},
  }
  return { task_id = task_id, needs = remaining_needs, kind = kind, priority = base }
end

function M.get_task_status(task_id)
  local t = storage.tasks[task_id]
  if not t then
    return { active = false }
  end
  return {
    active = t.status == "active",
    status = t.status,
    error = t.error,
    cursor = t.cursor,
    -- the type of the step at the cursor: the one running, the one a failed task
    -- failed on, the one a cancelled task stopped in (nil once every step is done) --
    -- a controller tells a spot that does not work from parts it could not gather
    cursor_type = (t.steps[t.cursor] or {}).type,
    -- the lane check's refusal of the step at the cursor, {x, y, lane, has, brings}
    -- (lane_check.lua: the request is planned again; nil: none)
    lane = (t.steps[t.cursor] or {}).lane_refusal,
    total_steps = #t.steps,
    needs = t.needs,
    ctx = t.ctx, -- px/py/sx/sy/dir: useful for diagnosing placement failures externally
    -- Action-timing instrumentation (2026-07-28): created_tick already existed
    -- (used internally) but was never returned to callers before; done_tick/
    -- step_ticks are new. All three are nil-safe for a task created before a
    -- mid-save mod upgrade (storage.tasks is never pruned) -- a caller reading
    -- an old record simply sees created_tick=nil/done_tick=nil/step_ticks=nil
    -- rather than an error.
    created_tick = t.created_tick,
    done_tick = t.done_tick,
    step_ticks = t.step_ticks,
    -- its kind and base priority (commands/priority.lua; nil: a task from an older save)
    kind = t.kind,
    priority = t.priority,
    -- the optional steps that failed, [{step = index, error = reason}] (step_failed;
    -- nil: none failed, or a task from an older save)
    step_errors = t.step_errors,
    -- a build plan's name (commands/build_plan.lua; nil: a plain step list)
    name = t.name,
    -- the pieces its place steps put down, [{entity, x, y}] at their real positions (a
    -- task that did not finish: what to pick up again; nil: a task from an older save)
    placed = build_plan.placed(t),
    -- what the steps moved, [{step = index, ...}] (a fill's inserted / item / into, a
    -- take_out's extracted / item;
    -- nil: none, or a task from an older save)
    step_results = t.step_results,
  }
end

-- An ensure_item step ended (done, or an optional one failed): the per-step state it
-- left in the task's shared ctx cleared -- its ensure stack (left as {} the next
-- ensure_item step ran on an empty stack, crashing every tick), its smelt wait (a stale
-- deadline made a later step for the same item skip its own wait) and its fetch books
-- (task_pool_fetch: a later step judges the places afresh -- a refilled furnace stayed
-- "tried"). One place for both ends (0.16.173 review: a failed optional ensure, now in
-- every plan's fills, kept its fetch books). The gather attempts and the wood chop count and
-- its bound (gather_attempts, wood_chop_count, wood_chop_max) and the last search's reason
-- (gather_none_why) are cleared too (0.16.187): each
-- ensure step gets its own bound -- a plan ensures each part twice (before and after its
-- removals), and the second pass had only what the first left of the attempts (factorio-ai
-- STATUS item 8h). The trees found unreachable (wood_tried) stay excluded for the whole task.
local function clear_ensure_ctx(t)
  t.ctx.ensure_stack = nil
  t.ctx.ensure_since = nil
  t.ctx.gather_attempts, t.ctx.wood_chop_count, t.ctx.wood_chop_max = nil, nil, nil
  t.ctx.gather_none_why = nil
  t.ctx.smelt_wait_deadline, t.ctx.raw_wait_deadline = nil, nil
  t.ctx.room_wait_deadline = nil
  t.ctx.fetch, t.ctx.fetch_tried, t.ctx.fetch_next_scan = nil, nil, nil
  t.ctx.fetch_misses, t.ctx.fetch_missed, t.ctx.fetch_walled_in = nil, nil, nil
  t.ctx.fetch_noroom_logged = nil
end

-- The step at t.cursor's record in t.step_ticks (the run's timeline, task_journal): its
-- type, start and end tick, failed or not, where it acted (the step's own x, y), where she
-- stood at its end and the tiles she walked during it (activity.walked since
-- `walked_from`, nil: not known).
local function step_record(t, step, start_tick, walked_from, failed)
  t.step_ticks = t.step_ticks or {}
  local e = {
    type = step.type,
    start = start_tick,
    done = game.tick,
    failed = failed or nil,
    x = step.x,
    y = step.y,
  }
  if walked_from then -- (a record made again mid-step counts from 0: never below)
    e.walked = math.max(0, math.floor((activity.walked(t.cid) - walked_from) * 10 + 0.5) / 10)
  end
  local c = storage.companions and storage.companions[t.cid]
  if c and c.entity and c.entity.valid then
    e.at = { math.floor(c.entity.position.x * 10) / 10, math.floor(c.entity.position.y * 10) / 10 }
  end
  t.step_ticks[t.cursor] = e
end

-- A step of an active task failed. An optional step (step.optional = true -- one
-- pick-up of a list, where one entity not found must not leave the rest standing) is
-- recorded in t.step_errors and the task goes on with its next step (done after the
-- last); any other step fails the task. The per-step state a failed step leaves in the
-- task's shared ctx is cleared (clear_ensure_ctx), as a step's success clears it --
-- else the next ensure_item step would run on the stale stack (independent review);
-- its step_ticks entry is written with failed = true; a passed fuel / insert step's
-- need is recomputed for the steps ahead (step_passed, 0.16.173). The caller clears the
-- companion's active step.
-- @param start_tick the tick the step started (active.step_start_tick), for step_ticks
local function step_failed(task_id, reason, start_tick, walked_from)
  local t = storage.tasks[task_id]
  if not t or t.status ~= "active" then
    return
  end
  local step = t.steps[t.cursor]
  if step and step.optional then
    t.step_errors = t.step_errors or {}
    t.step_errors[#t.step_errors + 1] = { step = t.cursor, error = tostring(reason) }
    Gathered.hand_over(t) -- (the step ended: what it gathered to the steps ahead)
    clear_ensure_ctx(t)
    step_record(t, step, start_tick, walked_from, true)
    t.cursor = t.cursor + 1
    M.step_passed(t, step)
    if t.cursor > #t.steps then
      complete_task(task_id)
    end
  else
    if step then
      step_record(t, step, start_tick, walked_from, true)
    end
    fail_task(task_id, reason)
  end
end

-- What of `item` the task `t` may use of the `held` she holds: her task's own unused
-- reservation and what no other task reserved (as task_pool_ensure_item's held(); the
-- fuel and insert steps -- an optional one runs without its full reservation since
-- 0.16.173 and must not take another task's). An optional step may use the task's whole
-- own reservation, also what a required step after it would need -- no plan has one
-- (its fills come last); when the reservations exceed what she holds, the other tasks'
-- go first.
local function free_count(t, item, held)
  local own = own_unused(t, item)
  local others = math.max(0, R.get(t.cid, item) - own)
  return held - others, others
end

-- What of `item` the step of task `t` (a pseudo-task {cid} for a command's fill) may give
-- away of the `held` companion `c` holds: free_count less her own arms (arms_kept.givable --
-- the insert, fuel, fill and module steps and the machine commands ask it; her own stand asks
-- free_count, its turret hers). Returns (count, reserved by other tasks).
local function givable_count(t, c, item, held)
  local free, others = free_count(t, item, held)
  return ArmsKept.givable(c, item, math.max(0, free), t.steps), others
end

-- The steps of `t` from its cursor on (what is still ahead).
local function steps_ahead(t)
  local out = {}
  for i = t.cursor, #t.steps do
    out[#out + 1] = t.steps[i]
  end
  return out
end

-- A fuel / insert step was passed (done, or an optional one failed; t.cursor already
-- on the next step): the task's need of its item recomputed from the steps still
-- ahead, its own unused reservation covering them first; a reservation the steps ahead
-- no longer need is released (0.16.173 review: an optional insert run with what she
-- had left its deficit standing -- it kept reserving newly mined items, held the
-- upkeep's coal back and was reported as a need after the step had run).
local function step_passed(t, step)
  if not step or (step.type ~= "fuel" and step.type ~= "insert") or not step.item then
    return
  end
  local item = step.item
  local ahead = derive_needs(steps_ahead(t))[item] or 0
  local own = own_unused(t, item)
  if own > ahead then
    M.consume(t, item, own - ahead)
    -- (freed while it stays in her inventory: the other tasks' needs are looked at again
    -- -- refresh_needs, as release_reservations does; review)
    storage.reservation_epoch = (storage.reservation_epoch or 0) + 1
    own = ahead
  end
  local deficit = math.max(0, ahead - own)
  t.needs = t.needs or {}
  t.needs[item] = deficit > 0 and deficit or nil
end

-- How much more of `item` the steps still ahead that are NOT optional need than the task's
-- own unused reservation holds -- what it waits for (a fill does not: the upkeep need not
-- hold its coal back for it; 0.16.173 reviews -- a task whose required step was covered and
-- only its fill short held the upkeep's coal back too).
local function required_missing(t, item)
  local own = own_unused(t, item)
  return math.max(0, (derive_needs(steps_ahead(t), nil, "required")[item] or 0) - own)
end

-- Up to `n` of task `t`'s own unused reservation of `item` given back to her free stock and
-- owed again as its need (a short task lends what it cannot use yet to a burner about to go
-- dry -- task_pool_claims.lend); the others look again (reservation_epoch). Returns how many.
local function unreserve(t, item, n)
  local own = own_unused(t, item)
  local back = math.min(own, math.max(0, n))
  if back <= 0 then
    return 0
  end
  t.reserved[item] = t.reserved[item] - back
  R.add(t.cid, item, -back)
  t.needs = t.needs or {}
  t.needs[item] = (t.needs[item] or 0) + back
  storage.reservation_epoch = (storage.reservation_epoch or 0) + 1
  return back
end

M.derive_needs = derive_needs
M.clear_ensure_ctx = clear_ensure_ctx
M.free_count = free_count
M.givable_count = givable_count
M.step_passed = step_passed
M.required_missing = required_missing
M.unreserve = unreserve
M.fail_task = fail_task
M.cancel_task = cancel_task
M.complete_task = complete_task
M.step_failed = step_failed
M.step_record = step_record

return M

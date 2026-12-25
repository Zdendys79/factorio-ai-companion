-- The task pool's ledger: what a task's steps need, what of her stock is reserved for it, and a
-- task's start and end (submitted, failed, cancelled, done), with its status for the submitter.
-- Every reservation is booked here (reserve_needs, consume, unreserve, the release at the end) but
-- what a running step gathers (task_pool_ensure_gathered.lua); which tasks are open:
-- commands/task_book.lua, told by this module alone.

local u = require("commands.init")
local R = require("commands.reservations")
local priority = require("commands.priority")
local build_plan = require("commands.build_plan")
local rail_parts = require("commands.rail_parts")
local events = require("commands.events")
local activity = require("commands.activity")
local journal = require("commands.task_journal")
local Hold = require("commands.controller_hold")
local task_book = require("commands.task_book")
local recall = require("commands.home_recall")
local Gathered = require("commands.task_pool_ensure_gathered")
local LeftCraft = require("commands.task_pool_left_craft")
local Free = require("commands.free_stock")

local M = {}

-- ---- needs derivation + reservation ledger ----

-- `n` more of `item` owed by the steps so far in `needs` (derive_needs: `now` the running balance --
-- a negative `n` is what a step brings back --, `most` the highest it stood at, above 0).
local function owe(needs, item, n)
  local now = (needs.now[item] or 0) + n
  needs.now[item] = now
  if now > (needs.most[item] or 0) then
    needs.most[item] = now
  end
end

-- A lay step's part of derive_needs.
-- (a run of belt pieces, task_pool_lay.lua: every piece, as place steps, for
-- "places" -- task_ready compares the cumulative reservation, which a laid piece
-- stays in; else the pieces not yet laid -- the steps ahead against the task's
-- unused reservation, which a laid piece left; at submit none is laid yet)
local function add_lay_needs(needs, s, mode)
  for j = (mode == "places") and 1 or ((s.laid or 0) + 1), #(s.pieces or {}) do
    owe(needs, s.pieces[j].entity, 1)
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

-- What of `count` of `item` the takes before a step (`taken`: item -> count left) do not bring.
local function beyond_takes(taken, item, count)
  local brought = math.min(taken[item] or 0, count)
  taken[item] = (taken[item] or 0) - brought
  return count - brought
end

-- Whether `s` is a fuel / insert step whose item counts as a need in derive_needs' `mode`.
local function counts_fill(s, mode)
  return (s.type == "fuel" or s.type == "insert")
    and mode ~= "places"
    and not (mode == "required" and s.optional)
end

-- One step's part of derive_needs (its modes there): added into `needs` in place; `taken`: what the
-- take_out steps before it bring.
local function add_step_needs(needs, s, mode, taken)
  local placed, count = placed_item(s)
  if placed then
    owe(needs, placed, count)
  elseif s.type == "lay" then
    add_lay_needs(needs, s, mode)
  elseif counts_fill(s, mode) then
    owe(needs, s.item, beyond_takes(taken, s.item, s.count or 1))
  elseif s.type == "take_out" then
    taken[s.item] = (taken[s.item] or 0) + (s.count or 1)
  elseif s.type == "remove" then
    local item, n = rail_parts.item_of(s.entity)
    owe(needs, item, -n)
  end
end

-- What the steps 1..`upto` (default: all) take out of her inventory, item -> count. What the list
-- itself brings is no need, else she would hoard for it before it runs: a "remove" step's pick-up is
-- netted off the places after it, never off one before it (the most the list owes at any step: a
-- chest put down first and two lifted later still need that first chest), a "take_out" off the fuel /
-- insert steps after it (what it brought is the task's from then on: step_passed).
-- mode: nil -- every step (the reservation bookkeeping: an optional fill's item is reserved for it
-- too); "required" -- an OPTIONAL fuel / insert step (a build plan's fills) left out
-- (required_missing: the upkeep need not hold coal back for it); "places" -- only the place / remove
-- steps (task_ready: their entities' cumulative count against the cumulative reservation; a fuel /
-- insert step is judged by its own unused reservation, as one that put in less than its count left
-- the cumulative sums apart).
local function derive_needs(steps, upto, mode)
  local needs, taken = { now = {}, most = {} }, {}
  -- (a cursor past the last step counts them all)
  for i = 1, math.min(upto or #steps, #steps) do
    add_step_needs(needs, steps[i], mode, taken)
  end
  return needs.most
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
  M.consume(t, rail_parts.item_of(piece.name))
  M.record_piece(t, piece, adopted)
end

local function release_reservations(t)
  for item in pairs(t.reserved or {}) do
    R.add(t.cid, item, -own_unused(t, item))
  end
  t.needs = Gathered.open_needs(t) -- (an ended task's status names what it still lacked)
  Gathered.release(t)
  t.reserved = {}
  t.consumed = {}
  -- (bumped on every release: what one task frees may be what another waits for, while her
  -- inventory does not change at all -- task_pool_needs.refresh looks at every need again)
  R.look_again()
end

-- The stock owners task `t` (id `task_id`) names that no other open task of its helper names
-- (a build may lend one owner's stock to every task it submits).
local function sole_owners(task_id, t)
  local out = {}
  for _, owner in ipairs(t.stock_owners or {}) do
    local shared = false
    for other_id, o in task_book.open_of(t.cid) do
      if other_id ~= task_id then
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

-- An open task's one end, `status` "done", "failed" or "cancelled" with its `reason` in words and its
-- `cause` in fields (step_cause.lua; nil: none known): what it held
-- is released -- its reservations, and the holds of the fetched stocks only it took over or
-- borrowed (controller_hold.release_owners: the rest is surplus now, P8) --, then it is written
-- into the journal and the book and told as an event. Whether it was open.
local function end_task(task_id, status, reason, cause)
  local t = storage.tasks[task_id]
  if not t or t.status ~= "active" then
    return false
  end
  release_reservations(t)
  Hold.release_owners(t.cid, sole_owners(task_id, t), task_id, t.created_tick or 0)
  t.status, t.error, t.cause, t.done_tick = status, reason, cause, game.tick
  journal.add(task_id, t)
  task_book.ended(task_id, t)
  events.emit({
    kind = "task",
    id = task_id,
    cid = t.cid,
    status = status,
    error = reason and tostring(reason) or nil,
    cause = cause,
  })
  return true
end

local function fail_task(task_id, reason, cause)
  if end_task(task_id, "failed", reason, cause) then
    u.log_error(string.format("task %d failed: %s", task_id, tostring(reason)), "task_pool")
  end
end

-- A task withdrawn by its own submitter (the mod's upkeep, commands/upkeep.lua: the need went away
-- or a bigger one replaced it; /fac_task_cancel): no error, so it is not in the error ring.
local function cancel_task(task_id, reason)
  end_task(task_id, "cancelled", reason)
end

local function complete_task(task_id)
  end_task(task_id, "done")
end

-- What task `t` can reserve of `needs` (item -> count) from the inventory of its companion (record
-- `c`), reserved now: (reserved item -> count, still needed item -> count). Only what is
-- genuinely UNCLAIMED by another active task and no stock of another build can be reserved
-- (free_stock.reservable; Zdendys: "it calculates what it needs... it must not count amounts
-- already reserved").
local function reserve_needs(t, c, needs)
  local reserved, remaining = {}, {}
  for item, count in pairs(needs) do
    local take = math.min(Free.reservable(t, c, item), count)
    if take > 0 then
      R.add(t.cid, item, take)
      reserved[item] = take
    end
    if take < count then
      remaining[item] = count - take
    end
  end
  return reserved, remaining
end

-- Whether anything of task `t` lies in its helper's hands: reserved, got by its step, a craft of it in her
-- crafting queue, or a step run.
local function in_hand(task_id, t)
  if LeftCraft.under_way(task_id) then
    return true
  end
  return next(t.reserved or {}) ~= nil or next(t.step_ticks or {}) ~= nil or Gathered.holds_any(t)
end

-- Whether task `t` may pass to another helper (P2, P25: an idle helper gets the next build):
-- a team task given to no body in particular (t.shared), not started (its first step never
-- ran, nothing placed) and nothing of it in its helper's hands (in_hand) -- or, its helper called
-- home or stranded (home_recall.away) or passing it over for a call (task_book.passed_over), nothing
-- of it placed; a task moves at most once in its life.
function M.movable(task_id, t)
  if not (t.status == "active" and t.shared and t.cursor == 1 and (t.moves or 0) == 0) then
    return false
  end
  if next(t.placed or {}) then
    return false
  end
  -- (her helper called home or stranded: a step begun and held by her fight goes with the task --
  -- its needs reserved anew from the partner, M.move_task)
  if in_hand(task_id, t) and not (recall.away(t.cid) or task_book.passed_over(t)) then
    return false
  end
  local active = storage.active_step and storage.active_step[t.cid]
  return not (active and active.task_id == task_id)
end

-- Task `task_id` passed to companion `cid` (M.movable checked by the caller): its helper's
-- reservations freed and the controller's holds of its stock moved to the new helper (the old
-- helper's parts of it are then surplus, put away into the stores at home, where the new
-- helper's ensure finds them: upkeep_surplus, task_pool_fetch), its ensure state (the old
-- helper's resolution of her own inventory) dropped, its needs reserved anew from the new
-- helper's inventory. Returns whether it moved.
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
  if t.ctx then
    M.clear_ensure_ctx(t) -- (defined below)
  end
  task_book.taken_up(t) -- (the new helper has not looked at its items yet)
  t.cid = cid
  t.reserved, t.needs = reserve_needs(t, c, derive_needs(t.steps))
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
-- `claim`: what gives the task a right to stock the controller holds, known before its needs are
-- reserved -- {stock_owners: the fetched stocks it takes over or borrows (controller_hold); comes_first,
-- dry_tick: the burner it feeds (upkeep_need); given_tick: the tick the build ages from
-- (priority.task_aged; nil: from its own submit)}.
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
    created_tick = game.tick,
    given_tick = claim.given_tick,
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
  t.reserved, t.needs = reserve_needs(t, c, derive_needs(steps))
  storage.tasks[task_id] = t
  task_book.submitted(task_id)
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
    ctx = t.ctx, -- px/py/sx/sy/dir: useful for diagnosing placement failures externally
    -- when it was made and ended, and each step's record (step_record; nil: a task ended long ago)
    created_tick = t.created_tick,
    done_tick = t.done_tick,
    step_ticks = t.step_ticks,
    -- its kind and base priority (commands/priority.lua)
    kind = t.kind,
    priority = t.priority,
    -- the optional steps that failed, [{step = index, error = reason, cause}] (step_failed;
    -- nil: none failed)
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

-- An ensure_item step ended (done, or an optional one failed): the per-step state it
-- left in the task's shared ctx cleared -- its ensure stack (left as {} the next
-- ensure_item step ran on an empty stack, crashing every tick), its smelt wait (a stale
-- deadline made a later step for the same item skip its own wait) and its fetch books
-- (task_pool_fetch: a later step judges the places afresh -- a refilled furnace stayed
-- "tried"). One place for both ends (0.16.173 review: a failed optional ensure, now in
-- every plan's fills, kept its fetch books). The gather attempts and the wood chop count and
-- its bound (gather_attempts, wood_chop_count, wood_chop_max) and the last search's reason
-- (gather_none_why, gather_none_cause) are cleared too (0.16.187): each
-- ensure step gets its own bound -- a plan ensures each part twice (before and after its
-- removals), and the second pass had only what the first left of the attempts (factorio-ai
-- STATUS item 8h). The trees found unreachable (wood_tried) stay excluded for the whole task.
local function clear_ensure_ctx(t)
  t.ctx.ensure_stack = nil
  t.ctx.ensure_since = nil
  t.ctx.gather_attempts, t.ctx.wood_chop_count, t.ctx.wood_chop_max = nil, nil, nil
  t.ctx.gather_none_why, t.ctx.gather_none_cause = nil, nil
  t.ctx.smelt_wait_deadline, t.ctx.raw_wait_deadline = nil, nil
  t.ctx.room_wait_deadline = nil
  t.ctx.fetch, t.ctx.fetch_tried, t.ctx.fetch_next_scan = nil, nil, nil
  t.ctx.fetch_misses, t.ctx.fetch_missed, t.ctx.fetch_walled_in = nil, nil, nil
end

-- The step at t.cursor's record in t.step_ticks (the run's timeline, task_journal): its
-- type, start and end tick, failed or not, where it acted (the step's own x, y), where she
-- stood at its end and the tiles she walked during it (activity.walked since
-- `walked_from`, nil: not known); earlier: the start, ticks and tiles of its stretches before a wait
-- gave her away (task_pool_ensure_step.note_stretch).
local function step_record(t, step, start_tick, walked_from, failed)
  t.step_ticks = t.step_ticks or {}
  local e = {
    type = step.type,
    start = start_tick,
    done = game.tick,
    failed = failed or nil,
    x = step.x,
    y = step.y,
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
-- its step_ticks entry is written with failed = true; a passed fuel / insert step's
-- need is recomputed for the steps ahead (step_passed, 0.16.173). The caller clears the
-- companion's active step.
-- @param start_tick the tick the step started (active.step_start_tick), for step_ticks
-- @param cause the failure in fields (step_cause.lua), nil when none is known
local function step_failed(task_id, reason, start_tick, walked_from, cause)
  local t = storage.tasks[task_id]
  if not t or t.status ~= "active" then
    return
  end
  local step = t.steps[t.cursor]
  if step and step.optional then
    t.step_errors = t.step_errors or {}
    t.step_errors[#t.step_errors + 1] = { step = t.cursor, error = tostring(reason), cause = cause }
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
    fail_task(task_id, reason, cause)
  end
end

-- The steps of `t` from its cursor on (what is still ahead).
local function steps_ahead(t)
  local out = {}
  for i = t.cursor, #t.steps do
    out[#out + 1] = t.steps[i]
  end
  return out
end

-- How much more of `item` the steps still ahead that are NOT optional need than what is
-- the task's own already (free_stock.own_of) -- what it waits for (a fill does not: the upkeep need
-- not hold its coal back for it).
local function required_missing(t, item)
  local ahead = derive_needs(steps_ahead(t), nil, "required")[item] or 0
  return math.max(0, ahead - Free.own_of(t, item))
end

-- What a passed take_out brought (`n` of `item`) is the task's for its steps ahead, at once: no other
-- task's need and no put-away gets it before its insert. What it brought too little of is owed only
-- to a required step ahead -- never made up for an optional one from her other stock.
local function book_taken(t, item, n)
  local ahead = derive_needs(steps_ahead(t))[item] or 0
  local mine = math.min(n, math.max(0, ahead - own_unused(t, item)))
  if mine > 0 then
    R.add(t.cid, item, mine)
    t.reserved[item] = (t.reserved[item] or 0) + mine
  end
  local owed = required_missing(t, item)
  t.needs[item] = owed > 0 and owed or nil
end

-- A fuel / insert step was passed (done, or an optional one failed; t.cursor already
-- on the next step): the task's need of its item recomputed from the steps still
-- ahead, its own unused reservation covering them first; a reservation the steps ahead
-- no longer need is released (0.16.173 review: an optional insert run with what she
-- had left its deficit standing -- it kept reserving newly mined items, held the
-- upkeep's coal back and was reported as a need after the step had run). A take_out's
-- `result` is booked for the steps ahead (book_taken; none: it failed).
local function step_passed(t, step, result)
  if step and step.type == "take_out" then
    book_taken(t, step.item, result and result.extracted or 0)
    return
  end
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
    R.look_again()
    own = ahead
  end
  local deficit = math.max(0, ahead - own)
  t.needs = t.needs or {}
  t.needs[item] = deficit > 0 and deficit or nil
end

-- Up to `n` of what is task `t`'s own of `item` -- its unused reservation first, then what its step
-- got -- given back to her free stock and owed again as its need (a short task lends what it cannot
-- use yet to a burner about to go dry -- task_pool_claims.lend); the others look again
-- (reservations.look_again). Returns how many.
local function unreserve(t, item, n)
  local back = math.min(own_unused(t, item), math.max(0, n))
  if back > 0 then
    t.reserved[item] = t.reserved[item] - back
    R.add(t.cid, item, -back)
    t.needs = t.needs or {}
    t.needs[item] = (t.needs[item] or 0) + back
  end
  back = back + Gathered.give_back(t, item, n - back)
  if back > 0 then
    R.look_again()
  end
  return back
end

M.derive_needs = derive_needs
M.reserve_needs = reserve_needs
M.clear_ensure_ctx = clear_ensure_ctx
M.step_passed = step_passed
M.required_missing = required_missing
M.unreserve = unreserve
M.fail_task = fail_task
M.cancel_task = cancel_task
M.complete_task = complete_task
M.step_failed = step_failed
M.step_record = step_record

return M

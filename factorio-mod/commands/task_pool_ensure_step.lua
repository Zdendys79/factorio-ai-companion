-- The task pool's ensure_item step (task_pool.lua tick; what it does: the engine in
-- task_pool_ensure_item.lua): its bound, its start or next action in the acting state
-- (satisfied, a deeper need pushed, a wait, a gather, craft, fetch or chop), and the poll
-- of that action in the "ensuring" state.
local u = require("commands.init")
local activity = require("commands.activity")
local clearing = require("commands.clearing")
local ledger = require("commands.task_pool_ledger")
local queues = require("commands.queues")
local ensure_item = require("commands.task_pool_ensure_item")
local fetch = require("commands.task_pool_fetch")
local pick = require("commands.task_pool_pick")
local common = require("commands.task_pool_tick_common")
local nearest = require("commands.nearest")
local Gathered = require("commands.task_pool_ensure_gathered")
local LeftCraft = require("commands.task_pool_left_craft")
local task_book = require("commands.task_book")
local step_cause = require("commands.step_cause")
local ArmsKept = require("commands.arms_kept")
local Free = require("commands.free_stock")

local M = {}

-- an ensure_item craft that is overdue waits at most this long for what of it is still queued
local CRAFT_QUEUE_WAIT_TICKS = 1800
-- An ensure_item step ends within this many ticks from its first pick (kept in its task's ctx:
-- a wait it yields and takes up again counts on): each of its gathers, crafts, fetches and
-- waits is bounded, a cycle of them is not (point 3 of the pre-commit checklist). Above its
-- longest healthy sum: two raw waits and a smelt wait (3 x 14400) with their gathers and crafts.
local ENSURE_STEP_MAX_TICKS = 108000
-- a waiting step that gave way is left out of the picks this long (task_book.park)
local WAIT_YIELD_TICKS = 600

-- The tree standing at `pos` (the nearest of those within a tile), or nil.
local function nearest_tree(surface, pos)
  return nearest.closest_in(surface.find_entities_filtered { type = "tree", position = pos, radius = 1 }, pos)
end

-- The timed chop of the tree at the task's wood target begins (its wood counted first).
local function begin_chop(c, active, t)
  active.ensuring_kind = "chop"
  active.chop_st = {}
  active.chop_wood_before = c.entity.get_main_inventory().get_item_count("wood")
  Gathered.start(active, "wood", c.entity.get_main_inventory()) -- (what it fells is the step's)
  active.chop_tree = nearest_tree(c.entity.surface, t.ctx.wood_target)
end

-- What the need on top of the step's stack still lacks, as a cause (step_cause.lua), or nil.
local function top_short(c, t)
  local stack = t.ctx and t.ctx.ensure_stack
  local need = stack and stack[#stack]
  if not (need and need.item and need.count) then
    return nil
  end
  local held = need.own and ArmsKept.for_step(c, need.item, need)
    or c.entity.get_main_inventory().get_item_count(need.item)
  return step_cause.short(need.item, math.max(need.count - held, 0))
end

-- The reason an ensure_item step failed at its bound: its age, its action and the need
-- on top of its stack.
local function timeout_why(active, t)
  local stack = t.ctx and t.ctx.ensure_stack
  local top = stack and stack[#stack]
  local why = string.format(
    "ensure_item not done in %d ticks (state %s, %s; still after %s x%s)",
    game.tick - t.ctx.ensure_since.tick,
    tostring(active.state),
    tostring(active.ensuring_kind),
    top and top.item or "-",
    top and tostring(top.count) or "-"
  )
  return why
end

-- The ensure_item step's start is kept in its task's ctx (ensure_since, by cursor); past
-- ENSURE_STEP_MAX_TICKS -- or its own `max_ticks`, when shorter (a caller's bound: the coal
-- rescue's) -- the step fails, the action it runs stopped. True when it failed.
function M.timed_out(cid, c, active, t, step)
  if not (step and step.type == "ensure_item") then
    return false
  end
  t.ctx = t.ctx or {}
  local since = t.ctx.ensure_since
  if not since or since.cursor ~= t.cursor then
    since = { cursor = t.cursor, tick = active.step_start_tick or game.tick }
    t.ctx.ensure_since = since
  end
  local bound = math.min(ENSURE_STEP_MAX_TICKS, tonumber(step.max_ticks) or ENSURE_STEP_MAX_TICKS)
  if game.tick - t.ctx.ensure_since.tick <= bound then
    return false
  end
  local why, cause = timeout_why(active, t), top_short(c, t)
  common.drop_step(cid, c, active, t)
  u.log_error(why, "task_pool")
  common.fail_step(cid, active, why, cause)
  return true
end

-- What companion `c` has of a `more` step's item (arms_kept.for_step), and on an until_queued step in
-- her crafting queue too (a craft queued is the step's: task_pool_ensure_item.held_counter).
local function had_of(c, step)
  return ArmsKept.for_step(c, step.item, step) + (step.until_queued and queues.queued_of(c, step.item) or 0)
end

-- The count a `more` step asks her to hold: fixed at its first start (step.fixed) and kept across
-- a fight's hold that clears the stack while her crafting queue runs on; on another companion (a
-- task moved to her partner) what was left to make of it, added to what that one has.
local function more_count(c, t, step)
  local fixed = step.fixed
  if fixed and fixed.cid == t.cid then
    return fixed.count
  end
  local left = step.more
  if fixed and u.body(fixed.cid) then
    left = math.max(0, fixed.count - had_of(storage.companions[fixed.cid], step))
  end
  step.fixed = { cid = t.cid, count = had_of(c, step) + left }
  return step.fixed.count
end

-- The step's need stack, made at its first action.
local function init_stack(c, t, step)
  -- (no_pull / raw / no_mine / no_wait / stock / arms / until_queued: the step's options,
  -- task_pool_ensure_item.lua; more = N: the count is what she has of the item when the step
  -- first starts plus N, more_count -- review: a count the controller read earlier made her get
  -- what she burned meanwhile too)
  if not t.ctx.ensure_stack then
    local count = step.count
    if type(step.more) == "number" then
      count = more_count(c, t, step)
    end
    t.ctx.ensure_stack = {
      {
        item = step.item,
        count = count,
        no_pull = step.no_pull or step.carried,
        carried = step.carried,
        raw = step.raw,
        no_mine = step.no_mine,
        no_wait = step.no_wait,
        stock = step.stock,
        arms = step.arms,
        own = step.arms, -- (the step's own item, not an ingredient of it: arms_kept.for_step)
        keep = step.keep,
        until_queued = step.until_queued,
      },
    }
  end
end

-- An action of the step satisfied: off the stack; the step done with an empty stack.
local function on_satisfied(cid, c, active, t, step)
  table.remove(t.ctx.ensure_stack)
  if #t.ctx.ensure_stack == 0 then
    -- (the step ended: what it gathered goes to the task's steps ahead, the rest given back --
    -- not at a fight's hold, which clears its ctx too: the held step keeps it)
    Gathered.hand_over(t)
    if step.arms then
      -- (hers alone: what another task of hers reserved is that task's)
      local free = Free.of_step(t, step.item, ArmsKept.for_step(c, step.item, step))
      ArmsKept.note_had(c, step.item, math.max(0, free))
    end
    -- the step's shared ctx state cleared (ledger.clear_ensure_ctx): its
    -- ensure stack to nil, not just an empty table (2026-07-17, live-caught
    -- crash: t.ctx is shared across ALL steps of this task, and a task can have
    -- MULTIPLE ensure_item steps in a row -- an empty table is truthy in Lua, so
    -- the next step ran on a permanently empty stack, crashing every tick), its
    -- smelt wait (2026-07-27: a stale deadline let a later step for the same
    -- item skip its own wait) and its fetch books (task_pool_fetch.lua)
    ledger.clear_ensure_ctx(t)
    -- step_ticks (2026-07-28, action-timing instrumentation): recorded at
    -- every cursor advance, keyed by the PRE-increment cursor (the step
    -- that just finished) -- active.step_start_tick was stamped once when
    -- this step first entered active_step (see the 2 creation sites below),
    -- and survives the walking->acting sub-state transition untouched, so
    -- this captures the full wall-to-wall duration, not just the final
    -- sub-phase.
    common.finish_step(cid, active, t, step)
  end
  -- else: stay in "acting" this same tick's next pass (goto continue below
  -- falls through to end-of-loop; re-entering "acting" next tick reassesses
  -- the now-shorter stack) -- no state change needed, active.state is
  -- already "acting".
end

-- Why: the task journal tells how long her work took, and a step taken up again is recorded from its last
-- start alone. What: the stretch of `active`'s step that ends now, added to those before it
-- (task_pool_ledger.step_record writes their first start and their sum).
local function note_stretch(cid, active, t)
  local before = t.earlier or { start = active.step_start_tick, ticks = 0, walked = 0 }
  before.ticks = before.ticks + game.tick - active.step_start_tick
  local walked = math.max(0, activity.walked(cid) - (active.step_start_walked or 0))
  before.walked = math.floor((before.walked + walked) * 10 + 0.5) / 10
  t.earlier = before
end

-- Why: a step waiting for something to be made -- a smelted ingredient (task_pool_ensure_item's
-- SMELT_WAIT_TICKS), a raw one from the drills, room, the end of the crafts of others
-- (task_pool_ensure_waits) -- does nothing until it comes, and must not hold her from work that can go
-- on.
-- What: at the wait's first look and every PREEMPT_CHECK_TICKS it gives her away when a task may take
-- her (task_pool_pick.wait_preempted): the task is parked (task_book.park) with its cursor, its ctx (the
-- wait's deadline) and all it holds; no state change else -- the next tick judges the step afresh.
-- @return boolean whether it gave her away
local function on_wait(cid, c, active, t)
  if game.tick < (t.next_wait_look or 0) then
    return false
  end
  t.next_wait_look = game.tick + pick.PREEMPT_CHECK_TICKS
  if not pick.wait_preempted(cid, c, active) then
    return false
  end
  note_stretch(cid, active, t)
  storage.active_step[cid] = nil
  -- (held out of the picks: else its full priority picked it again at once and the other step never
  -- started)
  task_book.park(t, WAIT_YIELD_TICKS)
  storage.wait_yields = storage.wait_yields or {}
  storage.wait_yields[cid] = (storage.wait_yields[cid] or 0) + 1
  return true
end

-- Why: her crafting queue runs on while she walks and places, so the step's own craft needs her no more
-- than a furnace does. What: the step whose craft still runs gives her away like any wait (on_wait), its
-- products booked for it as they come (task_pool_left_craft); not an arms top-up, which waits for
-- nothing, nor for a short rest of the queue.
local function leave_craft(cid, c, active, t)
  local need = t.ctx.ensure_stack[#t.ctx.ensure_stack]
  if need.arms or game.tick < (t.next_wait_look or 0) then
    return
  end
  if not LeftCraft.may_leave(active.task_id, c, need.item) or not on_wait(cid, c, active, t) then
    return
  end
  Gathered.finish(active, t, c.entity.get_main_inventory())
  LeftCraft.leave(active.task_id, cid, c, need.item)
end

-- Why: a gather that gave her away goes on as soon as its items can be had, and from then on waits for
-- its turn like any other task. What: every PREEMPT_CHECK_TICKS each parked task whose wait is over
-- (task_pool_ensure_item.wait_over) is unparked.
function M.look_at_parked()
  if game.tick % pick.PREEMPT_CHECK_TICKS ~= 0 then
    return
  end
  for _, t in task_book.open_of() do
    local c = task_book.parked(t) and u.get_companion(t.cid)
    if c and ensure_item.wait_over(c, t) then
      task_book.unpark(t)
    end
  end
end

-- Handled entirely inline, like "place" above (see this step type's own
-- header comment, in task_pool_ensure_item.lua, for the full design). Genuinely
-- async (gather/craft/chop can each take many ticks) -- excluded from the
-- generic ok/err fall-through below the same way "place" is.
function M.act(cid, c, active, t, step)
  init_stack(c, t, step)
  local kind, err2, cause = ensure_item.start_ensure_item_action(c, cid, t)
  if kind == "push" then
    -- A deeper ingredient need was pushed -- reassess next tick against the
    -- new top of stack, same as "satisfied"'s implicit re-entry above.
    return
  end
  if kind == "satisfied" then
    on_satisfied(cid, c, active, t, step)
  elseif kind == "wait" and t.ctx.ensure_stack[#t.ctx.ensure_stack].arms then
    -- (an arms top-up ranks above every build: any wait of it -- a furnace, the drills, room --
    -- would hold her builds; it fails at once, the carry upkeep holds it off and logs it; the
    -- count she lacks named, so the controller waits for that shortfall alone)
    local short = top_short(c, t)
    short.waited = true
    local why = string.format("%s (it would wait: %d short)", short.item, short.count)
    common.fail_step(cid, active, ensure_item.ARMS_REASON .. why, short)
  elseif kind == "wait" then
    on_wait(cid, c, active, t)
  elseif kind == "craft" and t.ctx.ensure_stack[#t.ctx.ensure_stack].until_queued then
    -- (its craft queued holds its ingredients and is the step's: she is free while it crafts,
    -- P3 -- the next pass finds the need met)
    return
  elseif kind == "gather" or kind == "craft" then
    active.state = "ensuring"
    active.ensuring_kind = kind
    -- (what it mines or crafts is the step's: task_pool_ensure_gathered)
    local top = t.ctx.ensure_stack[#t.ctx.ensure_stack]
    Gathered.start(active, top.item, c.entity.get_main_inventory())
  elseif kind == "fetch" then
    -- a walk to the place holding the item (task_pool_fetch.lua)
    fetch.begin_walk(c, cid, active, t)
  elseif kind == "chop" then
    -- she walks to the tree and fells it with real mining time (clearing.step_target)
    active.state = "ensuring"
    begin_chop(c, active, t)
  else
    common.fail_step(cid, active, err2 or "ensure_item failed", cause or top_short(c, t))
  end
end

-- The step's craft of `recipe`: done once its run ended -- her other crafts are not the step's
-- -- or, overdue with some of it still in her crafting queue, once CRAFT_QUEUE_WAIT_TICKS more
-- passed: the step then judges her stock anyway.
local function craft_done(cid, c, active, recipe)
  if queues.get_craft_status(cid, recipe).active then
    return false
  end
  if queues.queued_of(c, recipe) > 0 then
    active.craft_queue_until = active.craft_queue_until or game.tick + CRAFT_QUEUE_WAIT_TICKS
    if game.tick < active.craft_queue_until then
      return false
    end
  end
  active.craft_queue_until = nil
  return true
end

-- The step's chop: the tree down or left; a tree that gave no wood is not tried again.
local function chop(cid, c, active, t)
  local tree = active.chop_tree
  if tree and clearing.step_target(cid, c, active.chop_st, tree) == "busy" then
    return
  end
  -- (the tree is down, or left standing: not reached, not mined in time, or gone
  -- to another before she came -- a tree that gave no wood is not tried again)
  local inv = c.entity.get_main_inventory()
  Gathered.finish(active, t, inv)
  if inv.get_item_count("wood") > active.chop_wood_before then
    t.ctx.wood_chop_count = (t.ctx.wood_chop_count or 0) + 1
  else
    local key = math.floor(t.ctx.wood_target.x) .. "," .. math.floor(t.ctx.wood_target.y)
    t.ctx.wood_tried[key] = true
  end
  active.chop_tree, active.chop_st, active.chop_wood_before = nil, nil, nil
  active.state = "acting"
end

-- Polls whichever underlying queue/walk start_ensure_item_action started,
-- to completion, then falls back to "acting" so the NEXT "acting" pass
-- reassesses t.ctx.ensure_stack fresh (real inventory counts, not a
-- remembered target) -- exactly like ensure_item's own Python recursion,
-- one incremental step of progress per round trip through this state.
function M.poll(cid, c, active, t)
  local kind = active.ensuring_kind
  if kind == "gather" then
    local st = queues.get_gather_status(cid)
    if not st.active then
      Gathered.finish(active, t, c.entity.get_main_inventory())
      -- (ensure_item's failure names the last one)
      t.ctx.gather_none_why, t.ctx.gather_none_cause = st.none_why, st.none_cause
      active.state = "acting"
    end
  elseif kind == "craft" then
    if craft_done(cid, c, active, t.ctx.ensure_stack[#t.ctx.ensure_stack].item) then
      Gathered.finish(active, t, c.entity.get_main_inventory())
      active.state = "acting"
    else
      leave_craft(cid, c, active, t)
    end
  elseif kind == "fetch_walk" then
    fetch.poll(c, cid, active, t)
  elseif kind == "chop" then
    chop(cid, c, active, t)
  end
end

return M

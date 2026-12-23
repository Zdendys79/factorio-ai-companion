-- The task pool's ensure_item step (task_pool.lua tick; what it does: the engine in
-- task_pool_ensure_item.lua): its bound, its start or next action in the acting state
-- (satisfied, a deeper need pushed, a wait, a gather, craft, fetch or chop), and the poll
-- of that action in the "ensuring" state.
local u = require("commands.init")
local clearing = require("commands.clearing")
local ledger = require("commands.task_pool_ledger")
local queues = require("commands.queues")
local ensure_item = require("commands.task_pool_ensure_item")
local fetch = require("commands.task_pool_fetch")
local pick = require("commands.task_pool_pick")
local common = require("commands.task_pool_tick_common")
local nearest = require("commands.nearest")
local Gathered = require("commands.task_pool_ensure_gathered")
local walks = require("commands.walk")

local M = {}

-- an ensure_item craft waits at most this long for her crafting queue to empty
local CRAFT_QUEUE_WAIT_TICKS = 1800
-- An ensure_item step ends within this many ticks from its first pick (kept in its task's ctx:
-- a wait it yields and takes up again counts on): each of its gathers, crafts, fetches and
-- waits is bounded, a cycle of them is not (point 3 of the pre-commit checklist). Above its
-- longest healthy sum: two raw waits and a smelt wait (3 x 14400) with their gathers and crafts.
local ENSURE_STEP_MAX_TICKS = 108000
-- a waiting step that gave way is left out of the picks this long (t.wait_held_until)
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
  local why = timeout_why(active, t)
  common.drop_step(cid, c, active, t)
  u.log_error(why, "task_pool")
  common.fail_step(cid, active, why)
  return true
end

-- What companion `c` has of a `more` step's item: in her inventory, and on an until_queued step in
-- her crafting queue too (a craft queued is the step's: task_pool_ensure_item.held_counter).
local function had_of(c, step)
  local n = c.entity.get_main_inventory().get_item_count(step.item)
  return n + (step.until_queued and queues.queued_of(c, step.item) or 0)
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
  local before = fixed and (storage.companions or {})[fixed.cid]
  if before and before.entity and before.entity.valid then
    left = math.max(0, fixed.count - had_of(before, step))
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
        keep = step.keep,
        until_queued = step.until_queued,
      },
    }
  end
end

-- An action of the step satisfied: off the stack; the step done with an empty stack.
local function on_satisfied(cid, active, t, step)
  table.remove(t.ctx.ensure_stack)
  if #t.ctx.ensure_stack == 0 then
    -- (the step ended: what it gathered goes to the task's steps ahead, the rest given back --
    -- not at a fight's hold, which clears its ctx too: the held step keeps it)
    Gathered.hand_over(t)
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

-- Waiting on an already-running furnace to top up a smelted ingredient
-- (2026-07-27, see task_pool_ensure_item.lua's own SMELT_WAIT_TICKS
-- docstring), or on the drills' chests for a raw one (RAW_WAIT_TICKS) -- no
-- state change, same as "push": reassess next tick until either the stock
-- arrives (kind flips to "satisfied") or the bounded wait deadline passes
-- (kind flips to a genuine failure). Any other ready step with a position takes
-- the wait over (wait_preempted -- review: a 14400-tick wait held her while a
-- hand-fed boiler ran dry); the task keeps its cursor and its ctx (the
-- wait's deadline), the next pick starts the other one.
local function on_wait(cid, c, active, t)
  if game.tick % pick.PREEMPT_CHECK_TICKS ~= 0 then
    return
  end
  local yields, to = pick.wait_preempted(cid, c, active)
  if yields then
    storage.active_step[cid] = nil
    -- (the task given way to, at its cursor now: no wait of it gives way back before it moves)
    local other = to and storage.tasks[to]
    t.yielded_to = other and { task = to, cursor = other.cursor } or nil
    -- (held out of the picks WAIT_YIELD_TICKS: else its full priority picked it
    -- again at once and the other step never started)
    t.wait_held_until = game.tick + WAIT_YIELD_TICKS
    storage.wait_yields = storage.wait_yields or {}
    storage.wait_yields[cid] = (storage.wait_yields[cid] or 0) + 1
  end
end

-- Handled entirely inline, like "place" above (see this step type's own
-- header comment, in task_pool_ensure_item.lua, for the full design). Genuinely
-- async (gather/craft/chop can each take many ticks) -- excluded from the
-- generic ok/err fall-through below the same way "place" is.
function M.act(cid, c, active, t, step)
  init_stack(c, t, step)
  local kind, err2 = ensure_item.start_ensure_item_action(c, cid, t)
  if kind == "push" then
    -- A deeper ingredient need was pushed -- reassess next tick against the
    -- new top of stack, same as "satisfied"'s implicit re-entry above.
    return
  end
  if kind == "satisfied" then
    on_satisfied(cid, active, t, step)
  elseif kind == "wait" and t.ctx.ensure_stack[#t.ctx.ensure_stack].arms then
    -- (an arms top-up ranks above every build: any wait of it -- a furnace, the drills, room --
    -- would hold her builds; it fails at once, the carry upkeep holds it off and logs it; the
    -- count she lacks named, so the controller waits for that shortfall alone)
    local need = t.ctx.ensure_stack[#t.ctx.ensure_stack]
    local short = need.count - c.entity.get_main_inventory().get_item_count(need.item)
    local why = string.format("%s (it would wait: %d short)", need.item, math.max(short, 0))
    common.fail_step(cid, active, ensure_item.ARMS_REASON .. why)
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
    common.fail_step(cid, active, err2 or "ensure_item failed")
  end
end

-- The step's craft: done once the craft queue ended and her own crafting queue is empty
-- (or CRAFT_QUEUE_WAIT_TICKS passed).
local function craft_done(cid, c, active)
  local st = queues.get_craft_status(cid)
  -- (and her own crafting queue empty: the craft queue ends with its last
  -- begin_crafting, the product comes a craft's time later -- live: the step saw
  -- 4 of 5 gears and crafted 5 more; bounded: crafts the controller queued too
  -- count there -- after CRAFT_QUEUE_WAIT_TICKS the step judges her stock anyway)
  if st.active then
    return false
  end
  if c.entity.crafting_queue_size > 0 then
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
      t.ctx.gather_none_why = st.none_why -- (ensure_item's failure names the last one)
      active.state = "acting"
    end
  elseif kind == "craft" then
    if craft_done(cid, c, active) then
      Gathered.finish(active, t, c.entity.get_main_inventory())
      active.state = "acting"
    end
  elseif kind == "fetch_walk" then
    fetch.poll(c, cid, active, t)
  elseif kind == "chop_walk" or kind == "chop_mine" then
    -- (a chop a save of an older mod left half done: it starts again as the timed chop)
    walks.stop(cid)
    begin_chop(c, active, t)
  elseif kind == "chop" then
    chop(cid, c, active, t)
  end
end

return M

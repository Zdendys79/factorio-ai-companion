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
local Held = require("commands.task_pool_ensure_held")
local Ahead = require("commands.task_pool_ensure_ahead")
local CraftsAhead = require("commands.task_pool_crafts_ahead")
local ArmsKept = require("commands.arms_kept")
local Free = require("commands.free_stock")
local LabChoice = require("commands.lab_choice")
local Needs = require("commands.task_pool_needs")
local step_cause = require("commands.step_cause")
local wait_log = require("commands.task_pool_wait_log")
local Waits = require("commands.task_pool_ensure_waits")
local parts_held = require("commands.parts_held")
local SiteWay = require("commands.task_pool_site_way")

local M = {}

-- an ensure_item craft that is overdue waits at most this long for what of it is still queued
local CRAFT_QUEUE_WAIT_TICKS = 1800
-- how long a step stands by the short rest of her queue: twice what is short (task_pool_left_craft)
local SHORT_REST_TICKS = 600
-- An ensure_item step ends within this many ticks from its first pick (kept in its task's ctx: a wait it
-- yields and takes up again counts on, the wait for its turn after it does not: count_on): each of its
-- gathers, crafts, fetches and waits is bounded, a cycle of them is not (point 3 of the pre-commit
-- checklist). Above its longest healthy sum: two raw waits and a smelt wait (3 x 14400) with their gathers
-- and crafts.
local ENSURE_STEP_MAX_TICKS = 108000
-- a waiting step that gave way is left out of the picks this long (task_book.park)
local WAIT_YIELD_TICKS = 600

-- The tree standing at `pos` (the nearest of those within a tile), or nil.
local function nearest_tree(surface, pos)
  return nearest.closest_in(surface.find_entities_filtered { type = "tree", position = pos, radius = 1 }, pos)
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

-- Why: the time task `t`'s step only waited for its turn is no time of its own: a build others went before
-- failed at its bound the moment she came back to it. What: the ticks since it was left for a task that goes
-- before it (leave_for_rank), or since what it gave her away for was there (task_book.turn_waited): the start
-- its bound counts from and the ends of its waits moved on by them.
local function count_on(t)
  local ctx = t.ctx
  local waited = task_book.turn_waited(t)
  local ticks = ctx.left_tick and game.tick - ctx.left_tick or waited
  if ticks == 0 then
    return
  end
  if ctx.ensure_since then
    ctx.ensure_since.tick = ctx.ensure_since.tick + ticks
  end
  Waits.move_on(t, ticks)
  if ctx.left_tick then
    Waits.forget_digs(t)
  end
  ctx.left_tick = nil
end

-- The ensure_item step's start is kept in its task's ctx (ensure_since, by cursor); past
-- ENSURE_STEP_MAX_TICKS -- or its own `max_ticks`, when shorter (a caller's bound: the coal
-- rescue's) -- the step fails, the action it runs stopped. True when it failed.
function M.timed_out(cid, c, active, t, step)
  if not (step and step.type == "ensure_item") then
    return false
  end
  t.ctx = t.ctx or {}
  count_on(t)
  local since = t.ctx.ensure_since
  if not since or since.cursor ~= t.cursor then
    since = { cursor = t.cursor, tick = active.step_start_tick or game.tick }
    t.ctx.ensure_since = since
  end
  local bound = math.min(ENSURE_STEP_MAX_TICKS, tonumber(step.max_ticks) or ENSURE_STEP_MAX_TICKS)
  if game.tick - t.ctx.ensure_since.tick <= bound then
    return false
  end
  local why, cause = timeout_why(active, t), Held.short(c, t)
  u.log_error(why, "task_pool")
  common.fail_step(cid, active, why, cause)
  return true
end

-- What companion `c` has of a `more` step's item (arms_kept.for_step), and of the packs for the labs in her
-- crafting queue too: a craft of theirs that runs on over a fight's hold or a move is made all the same.
local function had_of(c, step)
  return ArmsKept.for_step(c, step.item, step) + (step.to_labs and queues.queued_of(c, step.item) or 0)
end

-- How many of the `left` packs of `step` she makes now (more_count).
local function in_reach(c, t, step, left)
  if not step.least or left <= step.least then
    return left
  end
  local count = parts_held.makeable(c, step, left, t)
  if count == left or count < step.least then
    return left
  end
  local text = "[ai-companion] [WHY] #%d makes %d of %d %s: she reaches the raw items of no more"
  log(string.format(text, t.cid, count, left, step.item))
  return count
end

-- The count a `more` step asks her to hold: fixed at its first start (step.fixed) and kept across
-- a fight's hold that clears the stack while her crafting queue runs on; on another companion (a
-- task moved to her partner) what was left to make of it, added to what that one has -- the first one's
-- crafts, queued or waiting there, are made all the same. Of packs only what she reaches the plates of, if
-- that is a useful part (`least`): waiting for the rest would keep the labs empty and the next ask away.
local function more_count(c, t, step)
  local fixed = step.fixed
  if fixed and fixed.cid == t.cid then
    return fixed.count
  end
  local left = step.more
  if fixed and u.body(fixed.cid) then
    local had = had_of(storage.companions[fixed.cid], step)
    left = math.max(0, fixed.count - had - queues.waiting_of(fixed.cid, t.id, step.item))
  end
  left = in_reach(c, t, step, left)
  local had = had_of(c, step)
  -- (packs another task of hers carries to a lab now are gone before these are made)
  step.fixed = { cid = t.cid, count = (step.to_labs and Free.of_step(t, step.item, had) or had) + left }
  return step.fixed.count
end

-- Whether what the arms step gets stays hers: no step ahead puts it into a turret or on the ground. What she
-- wears, wields and has loaded then counts for it (arms_kept.for_step); for a turret's fill it does not --
-- the fill takes from her main inventory alone.
local function stays_hers(t, step)
  return step.arms and ledger.derive_needs(t.steps)[step.item] == nil or nil
end

-- Why: packs she still holds would be carried to the labs by the upkeep while the task makes the next ones,
-- and the count it makes up to would be short of them again. What: what she holds free of a to_labs step's
-- packs joins the task, which brings them all in one trip.
local function take_in(c, t, step)
  Gathered.add(t, step.item, Free.reservable(t, c, step.item))
end

-- Why: packs made and left in her bag wait for a trip of their own while the labs stand empty. What: an
-- insert step a lab that takes them (lab_choice.deliveries) after the last step of the task, its packs the
-- task's own until they are in; with no lab that takes them they lie over for the upkeep (upkeep_lab_fill).
-- Returns how many are brought.
local function bring_to_labs(c, t, step)
  local made, brought = Gathered.own(t, step.item), 0
  for _, delivery in ipairs(LabChoice.deliveries(c, step.item, made)) do
    t.steps[#t.steps + 1] = delivery
    t.needs[step.item] = (t.needs[step.item] or 0) + delivery.count
    brought = brought + delivery.count
  end
  if brought == 0 then
    log(string.format("[ai-companion] [WHY] #%d keeps %d %s: no lab takes them now", t.cid, made, step.item))
  end
  return brought
end

-- The step's need stack, made at its first action, with the raw items of it and of the build's gathers right
-- after it on top (task_pool_ensure_ahead).
local function init_stack(c, t, step)
  -- (no_pull / raw / no_mine / stock / arms / at_once / yields: the step's options,
  -- task_pool_ensure_item.lua; more = N: the count is what she has of the item when the step
  -- first starts plus N, more_count -- review: a count the controller read earlier made her get
  -- what she burned meanwhile too)
  if not t.ctx.ensure_stack then
    if step.to_labs then
      take_in(c, t, step)
    end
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
        stock = step.stock,
        arms = step.arms,
        at_once = step.at_once,
        own = stays_hers(t, step), -- (the step's own item, not an ingredient of it)
        keep = step.keep,
      },
    }
    Ahead.push(c, t)
  end
end

-- The step over: what it gathered goes to the task's steps ahead, the rest given back or, where the task
-- gathers on (`goes_on`), kept -- not at a fight's hold, which clears its ctx too: the held step keeps it.
local function end_step(cid, c, active, t, step, goes_on)
  Gathered.hand_over(t, goes_on)
  -- (and what she held free of it, which the step counted: nothing but a change of her inventory would
  -- look at the task's needs again)
  Needs.reserve(t, c)
  if stays_hers(t, step) then
    -- (hers alone: what another task of hers reserved is that task's -- and a turret's fill is given away:
    -- counted as a clearing's, the insert after it would find nothing it may give)
    local free = Free.of_step(t, step.item, ArmsKept.for_step(c, step.item, step))
    ArmsKept.note_had(c, step.item, math.max(0, free))
  end
  -- (the ctx is shared by all steps of the task: the next one begins with none of this one's)
  ledger.clear_ensure_ctx(t)
  common.finish_step(cid, active, t, step)
end

-- An action of the step satisfied: off the stack; the step done with an empty stack.
local function on_satisfied(cid, c, active, t, step)
  table.remove(t.ctx.ensure_stack)
  if #t.ctx.ensure_stack > 0 then
    return
  end
  if step.to_labs then
    bring_to_labs(c, t, step)
  end
  end_step(cid, c, active, t, step, Ahead.goes_on(t))
end

-- Whether packs the step of `t` has made are to be carried now: a lab stands empty (lab_choice.runs_dry).
local function carry_due(c, t, step)
  return step and step.to_labs and Gathered.own(t, step.item) > 0 and LabChoice.runs_dry(c, step.item)
end

-- Why: a lab that stands empty burns the packs she has made already, not only the whole count (P23). What:
-- the step ends with what is made on its way to the labs, and the rest of its count is the task's step after
-- these trips: its craft runs on in her queue, its plates stay the task's. Returns whether it did.
local function carry_made(cid, c, active, t)
  local step = t.steps[t.cursor]
  if not carry_due(c, t, step) then
    return false
  end
  local left = t.ctx.ensure_stack[1].count - bring_to_labs(c, t, step)
  if left > 0 then
    t.steps[#t.steps + 1] = { type = "ensure_item", item = step.item, count = left, more = left,
      fixed = { cid = t.cid, count = left }, to_labs = true, optional = step.optional }
  end
  end_step(cid, c, active, t, step, true)
  return true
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

-- Whether her step may be looked at again for a task that takes her: every PREEMPT_CHECK_TICKS.
local function look_due(t)
  if game.tick < (t.next_wait_look or 0) then
    return false
  end
  t.next_wait_look = game.tick + pick.PREEMPT_CHECK_TICKS
  return true
end

-- Why: a gather is one step of many trips and crafts, and a task that goes before it (task_pool_pick
-- .outranked) must not wait for its end. What: between two of its actions and while she mines, looked at
-- every PREEMPT_CHECK_TICKS, the step leaves her to such a task: it keeps its cursor, its ctx and all it
-- got, and it waits for its turn like any other (not parked: it waits for no item). Returns whether it did.
local function leave_for_rank(cid, c, active, t)
  if not t.ctx.ensure_stack or game.tick < (t.next_rank_look or 0) then
    return false
  end
  t.next_rank_look = game.tick + pick.PREEMPT_CHECK_TICKS
  if not pick.outranked(cid, c, active) then
    return false
  end
  note_stretch(cid, active, t)
  common.drop_step(cid, c, active, t, "turn")
  t.ctx.left_tick = game.tick
  log(string.format("[ai-companion] [TURN] #%d leaves the gather of task %d (rank %g) for a task that goes "
    .. "before it", cid, active.task_id, t.priority))
  return true
end

-- Her step gives her away when a task may take her (task_pool_pick.wait_preempted): the task is parked
-- (task_book.park) with its cursor, its ctx (a wait's deadline) and all it holds. Returns whether it did.
local function give_away(cid, c, active, t)
  if not pick.wait_preempted(cid, c, active) then
    return false
  end
  note_stretch(cid, active, t)
  common.drop_step(cid, c, active, t, "turn")
  -- (held out of the picks: else its full priority picked it again at once and the other step never
  -- started)
  task_book.park(t, WAIT_YIELD_TICKS)
  storage.wait_yields = storage.wait_yields or {}
  storage.wait_yields[cid] = (storage.wait_yields[cid] or 0) + 1
  return true
end

-- Why: a step waiting for something to be made -- a smelted ingredient (task_pool_ensure_item's
-- SMELT_WAIT_TICKS), a raw one from the drills, room, the end of the crafts of others
-- (task_pool_ensure_waits) -- does nothing until it comes, and must not hold her from work that can go
-- on.
-- What: at the wait's first look and every PREEMPT_CHECK_TICKS it carries the packs an empty lab waits for
-- (carry_made), gives her away (give_away) or tells why it keeps her (task_pool_wait_log); no state change
-- else -- the next tick judges the step afresh.
-- @return boolean whether her step ended or gave her away
local function on_wait(cid, c, active, t)
  if not look_due(t) then
    return false
  end
  if carry_made(cid, c, active, t) or give_away(cid, c, active, t) then
    return true
  end
  wait_log.note(cid, active, t)
  return false
end

-- The timed chop of the tree at the task's wood target begins: she walks to it and fells it with real
-- mining time (clearing.step_target), its wood counted first. A stock's top-up (`step.stock`) is no need:
-- between two trees it gives her away to any ready task, so no build waits for her whole stock (P8).
local function begin_chop(cid, c, active, t, step)
  if step.stock and look_due(t) and give_away(cid, c, active, t) then
    return
  end
  active.state = "ensuring"
  active.ensuring_kind = "chop"
  active.chop_st = {}
  active.chop_wood_before = c.entity.get_main_inventory().get_item_count("wood")
  Gathered.start(active, "wood", c.entity.get_main_inventory()) -- (what it fells is the step's)
  active.chop_tree = nearest_tree(c.entity.surface, t.ctx.wood_target)
end

-- Why: her crafting queue runs on while she walks and places, so the step's own craft needs her no more
-- than a furnace does. What: the step whose craft still runs gives her away like any wait (on_wait), its
-- products booked for it as they come (task_pool_left_craft) -- her arms, a clearing's kit too; not a
-- turret's fill in an attack (upkeep_turret.tell_steps), nor for a short rest of the queue.
local function leave_craft(cid, c, active, t)
  local need = t.ctx.ensure_stack[#t.ctx.ensure_stack]
  local keeps_her = t.steps[t.cursor].yields == false
  if keeps_her or game.tick < (t.next_wait_look or 0) then
    return
  end
  if not LeftCraft.worth_leaving(c) or not on_wait(cid, c, active, t) then
    return
  end
  Gathered.finish(active, t, c.entity.get_main_inventory())
  LeftCraft.leave(active.task_id, cid, c, need.item, queues.queued_of(c, need.item))
end

-- Why: a gather that gave her away goes on as soon as its items can be had, and from then on waits for
-- its turn like any other task. What: every PREEMPT_CHECK_TICKS each parked task whose wait is over
-- (task_pool_ensure_item.wait_over), or whose packs an empty lab waits for (carry_due), is unparked.
function M.look_at_parked()
  if game.tick % pick.PREEMPT_CHECK_TICKS ~= 0 then
    return
  end
  for _, t in task_book.open_of() do
    local c = task_book.parked(t) and u.get_companion(t.cid)
    if c and (ensure_item.wait_over(c, t) or carry_due(c, t, t.steps[t.cursor])) then
      task_book.unpark(t)
    end
  end
end

-- Whether the step fails where the need `need` would wait: one wanted at once always, an arms step's but for
-- the end of a craft in her own queue -- of that very item (task_pool_left_craft), or of others
-- (Waits.craft_wait) --, which gives her away to other work meanwhile.
local function fails_waiting(cid, need)
  return need.at_once or need.arms and not need.craft_wait_until and not LeftCraft.making(cid, need.item)
end

-- Whether what the step of `t` waits for is its own craft left in her queue, and the queue is nearly done:
-- no walk away and back pays for that. (A wait for room is none of it: her put-away makes the room.)
local function rests_shortly(c, t)
  local need = t.ctx.ensure_stack[#t.ctx.ensure_stack]
  local room = (t.ctx.room_wait_deadline or {})[need.item]
  if room or not LeftCraft.of_task(t, need.item) or LeftCraft.worth_leaving(c) then
    return false
  end
  t.ctx.rest_until = t.ctx.rest_until or game.tick + SHORT_REST_TICKS
  return game.tick < t.ctx.rest_until -- (a craft ahead of it whose result finds no room stands still)
end

-- Why: she need not stand beside a craft her queue makes while she walks. What: the step's own craft just
-- begun left to her queue (task_pool_left_craft) and her walk to the build's site begun
-- (task_pool_site_way), where nothing is left to be got.
local function craft_on_the_way(cid, c, active, t)
  local need = t.ctx.ensure_stack[#t.ctx.ensure_stack]
  if not SiteWay.set_out(cid, c, active, t, need.item) then
    return
  end
  Gathered.finish(active, t, c.entity.get_main_inventory())
  LeftCraft.leave(active.task_id, cid, c, need.item, queues.queued_of(c, need.item))
end

-- The step waits: her way to the site goes on meanwhile, else a short rest is stood out, else it may give her
-- away (on_wait).
local function wait_on(cid, c, active, t)
  if not SiteWay.set_out(cid, c, active, t) and not rests_shortly(c, t) then
    on_wait(cid, c, active, t)
  end
end

-- What the step mines or crafts (`kind`) begun: it is the step's (task_pool_ensure_gathered).
local function begin_making(cid, c, active, t, kind)
  active.state, active.ensuring_kind = "ensuring", kind
  local top = t.ctx.ensure_stack[#t.ctx.ensure_stack]
  Gathered.start(active, top.item, c.entity.get_main_inventory())
  if kind == "craft" then
    craft_on_the_way(cid, c, active, t)
  end
end

-- The next action of the step (task_pool_ensure_item), a raw item got ahead given up where it can be had no
-- more now (task_pool_ensure_ahead).
local function next_action(c, cid, t)
  local kind, why, cause = ensure_item.start_ensure_item_action(c, cid, t)
  if (kind == nil or kind == "wait") and t.ctx.ensure_stack[#t.ctx.ensure_stack].ahead then
    Ahead.give_up(t)
    return "push"
  end
  return kind, why, cause
end

-- Handled entirely inline, like "place" above (see this step type's own
-- header comment, in task_pool_ensure_item.lua, for the full design). Genuinely
-- async (gather/craft/chop can each take many ticks) -- excluded from the
-- generic ok/err fall-through below the same way "place" is.
function M.act(cid, c, active, t, step)
  if leave_for_rank(cid, c, active, t) then
    return
  end
  init_stack(c, t, step)
  CraftsAhead.start(c, cid, active.task_id, t)
  local kind, err2, cause = next_action(c, cid, t)
  if kind == "push" then
    -- A deeper ingredient need was pushed -- reassess next tick against the
    -- new top of stack, same as "satisfied"'s implicit re-entry above.
    return
  end
  if kind == "satisfied" then
    on_satisfied(cid, c, active, t, step)
  elseif kind == "wait" and fails_waiting(cid, t.ctx.ensure_stack[#t.ctx.ensure_stack]) then
    local reason = step.at_once and ensure_item.AT_ONCE_REASON or ensure_item.ARMS_REASON
    -- (an arms top-up ranks above every build: any wait of it -- a furnace, the drills --
    -- would hold her builds; it fails at once, the carry upkeep holds it off and logs it; the
    -- count she lacks named, so the controller waits for that shortfall alone)
    local short = Held.short(c, t)
    short.waited = true
    local why = string.format("%s (it would wait: %d short)", short.item, short.count)
    common.fail_step(cid, active, reason .. why, short)
  elseif kind == "wait" then
    wait_on(cid, c, active, t)
  elseif kind == "gather" or kind == "craft" then
    begin_making(cid, c, active, t, kind)
  elseif kind == "fetch" then
    -- a walk to the place holding the item (task_pool_fetch.lua)
    fetch.begin_walk(c, cid, active, t)
  elseif kind == "chop" then
    begin_chop(cid, c, active, t, step)
  else
    common.fail_step(cid, active, err2, cause or Held.short(c, t))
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
    if st.active then
      leave_for_rank(cid, c, active, t)
    else
      Gathered.finish(active, t, c.entity.get_main_inventory())
      if step_cause.fight_held(st.none_cause) then
        -- (no further try takes her into the danger: the task waits for its end)
        local item = t.ctx.ensure_stack[#t.ctx.ensure_stack].item
        local why = string.format("could not gather enough %s (%s)", item, st.none_why)
        common.fail_step(cid, active, why, st.none_cause)
        return
      end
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
  elseif kind == activity.SITE_WALK then
    if not leave_for_rank(cid, c, active, t) then
      SiteWay.poll(cid, c, active, t)
    end
  elseif kind == "fetch_walk" then
    fetch.poll(c, cid, active, t)
  elseif kind == "chop" then
    chop(cid, c, active, t)
  end
end

return M

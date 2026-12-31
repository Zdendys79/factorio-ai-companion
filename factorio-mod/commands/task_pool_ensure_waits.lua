-- AI Companion -- the bounded waits of an ensure_item step (task_pool_ensure_item.lua): the
-- wait of a raw material for its drills' chests, the wait for room in her inventory and the wait of a
-- craft for the crafts of others in her queue. Each answers "wait" until its deadline (kept in the
-- task's ctx per item, a craft's on its need), then the failure, in words and as its cause's record
-- (step_cause.lua) -- a craft is queued behind them; over
-- tells whether what a parked step waits for is there, move_on gives a step left for another its time back.

local CraftingQueue = require("commands.crafting_queue")
local Stores = require("commands.supply_stores")
local Fetch = require("commands.task_pool_fetch")
local Room = require("commands.upkeep_room")
local step_cause = require("commands.step_cause")

local M = {}

-- RAW_WAIT_TICKS: how long a step short of a raw material waits for its drills' chests
-- when no store holds it but a drill of it stands (no hand mining -- Zdendys
-- 2026-11-09); as the smelt wait (task_pool_ensure_item.SMELT_WAIT_TICKS)
local RAW_WAIT_TICKS = 14400
-- ROOM_WAIT_TICKS: how long a step whose item her inventory has no room for waits for room
-- (another task's step -- a put-away, the overflow -- frees it); as the raw wait
local ROOM_WAIT_TICKS = RAW_WAIT_TICKS
-- CRAFT_WAIT_TICKS: how long a step's craft lets the crafts of others in her queue go first; past it
-- it is queued behind them, so that a queue others keep filling never shuts it out
local CRAFT_WAIT_TICKS = 3600
-- a wait for them at least this long is logged
local BARRED_LOG_TICKS = 300
-- the start of a step's failure after the drills' wait ran out (a drill of it with a
-- chest stands -- no hand mining: the controller does not mine either)
local DRILL_WAIT_REASON = "no store of "
M.DRILL_WAIT_REASON = DRILL_WAIT_REASON

-- The step's shortage of a raw material whose drill stands told to the controller, which builds more
-- drills for it -- none while a store of it is only left out for a time or a belt's end of it fills
-- up again. Returns whether told.
function M.report_short(cid, t, item, deficit)
  if Fetch.waits_left_out(t, item) then
    return false
  end
  Stores.report(cid, item, deficit)
  return true
end

-- The log line at the start of a raw material's wait: the shortage, or (`told` false: report_short)
-- the store waited for.
local function wait_line(item, deficit, told)
  if told then
    return "[ai-companion] [SUPPLY_SHORT] ensure_item: short of "
      .. deficit
      .. " "
      .. item
      .. ", no store holds it and a drill of it stands -- no hand "
      .. "mining: waiting for its drills (more drills with chests are needed)"
  end
  return "[ai-companion] [WHY] ensure_item: short of "
    .. deficit
    .. " "
    .. item
    .. ", a store gives it again by itself (no walk reached it lately, or a belt's end fills up) -- waits"
end

-- A raw material's wait for its drills (a drill of it can be had, no store gives it now):
-- the shortage reported (report_short), "wait" until the step's deadline, then the failure.
-- @return string|nil kind, string|nil err, table|nil cause
function M.raw_drill_wait(cid, t, need, deficit)
  local told = M.report_short(cid, t, need.item, deficit)
  local deadline = t.ctx.raw_wait_deadline[need.item]
  if not deadline then
    deadline = game.tick + RAW_WAIT_TICKS
    t.ctx.raw_wait_deadline[need.item] = deadline
    log(wait_line(need.item, deficit, told))
  end
  if game.tick < deadline then
    return "wait"
  end
  return nil,
    DRILL_WAIT_REASON
      .. need.item
      .. " within "
      .. RAW_WAIT_TICKS
      .. " ticks while a drill of it stands (no hand mining -- more drills with "
      .. "chests are needed)",
    step_cause.waited(need.item, deficit)
end

-- One slot of her inventory asked for the step's item (upkeep_room.lua: the surplus scan puts away
-- what she holds most of, also while this build is ready: the surplus band waits then).
local function ask_for_slot(t, item)
  if t.cid then
    Room.request(t.cid, 1, ROOM_WAIT_TICKS, "room for " .. item)
  end
end

-- Room in her inventory for the step's item: nil while some of it fits. With none: no craft (a hand
-- craft stands still while its result does not fit -- the Factorio wiki, Crafting -- and the step
-- held her for its whole ENSURE_STEP_MAX_TICKS, so no other task's step that frees room could run),
-- no fetch and no mining, but "wait" -- a wait yields her to another ready step
-- (task_pool_ensure_step wait_preempted: a pour's insert, a fuel step) -- until ROOM_WAIT_TICKS have
-- passed, then the failure. A step that takes only what is to be had now (stock: her own stock's
-- top-up, a part made ahead -- P8; arms: her arms) fails at once
-- instead, its cause told. A slot is asked for either way: the wait's end, or the next try's room.
-- @return string|nil kind, string|nil err, table|nil cause
function M.room_wait(t, need, inv)
  t.ctx.room_wait_deadline = t.ctx.room_wait_deadline or {}
  if inv.get_insertable_count(need.item) > 0 then
    t.ctx.room_wait_deadline[need.item] = nil
    return nil
  end
  if need.stock or need.arms then
    ask_for_slot(t, need.item)
    return nil, Room.no_room_for(need.item), step_cause.no_room(need.item, true)
  end
  local deadline = t.ctx.room_wait_deadline[need.item]
  if not deadline then
    deadline = game.tick + ROOM_WAIT_TICKS
    t.ctx.room_wait_deadline[need.item] = deadline
    -- (gathers her full hands ended tell nothing of the patch: they are not counted against it)
    if t.ctx.gather_attempts then
      t.ctx.gather_attempts[need.item] = nil
    end
    log("[ai-companion] ensure_item: " .. Room.no_room_for(need.item) .. " -- waiting")
    ask_for_slot(t, need.item)
  end
  if game.tick < deadline then
    return "wait"
  end
  return nil, Room.no_room_for(need.item) .. " within " .. ROOM_WAIT_TICKS .. " ticks",
    step_cause.no_room(need.item, true)
end

-- Why: how long the crafts of others hold a step's own craft back, and which, is told nowhere else. What:
-- the wait of `need` for them, over now, logged with what her queue made when it began and what of the
-- queue is left (its craft goes behind that); a short one is not worth a line.
local function tell_barred(c, need)
  local behind = need.craft_behind
  need.craft_behind = nil
  if behind and game.tick - behind.since >= BARRED_LOG_TICKS then
    local line = "[ai-companion] [CRAFT-WAIT] %s (of %d) waited %d ticks behind her %s, %d of her queue left"
    local waited, left = game.tick - behind.since, CraftingQueue.ticks(c)
    log(string.format(line, need.item, need.count, waited, behind.recipe or "a part", left))
  end
end

-- Why: her crafting queue is first in, first out, so a step's craft queued behind others' (a pack
-- chain's, the controller's) held her with nothing to do until all of them were made. What: "wait"
-- while her queue holds the crafts of others -- the step's own earlier ones are made by then --, so
-- that the wait gives her to other work; nil: craft now -- the queue empty, CRAFT_WAIT_TICKS over (its
-- craft goes behind them), or a need that never waits (arms, but for a step that `yields`: a
-- turret's fill with no attack).
-- @return string|nil kind
function M.craft_wait(c, need, yields)
  if need.arms and not yields or c.entity.crafting_queue_size == 0 then
    tell_barred(c, need)
    need.craft_wait_until = nil
    return nil
  end
  need.craft_wait_until = need.craft_wait_until or game.tick + CRAFT_WAIT_TICKS
  need.craft_behind = need.craft_behind or { recipe = CraftingQueue.next_of(c), since = game.tick }
  if game.tick < need.craft_wait_until then
    return "wait"
  end
  tell_barred(c, need)
  return nil
end

-- the waits of a step by their item (its ctx): when each ends
local OPEN_WAITS = { "smelt_wait_deadline", "raw_wait_deadline", "room_wait_deadline" }

-- Why: a need given up without a wait has begun none; one of the same item later has its whole time.
-- What: the waits of `item` in the step's `ctx` forgotten.
function M.forget(ctx, item)
  for _, wait in ipairs(OPEN_WAITS) do
    if ctx[wait] then
      ctx[wait][item] = nil
    end
  end
end

-- Why: a dig cut short by a task that goes before the step tells nothing of the patch. What: the digs of task
-- `t`'s step so far are not counted against it.
function M.forget_digs(t)
  t.ctx.gather_attempts = nil
end

-- Why: a step that waits for its turn waits for nothing else meanwhile; its waits run out while it was away
-- failed it at her first look back. What: every open wait of task `t`'s step ends `ticks` later; the slot a
-- wait for room asked for is asked for again, as the request may have ended meanwhile.
function M.move_on(t, ticks)
  local ctx = t.ctx
  for item in pairs(ctx.room_wait_deadline or {}) do
    ask_for_slot(t, item)
  end
  for _, wait in ipairs(OPEN_WAITS) do
    for item, deadline in pairs(ctx[wait] or {}) do
      ctx[wait][item] = deadline + ticks
    end
  end
  for _, need in ipairs(ctx.ensure_stack or {}) do
    need.craft_wait_until = need.craft_wait_until and need.craft_wait_until + ticks
    if need.craft_behind then
      need.craft_behind.since = need.craft_behind.since + ticks
    end
  end
end

-- Why: a parked step is taken up again when what it waits for is there, not at its next look alone.
-- What: whether the wait of task `t`'s need `need` (the top of its stack; `held`: what she holds of an
-- item for it) is over: she holds enough, its deadline passed, or what it waits for came -- room for
-- the item, an empty crafting queue, a place that gives the smelted or raw item.
function M.over(c, t, need, held)
  local item, ctx = need.item, t.ctx
  local missing = need.count - held(item)
  if missing <= 0 then
    return true
  end
  local room_until = (ctx.room_wait_deadline or {})[item]
  if room_until then
    return game.tick >= room_until or c.entity.get_main_inventory().get_insertable_count(item) > 0
  end
  if need.craft_wait_until then
    return game.tick >= need.craft_wait_until or c.entity.crafting_queue_size == 0
  end
  local made_until = (ctx.raw_wait_deadline or {})[item] or (ctx.smelt_wait_deadline or {})[item]
  if not made_until or game.tick >= made_until then
    return true
  end
  return not need.no_pull and Fetch.held_by_place(c, item, missing, ctx.fetch_tried)
end

return M

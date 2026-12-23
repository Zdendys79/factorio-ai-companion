-- AI Companion -- the bounded waits of an ensure_item step (task_pool_ensure_item.lua): the
-- wait of a raw material for its drills' chests and the wait for room in her inventory. Each
-- answers "wait" until its deadline (kept in the task's ctx per item), then the failure.

local Stores = require("commands.supply_stores")
local Fetch = require("commands.task_pool_fetch")
local Room = require("commands.upkeep_room")

local M = {}

-- RAW_WAIT_TICKS: how long a step short of a raw material waits for its drills' chests
-- when no store holds it but a drill of it stands (no hand mining -- Zdendys
-- 2026-11-09); as the smelt wait (task_pool_ensure_item.SMELT_WAIT_TICKS)
local RAW_WAIT_TICKS = 14400
-- ROOM_WAIT_TICKS: how long a step whose item her inventory has no room for waits for room
-- (another task's step -- a put-away, the overflow -- frees it); as the raw wait
local ROOM_WAIT_TICKS = RAW_WAIT_TICKS
-- the start of a step's failure after the drills' wait ran out (a drill of it with a
-- chest stands -- no hand mining: the controller does not mine either)
local DRILL_WAIT_REASON = "no store of "
M.DRILL_WAIT_REASON = DRILL_WAIT_REASON

-- The step's shortage of a raw material whose drill stands told to the controller, which builds more
-- drills for it -- none while a store holding it is only left out for a time. Returns whether told.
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
    .. ", a store holds enough but no walk reached it lately -- waiting until it opens again"
end

-- A raw material's wait for its drills (a drill of it can be had, no store gives it now):
-- the shortage reported (report_short), "wait" until the step's deadline, then the failure.
-- @return string|nil kind, string|nil err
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
      .. "chests are needed)"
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
-- passed, then the failure. A step that takes only what is to be had now (no_wait: a pick from the
-- stores; stock: her own stock's top-up, a part made ahead -- P8) fails at once instead, its cause
-- told. A slot is asked for either way: the wait's end, or the next try's room.
-- @return string|nil kind, string|nil err
function M.room_wait(t, need, inv)
  t.ctx.room_wait_deadline = t.ctx.room_wait_deadline or {}
  if inv.get_insertable_count(need.item) > 0 then
    t.ctx.room_wait_deadline[need.item] = nil
    return nil
  end
  if need.no_wait or need.stock then
    ask_for_slot(t, need.item)
    return nil, Room.no_room_for(need.item)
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
  return nil, Room.no_room_for(need.item) .. " within " .. ROOM_WAIT_TICKS .. " ticks"
end

return M

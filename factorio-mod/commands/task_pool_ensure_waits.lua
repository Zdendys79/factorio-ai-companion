-- AI Companion -- the bounded waits of an ensure_item step (task_pool_ensure_item.lua): the
-- wait of a raw material for its drills' chests and the wait for room in her inventory. Each
-- answers "wait" until its deadline (kept in the task's ctx per item), then the failure.

local Stores = require("commands.supply_stores")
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

-- A raw material's wait for its drills (a drill of it can be had, no store holds it):
-- the shortage reported, "wait" until the step's deadline, then the failure.
-- @return string|nil kind, string|nil err
function M.raw_drill_wait(cid, t, need, deficit)
  Stores.report(cid, need.item, deficit)
  local deadline = t.ctx.raw_wait_deadline[need.item]
  if not deadline then
    deadline = game.tick + RAW_WAIT_TICKS
    t.ctx.raw_wait_deadline[need.item] = deadline
    log(
      "[ai-companion] [SUPPLY_SHORT] ensure_item: short of "
        .. deficit
        .. " "
        .. need.item
        .. ", no store holds it and a drill of it stands -- no hand "
        .. "mining: waiting for its drills (more drills with chests are needed)"
    )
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

-- An item her inventory has no room for: no craft (a hand craft stands still while its
-- result does not fit -- the Factorio wiki, Crafting -- and the step held her for its whole
-- ENSURE_STEP_MAX_TICKS, so no other task's step that frees room could run: 1211lL4) and
-- no fetch, but "wait" -- a wait yields her to another ready step (task_pool_ensure_step
-- wait_preempted: a pour's insert, a fuel step) -- until ROOM_WAIT_TICKS have passed,
-- then the failure. The wait asks for a slot (upkeep_room.lua: the surplus scan puts away
-- what she holds most of, also while this build is ready: the surplus band waits then).
-- @return string|nil kind, string|nil err
function M.room_wait(t, need)
  t.ctx.room_wait_deadline = t.ctx.room_wait_deadline or {}
  local deadline = t.ctx.room_wait_deadline[need.item]
  if not deadline then
    deadline = game.tick + ROOM_WAIT_TICKS
    t.ctx.room_wait_deadline[need.item] = deadline
    log("[ai-companion] ensure_item: no room in her inventory for " .. need.item .. " -- waiting")
    if t.cid then
      Room.request(t.cid, 1, ROOM_WAIT_TICKS, "room for " .. need.item)
    end
  end
  if game.tick < deadline then
    return "wait"
  end
  return nil, "no room in her inventory for " .. need.item .. " within " .. ROOM_WAIT_TICKS .. " ticks"
end

return M

-- Her put-away with no target (commands/upkeep_surplus.lua): a surplus chest asked of Python and
-- the search held off, logged once.
--   planner(asked, cid, item, count) -- a surplus chest of `item` asked of Python (`asked`:
--     storage.upkeep.surplus.asked, the tick of the last ask per companion and item)
--   no_store(k, item, surplus, have)        -- no chest anywhere takes the item
--   ore_wait(k, item, surplus, have, radius) -- an ore with no chest and no furnace with room
--   closed(cid, item, why) -- the chests of the item with room are closed to her (`why`:
--     surplus_target): it waits and Python is asked for none (P9: a further chest only when none
--     has room), logged once per LOG_TICKS; hold_search(k, item) holds its next search off
--   `k`: the surplus scan's record (s, cid, log_once)
local events = require("commands.events")
local BackOff = require("commands.back_off")
local Logs = require("commands.upkeep_logs")

local M = {}

M.LOG_TICKS = 18000
-- a search that found no store is not repeated sooner than this
M.RESEARCH_TICKS = 1800
local SEARCH_AGAIN = { base = M.RESEARCH_TICKS }

-- (the "surplus" job-end event, one id an item: a reader keeps the last event of a kind and id)
-- at most one an item every LOG_TICKS, so the asks do not crowd the events ring the job ends
-- share. Python plans one at the item's chain start, or in the central store for an item with no
-- consumer.
function M.planner(asked, cid, item, count)
  asked[cid] = asked[cid] or {}
  local book = asked[cid]
  if book[item] and game.tick - book[item] < M.LOG_TICKS then
    return
  end
  book[item] = game.tick
  events.emit({
    kind = "surplus",
    id = cid .. ":" .. item,
    cid = cid,
    status = "nostore",
    item = item,
    count = count,
  })
end

function M.hold_search(k, item)
  BackOff.hold_off(k.s.search[k.cid], item, SEARCH_AGAIN)
end

function M.closed(cid, item, why)
  Logs.log_once("closed", cid, item, M.LOG_TICKS, string.format(
    "upkeep surplus: her surplus of %s waits: its chest with room is closed to her (%s) -- "
      .. "no further chest asked", item, why))
end

-- The search of `item` held off and its surplus chest asked of Python.
local function hold_and_ask(k, item, surplus)
  M.hold_search(k, item)
  M.planner(k.s.asked, k.cid, item, surplus)
end

function M.no_store(k, item, surplus, have)
  hold_and_ask(k, item, surplus)
  k.log_once(
    "nostore",
    k.cid,
    item,
    M.LOG_TICKS,
    string.format(
      "upkeep surplus: %d %s on hand (above its keep) and no store or surplus chest of it "
        .. "with room anywhere -- a surplus chest asked of the planner",
      have,
      item
    )
  )
end

-- (it waits for a furnace; at her inventory's floor the emergency surplus chest takes it)
function M.ore_wait(k, item, surplus, have, radius)
  hold_and_ask(k, item, surplus)
  k.log_once(
    "ore_wait",
    k.cid,
    item,
    M.LOG_TICKS,
    string.format(
      "upkeep surplus: %d %s on hand and no furnace within %d tiles smelting it has room -- "
        .. "it waits for one, its surplus chest asked of the planner (at her inventory's "
        .. "floor the emergency surplus chest takes it)",
      have,
      item,
      radius
    )
  )
end

return M

-- Her put-away with no target (commands/upkeep_surplus.lua): the items no chest takes, kept as a
-- state Python reads (when a chest is built is Python's: factorio-ai central_store_ops), and the
-- search held off, logged once.
--   planner(cid, item, count) -- a search found no chest with room for `count` of `item`: the item
--     is named (storage.upkeep.surplus.asked[cid][item] = {count, tick, since}, since: the
--     surplus-since tick of her own surplus then, nil for a full output's or a clearing's)
--   found(cid, item) -- a search found one: named no more
--   open() -- {[item] = count} of every companion's items named now, for the status
--     (upkeep_status): her surplus while that same surplus lasts, another ask RELIEF_TICKS long
--   no_store(k, item, surplus, have)        -- no chest anywhere takes the item
--   ore_wait(k, item, surplus, have, radius) -- an ore with no chest and no furnace with room
--   closed(cid, item, why) -- the chests of the item with room are closed to her (`why`:
--     surplus_target): it waits and is named no more (P9: a further chest only when none
--     has room), logged once per LOG_TICKS; hold_search(k, item) holds its next search off
--   nowhere(cid, c, item, count, closed) -- no chest takes `count` of what a full output or a
--     clearing of hers gives: asked for as planner does, or told as `closed` when one with room is
--     only closed to her (`closed`: why); her inventory reported when at its floor
--   `k`: the surplus scan's record (s, cid, log_once)
local BackOff = require("commands.back_off")
local InvWatch = require("commands.inventory_watch")
local Logs = require("commands.upkeep_logs")
local Part = require("commands.upkeep_part")

local M = {}

M.LOG_TICKS = 18000
-- a search that found no store is not repeated sooner than this
M.RESEARCH_TICKS = 1800
-- how long a full output's or a clearing's ask stands after its last search: its next search waits
-- for the outputs relieved before it, and nothing tells that its need ended
M.RELIEF_TICKS = 18000
local SEARCH_AGAIN = { base = M.RESEARCH_TICKS }

-- The surplus part's record, its asks and its surplus-since ticks standing.
local function record()
  return Part.record("surplus", { "asked", "since" })
end

function M.planner(cid, item, count)
  local s = record()
  local since = Part.per(s.since, cid)[item]
  Part.per(s.asked, cid)[item] = { count = count, tick = game.tick, since = since }
end

function M.found(cid, item)
  Part.per(record().asked, cid)[item] = nil
end

-- Whether `ask` still stands, `since` the companion's surplus-since tick of its item now (an older
-- save's ask, a bare tick, never does).
local function stands(ask, since)
  if type(ask) ~= "table" then
    return false
  end
  if ask.since then
    return ask.since == since
  end
  return game.tick - ask.tick < M.RELIEF_TICKS
end

function M.open()
  local s, named = record(), {}
  for cid, asks in pairs(s.asked) do
    local since = s.since[cid] or {}
    for item, ask in pairs(asks) do
      if stands(ask, since[item]) then
        named[item] = (named[item] or 0) + ask.count
      end
    end
  end
  return named
end

function M.hold_search(k, item)
  BackOff.hold_off(k.s.search[k.cid], item, SEARCH_AGAIN)
end

function M.closed(cid, item, why)
  M.found(cid, item)
  Logs.log_once("closed", cid, item, M.LOG_TICKS, string.format(
    "upkeep surplus: her surplus of %s waits: its chest with room is closed to her (%s) -- "
      .. "no further chest asked", item, why))
end

function M.nowhere(cid, c, item, count, closed)
  if closed then
    M.closed(cid, item, closed)
  else
    M.planner(cid, item, count)
  end
  -- (a character with no main inventory has none to report)
  local inv = c.entity.get_main_inventory()
  if inv then
    InvWatch.report(cid, inv)
  end
end

-- The search of `item` held off and its missing surplus chest named to Python.
local function hold_and_ask(k, item, surplus)
  M.hold_search(k, item)
  M.planner(k.cid, item, surplus)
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

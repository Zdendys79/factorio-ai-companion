-- Her material from the drills' supply chests (Zdendys 2026-11-09, factorio-ai
-- docs/no_hand_mining.md: neither coal nor anything else is mined by hand once a drill
-- of it can be had -- too few drills or stocks: more are built). Shared by the fuel
-- upkeep's getting coal (commands/upkeep_fetch.lua), a build's ensure_item
-- (commands/task_pool_ensure_item.lua) and the furnace feed (commands/upkeep_feed.lua):
-- - can_be_had(c, item): a drill of her force within RADIUS of her, mining `item` now (working, at
--   low power, or its output full) into a plain chest that is a store of it (upkeep_feeds.is_store)
--   and hers to have (item_sources.usable_place: in no danger; one no walk reached lately opens
--   again by itself, so its drill still counts) -- read again after RECHECK_TICKS or a RECHECK_MOVE
--   walk;
-- - drill_mines(cid, c, item): the same for a drill dropping anywhere (a furnace, a belt), itself
--   hers to have;
-- - report(cid, item, short, mining): the one record of a shortage for the controller,
--   whichever part of hers met it -- the fuel fetch, a build's step, a feed, her stock's
--   top-up that keeps failing: not got (nothing is mined then) or, mining = true, mined by hand for
--   want of a drill with a chest. Kept KEEP_TICKS unless cleared, read by shorts(cid) for
--   /fac_upkeep's status (shortages);
-- - clear(cid, item): that shortage over; whether it is (a task still waiting for it keeps it).
local u = require("commands.init")
local base_map = require("commands.base_map")
local F = require("commands.upkeep_feeds")
local Sources = require("commands.item_sources")
local task_book = require("commands.task_book")

local M = {}

M.RADIUS = 300
M.RECHECK_TICKS = 3600
M.RECHECK_MOVE = 50
M.KEEP_TICKS = 18000

-- the drill statuses in which a drill makes its material (a full chest is a store too)
local MINING = {
  [defines.entity_status.working] = true,
  [defines.entity_status.low_power] = true,
  [defines.entity_status.waiting_for_space_in_destination] = true,
}

-- storage.supply_stores = {drill = {[cid] = {[item] = {tick, yes, x, y}}}, mines = (the
--   same, any drill),
--   short = {[cid] = {[item] = {short, tick, mining}}}}
local function book(name, cid)
  storage.supply_stores = storage.supply_stores or {}
  storage.supply_stores[name] = storage.supply_stores[name] or {}
  storage.supply_stores[name][cid] = storage.supply_stores[name][cid] or {}
  return storage.supply_stores[name][cid]
end

-- Whether drill `d` drops into a plain chest that is a store of `item` and hers to have: she takes
-- from the chest, so a drill whose chest lies in a danger gives her nothing.
local function fills_usable_store(d, surface, force, item)
  for _, chest in
    pairs(surface.find_entities_filtered { position = d.drop_position, type = "container", force = force })
  do
    if Sources.usable_place(chest) and F.is_store(chest, item) then
      return true
    end
  end
  return false
end

-- Whether a drill of her force within RADIUS of `pos` mines `item` now, hers to have; with
-- `into_store` one filling such a store.
local function drill_mining(surface, force, pos, item, into_store)
  for _, d in
    pairs(base_map.find {
      surface = surface,
      type = "mining-drill",
      position = pos,
      radius = M.RADIUS,
      force = force,
    })
  do
    if d.valid and MINING[d.status] and F.mines_item(d, item) then
      local gives
      if into_store then
        gives = fills_usable_store(d, surface, force, item)
      else
        gives = Sources.usable_place(d)
      end
      if gives then
        return true
      end
    end
  end
  return false
end

-- The answer of drill_mining for companion cid, kept in the book `name` until
-- RECHECK_TICKS passed or she walked RECHECK_MOVE.
local function cached(name, cid, c, item, into_store)
  local seen_book = book(name, cid)
  local pos = c.entity.position
  local seen = seen_book[item]
  if
    seen
    and game.tick - seen.tick < M.RECHECK_TICKS
    and seen.x
    and u.distance(pos, { x = seen.x, y = seen.y }) < M.RECHECK_MOVE
  then
    return seen.yes
  end
  local yes = drill_mining(c.entity.surface, c.entity.force, pos, item, into_store)
  seen_book[item] = { tick = game.tick, yes = yes, x = pos.x, y = pos.y }
  return yes
end

-- Whether a drill of `item` can be had by companion cid (c: her record; module header).
function M.can_be_had(cid, c, item)
  return cached("drill", cid, c, item, true)
end

-- Whether any drill of `item` mines near companion cid, whatever it drops into: once one
-- does, the ore is being made and is no longer mined by hand to feed a furnace (P4).
function M.drill_mines(cid, c, item)
  return cached("mines", cid, c, item, false)
end

-- A shortage of `item` for the controller (module header).
function M.report(cid, item, short, mining)
  book("short", cid)[item] = { short = short, tick = game.tick, mining = mining or nil }
end

-- The shortage of `item` over (a step got it, the fuel fetch's search began anew or is not due):
-- dropped unless it is a hand mining's (that one says a drill with a chest is wanted,
-- KEEP_TICKS) or another active task of hers still waits for it (review: a taken-over
-- waiting step's shortage was cleared by another task's step). Returns false while such a task keeps
-- it, else true: the caller has nothing left to end.
function M.clear(cid, item)
  local s = storage.supply_stores and storage.supply_stores.short
  local entry = s and s[cid] and s[cid][item]
  if not entry or entry.mining then
    return true
  end
  for _, t in task_book.open_of(cid) do
    if t.ctx and t.ctx.raw_wait_deadline and t.ctx.raw_wait_deadline[item] then
      return false
    end
  end
  s[cid][item] = nil
  return true
end

-- The shortages of cid reported within KEEP_TICKS: {[item] = {short, tick, mining}}
-- (older ones dropped; the books of a companion no longer there too -- review).
function M.shorts(cid)
  for _, name in ipairs({ "drill", "mines", "short" }) do
    for other in pairs((storage.supply_stores and storage.supply_stores[name]) or {}) do
      if other ~= cid and not (storage.companions and storage.companions[other]) then
        storage.supply_stores[name][other] = nil
      end
    end
  end
  local b = book("short", cid)
  for item, s in pairs(b) do
    if game.tick - s.tick >= M.KEEP_TICKS then
      b[item] = nil
    end
  end
  return b
end

return M

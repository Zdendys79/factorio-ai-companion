-- Her material from the drills' supply chests and full belts (Zdendys 2026-11-09, factorio-ai
-- docs/no_hand_mining.md: neither coal nor anything else is mined by hand once a drill
-- of it can be had -- too few drills or stocks: more are built). Shared by the fuel
-- upkeep's getting coal (commands/upkeep_fetch_trip.lua), a build's ensure_item
-- (commands/task_pool_ensure_item.lua, task_pool_fetch.lua) and the furnace feed
-- (commands/upkeep_feed.lua):
-- - can_be_had(c, item): a drill of her force within RADIUS of her, mining `item` now (working, at
--   low power, or its output full) into a plain chest that is a store of it (upkeep_feeds.is_store),
--   the chest hers to have (item_sources.usable_place: in no danger; one no walk reached lately opens
--   again by itself, so its drill still counts) -- read again after RECHECK_TICKS or a RECHECK_MOVE
--   walk --, or onto a belt that refills (belt_refills);
-- - belt_ends(c, item): the ends within RADIUS of her of the belts such drills drop onto, or an
--   inserter puts the product of a machine at work onto (a furnace row's plates, a line's gears), full or
--   not: what stands there is item_sources' answer. A belt nothing brings any of it to is none:
--   what lies on it is its consumers' last;
-- - belt_refills(c, item): whether one of those ends, hers to have, gives enough of it for a walk
--   (item_sources.share_of, MIN_TAKE) or did within RECHECK_TICKS: such a belt gets more than its consumers
--   take, so an end she has just emptied fills up again and nobody mines beside it meanwhile;
-- - drill_mines(cid, c, item): the same for a drill dropping anywhere (a furnace, a belt), itself
--   hers to have;
-- - report(cid, item, short, mining): the one record of a shortage for the controller,
--   whichever part of hers met it -- the fuel fetch, a build's step, a feed, her stock's
--   top-up that keeps failing: not got (nothing is mined then) or, mining = true, mined by hand for
--   want of a drill with a chest or a full belt. Kept KEEP_TICKS unless cleared, read by shorts(cid) for
--   /fac_upkeep's status (shortages);
-- - clear(cid, item): that shortage over; whether it is (a task still waiting for it keeps it).
local u = require("commands.init")
local base_map = require("commands.base_map")
local belt_stock = require("commands.belt_stock")
local F = require("commands.upkeep_feeds")
local Sources = require("commands.item_sources")
local task_book = require("commands.task_book")
local kinds = require("commands.entity_kinds")
local recipe_fit = require("commands.recipe_fit")

local M = {}

M.RADIUS = 300
M.RECHECK_TICKS = 3600
M.RECHECK_MOVE = 50
M.KEEP_TICKS = 18000
M.ENDS_TICKS = 600 -- how long the ends found of an item's belts are kept

-- the drill statuses in which a drill makes its material (a full chest is a store too)
local MINING = {
  [defines.entity_status.working] = true,
  [defines.entity_status.low_power] = true,
  [defines.entity_status.waiting_for_space_in_destination] = true,
}

-- the machine statuses in which a machine makes its product (a full output is made and waits)
local MAKING = {
  [defines.entity_status.working] = true,
  [defines.entity_status.low_power] = true,
  [defines.entity_status.full_output] = true,
}

-- storage.supply_stores = {drill = {[cid] = {[item] = {tick, yes, x, y}}}, mines = (the
--   same, any drill),
--   short = {[cid] = {[item] = {short, tick, mining}}},
--   ends = {["surface|force|item"] = {tick, list = {{last = the belt's last tile, full_tick = when it
--   last gave MIN_TAKE, or nil}}}}}
local function book(name, cid)
  storage.supply_stores = storage.supply_stores or {}
  storage.supply_stores[name] = storage.supply_stores[name] or {}
  storage.supply_stores[name][cid] = storage.supply_stores[name][cid] or {}
  return storage.supply_stores[name][cid]
end

-- Whether drill `d` drops into a plain chest that is a store of `item` and hers to have: she takes
-- from the chest, so a drill whose chest lies in a danger gives her nothing.
local function fills_usable_store(d, surface, force, item)
  local under = { position = d.drop_position, type = kinds.PLAIN_CHESTS, force = force }
  for _, chest in pairs(surface.find_entities_filtered(under)) do
    if Sources.usable_place(chest) and F.is_store(chest, item) then
      return true
    end
  end
  return false
end

-- The drills of her force on her surface that mine `item` now.
local function drills_of(c, item)
  local drills = {}
  local all = base_map.find { surface = c.entity.surface, type = "mining-drill", force = c.entity.force }
  for _, d in pairs(all) do
    if d.valid and MINING[d.status] and F.mines_item(d, item) then
      drills[#drills + 1] = d
    end
  end
  return drills
end

local function near_her(c, entity)
  return u.distance(c.entity.position, entity.position) <= M.RADIUS
end

-- Whether the inserter `arm` puts `item` of a machine's making onto a belt.
local function lays_product(arm, item)
  local from, to = arm.pickup_target, arm.drop_target
  if not (from and to and MAKING[from.status] and kinds.IS_MAKER[from.type] and kinds.IS_BELT[to.type]) then
    return false
  end
  local recipe = recipe_fit.of_machine(from)
  return recipe ~= nil and recipe_fit.makes(recipe, item)
end

-- The belts of her force on her surface that `item` comes onto from where it is made: below its drills
-- and before the inserters that empty its machines.
local function filled_belts(c, item)
  local surface, force, belts = c.entity.surface, c.entity.force, {}
  for _, d in ipairs(drills_of(c, item)) do
    local under = { position = d.drop_position, type = kinds.BELTS, force = force }
    for _, belt in pairs(surface.find_entities_filtered(under)) do
      belts[#belts + 1] = belt
    end
  end
  for _, arm in pairs(base_map.find { surface = surface, type = "inserter", force = force }) do
    if arm.valid and lays_product(arm, item) then
      belts[#belts + 1] = arm.drop_target
    end
  end
  return belts
end

-- The ends of the belts `item` comes onto, each once.
local function follow_belts(c, item)
  local ends, followed = {}, {}
  for _, belt in ipairs(filled_belts(c, item)) do
    belt_stock.ends_below(belt, followed, ends)
  end
  return ends
end

-- The ends of the belts `item` comes onto on her surface, as the book `ends` keeps them for
-- ENDS_TICKS: every search for an item asks for them, and what a place holds is read apart.
local function ends_book(c, item)
  storage.supply_stores = storage.supply_stores or {}
  local kept = storage.supply_stores.ends or {}
  storage.supply_stores.ends = kept
  local key = c.entity.surface.index .. "|" .. c.entity.force.index .. "|" .. item
  local before = kept[key]
  if before and game.tick - before.tick < M.ENDS_TICKS then
    return before.list
  end
  local full_ticks = {}
  for _, entry in ipairs(before and before.list or {}) do
    if entry.last.valid then
      full_ticks[entry.last.unit_number] = entry.full_tick
    end
  end
  local list = {}
  for _, last in ipairs(follow_belts(c, item)) do
    list[#list + 1] = { last = last, full_tick = full_ticks[last.unit_number] }
  end
  kept[key] = { tick = game.tick, list = list }
  return list
end

-- Whether the end `entry` of the book gives enough of `item` for a walk now, noted there.
local function stands_full(entry, item)
  if Sources.share_of(entry.last, item) < Sources.MIN_TAKE then
    return false
  end
  entry.full_tick = game.tick
  return true
end

function M.belt_ends(c, item)
  local ends = {}
  for _, entry in ipairs(ends_book(c, item)) do
    if entry.last.valid and near_her(c, entry.last) then
      stands_full(entry, item)
      ends[#ends + 1] = entry.last
    end
  end
  return ends
end

function M.belt_refills(c, item)
  for _, entry in ipairs(ends_book(c, item)) do
    if entry.last.valid and near_her(c, entry.last) then
      local lately = entry.full_tick and game.tick - entry.full_tick < M.RECHECK_TICKS
      if (lately or stands_full(entry, item)) and Sources.usable_place(entry.last) then
        return true
      end
    end
  end
  return false
end

-- Whether one of `drills` gives her `item` from a store it fills.
local function fills_chest(c, drills, item)
  for _, d in ipairs(drills) do
    if fills_usable_store(d, c.entity.surface, c.entity.force, item) then
      return true
    end
  end
  return false
end

-- Whether one of `drills` stands where she may go.
local function any_usable(_, drills)
  for _, d in ipairs(drills) do
    if Sources.usable_place(d) then
      return true
    end
  end
  return false
end

-- What `judge` says of the drills mining `item` near companion cid, kept in the book `name` until
-- RECHECK_TICKS passed or she walked RECHECK_MOVE.
local function cached(name, cid, c, item, judge)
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
  local near = {}
  for _, d in ipairs(drills_of(c, item)) do
    if near_her(c, d) then
      near[#near + 1] = d
    end
  end
  local yes = judge(c, near, item)
  seen_book[item] = { tick = game.tick, yes = yes, x = pos.x, y = pos.y }
  return yes
end

-- Whether a drill of `item` can be had by companion cid (c: her record; module header).
function M.can_be_had(cid, c, item)
  return cached("drill", cid, c, item, fills_chest) or M.belt_refills(c, item)
end

-- Whether any drill of `item` mines near companion cid, whatever it drops into: once one
-- does, the ore is being made and is no longer mined by hand to feed a furnace (P4).
function M.drill_mines(cid, c, item)
  return cached("mines", cid, c, item, any_usable)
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

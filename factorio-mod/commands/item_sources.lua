-- May she take from, or go to, this place (factorio-ai docs/game_principles.md P4: no step walks her
-- into a danger; P9: whose output or chest may be taken from).
--
-- Why: the fetch of a build's material, the coal trip, her stock band, the side feeds, the relief,
-- the put-away and the lab fill each look for a place of their own kind and rank it their own way,
-- but whether she may go there, and how much she may take there, is one question with one answer: a
-- place closed to one of them is closed to all.
-- What:
-- - source_inv(e): the inventory a place gives from (a machine's output, a chest's chest);
-- - share_of(e, item, task_id): how many of `item` she may take from the place `e`: nothing of one
--   the controller loads itself (upkeep_feed_regs "own" / "loading") or an open stock task (another
--   than `task_id`, the asking step's own) is about to take the item from; a chest its store share
--   (upkeep_feeds.store_share: a coal drill's chest less its partner's keep); a machine all its
--   output, unless an inserter picks from it;
-- - open_place(e): whether she may walk to `e`: valid, not in a seen nest's or a camp's danger
--   (task_pool_hold_refusal.place_danger), not in the book of places no walk reached -- or false,
--   why it is closed, as words, and whether that book alone closes it (true: it opens again by
--   itself, so what it holds is no shortage);
-- - usable_place(e): whether what `e` gives counts as hers to have: open to her, or closed only for a
--   time;
-- - pick(places, item, want, pos, held): of `places` (each holding held(e) of the item: the caller's
--   own candidates, 0 for none of them) the one to take `want` from: the nearest to `pos` giving the
--   whole of it, else the nearest giving MIN_TAKE (or the whole, when less); then the nearest giving
--   MIN_TAKE -- each {entity, count, distance} or nil --, and why one of them holding enough is
--   closed, or nil;
-- - note_miss(place): a walk to the place "x,y" ran past its deadline: STORE_MISSES of them and it
--   is closed for UNREACHABLE_TICKS (true: closed now); note_take(place): she took from it, its
--   misses forgotten; left_out(e): whether it stands in that book.
local u = require("commands.init")
local F = require("commands.upkeep_feeds")
local Regs = require("commands.upkeep_feed_regs")
local hold_refusal = require("commands.task_pool_hold_refusal")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.MIN_TAKE = 10 -- a place giving less (unless the whole amount) is not worth a walk
M.STORE_MISSES = 2 -- a place's walks past their deadline before it is closed
M.UNREACHABLE_TICKS = 18000 -- how long a place no walk reached stays closed

local MACHINE_TYPES = { furnace = true, ["assembling-machine"] = true }

function M.source_inv(e)
  return e.get_inventory(
    MACHINE_TYPES[e.type] and defines.inventory.crafter_output or defines.inventory.chest
  )
end

-- Whether an open stock task of any companion (storage.upkeep.stock, upkeep_stock.lua) takes `item`
-- from the place `place` ("x,y"): emptied by another part it would fail and hold a good source off.
-- The task `own` asks for itself.
local function claimed(place, item, own)
  local stock = storage.upkeep and storage.upkeep.stock
  for cid, from in pairs((stock and stock.from) or {}) do
    local task_id = stock.tasks and stock.tasks[cid] and stock.tasks[cid][item]
    local t = task_id and storage.tasks[task_id]
    if from[item] == place and task_id ~= own and t and t.status == "active" then
      return true
    end
  end
  return false
end

function M.share_of(e, item, task_id)
  if Regs.own(e) or claimed(pos_key(e.position), item, task_id) then
    return 0
  end
  if not MACHINE_TYPES[e.type] then
    return F.store_share(e, item)
  end
  local inv = M.source_inv(e)
  local count = inv and inv.get_item_count(item) or 0
  return count > 0 and not F.picked_from(e) and count or 0
end

-- storage.fetch_unreachable = {["x,y"] = the tick the place may be walked to again}
function M.left_out(e)
  local until_tick = (storage.fetch_unreachable or {})[pos_key(e.position)]
  return until_tick ~= nil and game.tick < until_tick
end

function M.open_place(e)
  if not e.valid then
    return false, "it is gone"
  end
  local danger = hold_refusal.place_danger(e.surface.index, e.position)
  if danger then
    return false, "the place at " .. pos_key(e.position) .. " lies in " .. danger
  end
  if M.left_out(e) then
    return false, "no walk reached the place at " .. pos_key(e.position) .. " lately", true
  end
  return true
end

function M.usable_place(e)
  local open, _, for_a_time = M.open_place(e)
  return open or for_a_time == true
end

-- `found` when it gives `enough` and lies nearer than `best` (nil: none yet), else `best`.
local function nearer_of(best, found, enough)
  if found.count >= enough and (not best or found.distance < best.distance) then
    return found
  end
  return best
end

function M.pick(places, item, want, pos, held)
  local least = math.min(M.MIN_TAKE, want)
  local whole, some, closed
  for _, e in pairs(places) do
    local count = e.valid and held(e) or 0
    local found = count >= least and { entity = e, count = count, distance = u.distance(pos, e.position) }
    -- (what she may take of it: area searches, so read only for a nearer candidate)
    if found and (nearer_of(some, found, least) == found or nearer_of(whole, found, want) == found) then
      local open, why = M.open_place(e)
      closed = closed or why
      found.count = open and M.share_of(e, item) or 0
      whole, some = nearer_of(whole, found, want), nearer_of(some, found, least)
    end
  end
  return whole or some, some, closed
end

-- The misses of each place: storage.fetch_place_misses = {["x,y"] = its walks in a row past their
-- deadline}.
function M.note_miss(place)
  storage.fetch_place_misses = storage.fetch_place_misses or {}
  local misses = (storage.fetch_place_misses[place] or 0) + 1
  if misses < M.STORE_MISSES then
    storage.fetch_place_misses[place] = misses
    return false
  end
  storage.fetch_place_misses[place] = nil
  storage.fetch_unreachable = storage.fetch_unreachable or {}
  for other, until_tick in pairs(storage.fetch_unreachable) do
    if game.tick >= until_tick then
      storage.fetch_unreachable[other] = nil
    end
  end
  storage.fetch_unreachable[place] = game.tick + M.UNREACHABLE_TICKS
  return true
end

function M.note_take(place)
  if storage.fetch_place_misses then
    storage.fetch_place_misses[place] = nil
  end
end

return M

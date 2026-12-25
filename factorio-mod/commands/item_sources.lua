-- May she take from, or go to, this place (factorio-ai docs/game_principles.md P4: no step walks her
-- into a danger; P9: whose output or chest may be taken from).
--
-- Why: the fetch of a build's material, the coal trip, her stock band, the side feeds, the relief,
-- the put-away and the lab fill each look for a place of their own kind and rank it their own way,
-- but whether she may go there, and how much she may take there, is one question with one answer: a
-- place closed to one of them is closed to all.
-- What:
-- - source_inv(e): the inventory a place gives from (a machine's output, a chest's chest);
-- - held(e, item): how many of `item` the place `e` holds: in that inventory, or standing at a full
--   belt's end (belt_stock);
-- - share_of(e, item, task_id): how many of `item` she may take from the place `e`: nothing of one
--   an open stock task (another than `task_id`, the asking step's own) is about to take the item
--   from; a chest its store share (upkeep_feeds.store_share: a coal drill's less its partner's keep);
--   a full belt's end all that stands there; a machine all its output, unless an inserter picks from it;
-- - share_there(e, item, task_id): how many she may take once she has come to `e`: its share_of, and
--   of a line's furnace (every inserter picking from it drops onto a belt) the output too: what the
--   belt cannot take stays in it, and she may take plates from a furnace nearer than the supply
--   chest (Zdendys, docs/line_growth.md). pick judges the nearness; the relief asks share_of: a full
--   line furnace is no output it empties;
-- - all_places(c): every place of her force on her surface that may hold a material;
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
--   closed, or nil. A line's furnace is one of them only when it is nearer than the nearest other
--   place giving MIN_TAKE;
-- - note_miss(place): a walk to the place "x,y" ran past its deadline: STORE_MISSES of them and it
--   is closed for UNREACHABLE_TICKS (true: closed now); note_take(place): she took from it, its
--   misses forgotten; left_out(e): whether it stands in that book.
local u = require("commands.init")
local belt_stock = require("commands.belt_stock")
local F = require("commands.upkeep_feeds")
local links = require("commands.machine_links")
local hold_refusal = require("commands.task_pool_hold_refusal")
local pos_key = require("commands.map_keys").pos_key
local kinds = require("commands.entity_kinds")

local M = {}

M.MIN_TAKE = 10 -- a place giving less (unless the whole amount) is not worth a walk
M.STORE_MISSES = 2 -- a place's walks past their deadline before it is closed
M.UNREACHABLE_TICKS = 18000 -- how long a place no walk reached stays closed

-- The types of the lists `first` and `second` as one list.
local function joined(first, second)
  local types = {}
  for _, list in ipairs({ first, second }) do
    for _, entity_type in ipairs(list) do
      types[#types + 1] = entity_type
    end
  end
  return types
end

M.SOURCE_TYPES = joined(kinds.MAKERS, kinds.CHESTS)
-- (with a belt's full end, a place only where a drill or a machine of ours feeds it: supply_stores.belt_ends)
M.PLACE_TYPES = joined(M.SOURCE_TYPES, { "transport-belt" })

function M.all_places(c)
  return c.entity.surface.find_entities_filtered { type = M.SOURCE_TYPES, force = c.entity.force }
end

function M.source_inv(e)
  return e.get_inventory(
    kinds.IS_MAKER[e.type] and defines.inventory.crafter_output or defines.inventory.chest
  )
end

function M.held(e, item)
  if e.type == "transport-belt" then
    return belt_stock.count(e, item)
  end
  local inv = M.source_inv(e)
  return inv and inv.get_item_count(item) or 0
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

-- Whether `e` is a line's furnace: inserters pick from it, each onto a belt -- none into a machine or
-- a chest, whose supply its output is.
local function line_furnace(e)
  local feeds_belt = false
  for _, ins in ipairs(e.type == "furnace" and links.out_of(e) or {}) do
    local into = links.target_of(ins)
    if into and not F.BELT_TYPES[into.type] then
      return false
    end
    feeds_belt = feeds_belt or into ~= nil
  end
  return feeds_belt
end

-- How many of `item` the place `e` gives (module header); `with_line`: a line's furnace too.
local function share(e, item, task_id, with_line)
  if claimed(pos_key(e.position), item, task_id) then
    return 0
  end
  if e.type == "transport-belt" then
    return M.held(e, item)
  end
  if not kinds.IS_MAKER[e.type] then
    return F.store_share(e, item)
  end
  local inv = M.source_inv(e)
  local count = inv and inv.get_item_count(item) or 0
  if count > 0 and (not links.picked_from(e) or (with_line and line_furnace(e))) then
    return count
  end
  return 0
end

function M.share_of(e, item, task_id)
  return share(e, item, task_id, false)
end

function M.share_there(e, item, task_id)
  return share(e, item, task_id, true)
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

-- The places of `places` nearer than `limit` judged by what `gives(e, item)` says each gives, into
-- the search `k` ({item, want, least, pos, held}; found so far: whole, some, closed): pick's answers.
-- Returns the furnaces that hold enough and give nothing.
local function judge(k, places, gives, limit)
  local refused = {}
  for _, e in pairs(places) do
    local count = e.valid and k.held(e) or 0
    local found = count >= k.least and { entity = e, count = count, distance = u.distance(k.pos, e.position) }
    -- (what she may take of it: area searches, so read only for a nearer candidate)
    if
      found
      and found.distance < limit
      and (nearer_of(k.some, found, k.least) == found or nearer_of(k.whole, found, k.want) == found)
    then
      local open, why = M.open_place(e)
      k.closed = k.closed or why
      found.count = open and gives(e, k.item) or 0
      if open and found.count == 0 and e.type == "furnace" then
        refused[#refused + 1] = e
      end
      k.whole, k.some = nearer_of(k.whole, found, k.want), nearer_of(k.some, found, k.least)
    end
  end
  return refused
end

function M.pick(places, item, want, pos, held)
  local k = { item = item, want = want, least = math.min(M.MIN_TAKE, want), pos = pos, held = held }
  local refused = judge(k, places, M.share_of, math.huge)
  judge(k, refused, M.share_there, k.some and k.some.distance or math.huge)
  return k.whole or k.some, k.some, k.closed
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

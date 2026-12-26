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
-- - share_of(e, item, task_id): how many of `item` she may take from the place `e`: what it offers less
--   what the open takes of her stock and her coal fetches, any companion's, are about to lift there -- to a
--   take under way (`task_id`: its task) less what those planned before it are. A chest offers its store
--   share (upkeep_feeds.store_share: a coal drill's less its partner's keep);
--   a full belt's end all that stands there, but of fuel at the end of a belt a boiler takes from half
--   of it at most (boiler_belts: the plant's reserve, P15); a machine all its output, unless an inserter
--   picks from it;
-- - is_claimed(e, item): whether such a take is open there: what it gives less of now it may give again;
-- - share_there(e, item, task_id): how many she may take once she has come to `e`: its share_of, and
--   of a line's furnace (every inserter picking from it drops onto a belt) the output too: what the
--   belt cannot take stays in it, and she may take plates from a furnace nearer than the supply
--   chest (Zdendys, docs/line_growth.md). pick judges the nearness; the relief asks share_of: a full
--   line furnace is no output it empties;
-- - holders(c, item), count_held(c, item): the machines and chests of her force on her surface that hold any
--   of `item`, and how many of it they hold together, open to her or not -- read once a tick for every
--   companion and every item (a scan asks for a dozen of them, of hundreds of places). What a place holds or
--   gives now is asked of the place itself (held, share_there);
-- - worth(e, item): how many of `item` she may take from the place `e` when that is worth a walk (MIN_TAKE)
--   and the place open to her, else 0; worth_there(c, item): of all the holders together, once a tick too;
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
local base_map = require("commands.base_map")
local belt_stock = require("commands.belt_stock")
local boiler_belts = require("commands.boiler_belts")
local Fuel = require("commands.fuel_items")
local F = require("commands.upkeep_feeds")
local links = require("commands.machine_links")
local hold_refusal = require("commands.task_pool_hold_refusal")
local pos_key = require("commands.map_keys").pos_key
local kinds = require("commands.entity_kinds")

local M = {}

M.MIN_TAKE = 5 -- a place giving less (unless the whole amount) is not worth a walk: a build's and her coal's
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

-- What the places `places` hold: {[item] = {places = those that hold any of it, count = of it in all}}.
local function contents_of(places)
  local items = {}
  for _, e in ipairs(places) do
    local inv = M.source_inv(e)
    for _, stack in pairs(inv and inv.get_contents() or {}) do
      local held = items[stack.name] or { places = {}, count = 0 }
      items[stack.name] = held
      held.count = held.count + stack.count
      if held.places[#held.places] ~= e then -- (one item of two qualities: one place)
        held.places[#held.places + 1] = e
      end
    end
  end
  return items
end

-- What was read of the places this tick, by surface and force: {items = contents_of's, worth = {[item] =
-- {["x,y"] = open_worth's}}}. Of one tick alone, so no part of a save.
local read = { tick = nil, by = {} }

local function read_now(c)
  if read.tick ~= game.tick then
    read = { tick = game.tick, by = {} }
  end
  local surface, force = c.entity.surface, c.entity.force
  local key = surface.index .. "|" .. force.index
  if not read.by[key] then
    local places = base_map.find { surface = surface, force = force, type = M.SOURCE_TYPES }
    read.by[key] = { items = contents_of(places), worth = {} }
  end
  return read.by[key]
end

local function held_now(c, item)
  return read_now(c).items[item] or { places = {}, count = 0 }
end

function M.holders(c, item)
  local standing = {}
  for _, e in ipairs(held_now(c, item).places) do
    standing[#standing + 1] = e.valid and e or nil -- (one may be gone since it was read)
  end
  return standing
end

function M.count_held(c, item)
  return held_now(c, item).count
end

-- The tasks that claim what they are about to take: every companion's stock tasks (upkeep_stock.lua) and coal
-- fetch (upkeep_fetch.lua), as a list of ids.
local function claiming_tasks()
  local upkeep, ids = storage.upkeep or {}, {}
  for _, by_item in pairs(upkeep.stock and upkeep.stock.tasks or {}) do
    for _, task_id in pairs(by_item) do
      ids[#ids + 1] = task_id
    end
  end
  for _, fetch in pairs(upkeep.fetch or {}) do
    ids[#ids + 1] = fetch.task_id
  end
  return ids
end

-- What the steps ahead of the task `t` take of `item` from places of their own, added to `taken`.
local function add_takes(taken, t, item)
  for i = t.cursor or 1, #t.steps do
    local step = t.steps[i]
    if step.item == item and step.x and step.y then
      local place = pos_key(step)
      taken[place] = (taken[place] or 0) + (step.count or 1)
    end
  end
end

-- What of `item` is claimed at each place ({["x,y"] = count}; module header, share_of): two companions sent
-- for the same few of it walk for nothing, and a good source is held off. Of two claims the older one stands,
-- so a take under way (`own`: its task's id) goes by those before it alone.
local function claims(item, own)
  local taken = {}
  for _, task_id in ipairs(claiming_tasks()) do
    local t = storage.tasks[task_id]
    if t and t.status == "active" and task_id < (own or math.huge) then
      add_takes(taken, t, item)
    end
  end
  return taken
end

-- What of the `count` offered at the place `e` no claim of `taken` (claims) is about to lift.
local function unclaimed(e, count, taken)
  return math.max(0, count - (taken[pos_key(e.position)] or 0))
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

-- How many of `item` she may take from the belt's end `last` (module header).
local function belt_share(last, item)
  local stands = M.held(last, item)
  if stands > 0 and Fuel.is_chemical(item) and boiler_belts.is_end(last) then
    return math.floor(stands / 2)
  end
  return stands
end

-- How many of `item` the place `e` gives, whoever is about to take it (module header); `with_line`: a line's
-- furnace too.
local function offered(e, item, with_line)
  if e.type == "transport-belt" then
    return belt_share(e, item)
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

function M.is_claimed(e, item)
  return claims(item)[pos_key(e.position)] ~= nil
end

function M.share_of(e, item, task_id)
  return unclaimed(e, offered(e, item, false), claims(item, task_id))
end

function M.share_there(e, item, task_id)
  return unclaimed(e, offered(e, item, true), claims(item, task_id))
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

-- What a walk to the open place `e` is worth, whoever is about to take it (module header). Cheap first: what
-- it holds is one word of the engine's, a danger three books, what it gives area searches.
local function open_worth(e, item)
  if not e.valid or M.held(e, item) < M.MIN_TAKE or not M.open_place(e) then
    return 0
  end
  local count = offered(e, item, true)
  return count >= M.MIN_TAKE and count or 0
end

function M.worth(e, item)
  local count = unclaimed(e, open_worth(e, item), claims(item))
  return count >= M.MIN_TAKE and count or 0
end

function M.worth_there(c, item)
  local worth, total = read_now(c).worth, 0
  if not worth[item] then
    worth[item] = {}
    for _, e in ipairs(M.holders(c, item)) do
      local count = open_worth(e, item)
      worth[item][pos_key(e.position)] = count > 0 and count or nil
    end
  end
  local taken = claims(item) -- (one may have been made this tick)
  for place, count in pairs(worth[item]) do
    local left = count - (taken[place] or 0)
    total = total + (left >= M.MIN_TAKE and left or 0)
  end
  return total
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

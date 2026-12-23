-- The search of a nest's backline arc carried over clearing orders (factorio-ai docs/combat.md
-- "The backline's geometry"; P28 with B1, B2).
--
-- Why: an arc's search tests every place of every radius it steps through -- each test a few
-- entity reads (the units in sight, the ground) -- and a nest spread wide or a turret's long range
-- (a mod's) gives thousands of them; done in one tick, the game stalls.
-- What:
-- - BUDGET: the places one order tests at most before its search stops at the next radius (the
--   rest carried on to the next order); one radius is always finished, so a search ends;
-- - key(parts, count, clear, seen): what a search is made under -- the nest's parts, the turrets'
--   count, the clearance and the units' sight (her speed, which moves the gather point and the
--   outer radius with every tile she steps on, is not in it: the search keeps those of its start);
-- - resume(centre, parts, key, fresh): the carried search of the nest `parts` (found by a part
--   they share: a nest grown keeps it, under its new centre) under the same key, or `fresh` (the
--   caller's new one: from the first radius); `tested` counts this order's places; the nest's
--   carried orders (`orders`) count on over a new key or centre, so a search its inputs restart
--   again and again still ends;
-- - bound(search, count): the orders a whole search takes at most -- every place of every radius
--   from its first to its outer (nest_turret_spots.places_along) by BUDGET (B2: past it the search
--   ends as a refusal);
-- - keep(search): the search carried on to the next order of its nest -- one per nest, so nests
--   ordered in turn (the build's turn, a nest within reach off it) go on each with its own;
--   forget(search): dropped (it found its arc or ran out); a search of a nest one of whose parts
--   is gone (nest_book.entity_of: destroyed, or its centre moved with it) is dropped on any read;
-- - told(tally): the tally of places by first failed test, the most first ("near the nest 12, ...").
local spots = require("commands.nest_turret_spots")
local nest_book = require("commands.nest_book")

local M = {}

M.BUDGET = 300 -- places per order: a share of one tick's time, the search's rest on later orders

-- The book's name of the nest round `centre`.
local function nest_of(centre)
  return string.format("%.0f,%.0f", centre.x, centre.y)
end

function M.key(parts, count, clear, seen)
  local list = {}
  for _, rec in ipairs(parts) do
    list[#list + 1] = rec.unit
  end
  table.sort(list)
  return string.format("%s|%d|%.1f|%.1f", table.concat(list, ","), count, clear, seen)
end

-- Whether every part `units` of a kept search still stands.
local function standing(units)
  for _, unit in ipairs(units) do
    if not nest_book.entity_of(unit) then
      return false
    end
  end
  return true
end

-- The book of carried searches (nest -> search), every one of a nest with a part gone dropped (a
-- single search of an older version: started afresh).
local function book()
  local entries = storage.nest_arc_search
  if type(entries) ~= "table" or type(entries.nest) == "string" then
    entries = {}
    storage.nest_arc_search = entries
  end
  for nest, search in pairs(entries) do
    if not standing(search.units or {}) then
      entries[nest] = nil
    end
  end
  return entries
end

-- The kept search of the nest `parts`: the one sharing a part with them (a nest grown or moved
-- keeps its search's orders under a new centre), every other such one dropped.
local function shared(entries, parts)
  local own = {}
  for _, rec in ipairs(parts) do
    own[rec.unit] = true
  end
  local found
  for nest, search in pairs(entries) do
    for _, unit in ipairs(search.units or {}) do
      if own[unit] then
        if found then
          entries[nest] = nil
        else
          found = search
        end
        break
      end
    end
  end
  return found
end

function M.resume(centre, parts, key, fresh)
  local entries = book()
  local search = shared(entries, parts)
  if search and search.key == key then
    search.tested = 0
    return search
  end
  if search then
    entries[search.nest] = nil
  end
  fresh.nest, fresh.key, fresh.tested, fresh.units = nest_of(centre), key, 0, {}
  for _, rec in ipairs(parts) do
    fresh.units[#fresh.units + 1] = rec.unit
  end
  fresh.orders = search and search.orders or 0
  return fresh
end

function M.bound(search, count)
  local places, radius = 0, search.first
  while true do
    places = places + spots.places_along(radius, count)
    if radius >= search.outer then
      return math.ceil(places / M.BUDGET)
    end
    radius = math.min(radius + spots.SPOT_GAP, search.outer)
  end
end

function M.keep(search)
  search.orders = search.orders + 1
  book()[search.nest] = search
end

function M.forget(search)
  book()[search.nest] = nil
end

function M.told(tally)
  local list = {}
  for why, count in pairs(tally) do
    list[#list + 1] = { why = why, count = count }
  end
  table.sort(list, function(a, b)
    return a.count > b.count or (a.count == b.count and a.why < b.why)
  end)
  for i, rec in ipairs(list) do
    list[i] = string.format("%s %d", rec.why, rec.count)
  end
  return table.concat(list, ", ")
end

return M

-- Where she can take an item and how much, for Python (CompanionAPI.item_places; factorio-ai
-- docs/game_principles.md P8, P9).
--
-- Why: Python sizes a build's part, opens a gate and plans a build's fetch by the material in her
-- reach; what she may take is this mod's to say (item_sources.lua), so Python counts the machines and
-- chests its own fetch would empty. A belt's full end, which that fetch takes from too
-- (supply_stores.belt_ends), is not listed: only the few items on the tiles in her reach are had there
-- at once, too little to plan a build by.
-- What:
--   /fac_item_places <id> <item> [<item> ...]
--     -> {items = {[item] = [[x, y, share, name, alone], ...]}}:
--   for the companion <id> the open places worth a walk for each item (giving Sources.MIN_TAKE),
--   nearest first, PLACES_MAX at most, and the one giving the most when it is none of these (the only
--   one when all give less: a small want is met whole there).
--   alone: whether her fetch goes straight to it for all it gives (item_sources.pick) -- false for a
--   line's furnace behind a nearer store: that store is emptied first, then the furnace.
local u = require("commands.init")
local Sources = require("commands.item_sources")

local PLACES_MAX = 12 -- places listed for an item, nearest first

-- Every machine and chest that may hold a material, nearest to her first.
local function places_by_distance(c)
  local found = {}
  for _, e in pairs(Sources.all_places(c)) do
    found[#found + 1] = { entity = e, distance = u.distance(c.entity.position, e.position) }
  end
  table.sort(found, function(a, b)
    return a.distance < b.distance
  end)
  return found
end

-- What the place `e` gives of `item` (nothing when it is closed to her), and whether it gives it as
-- a line's furnace.
local function open_share(e, item)
  if not Sources.open_place(e) then
    return 0, false
  end
  local share = Sources.share_of(e, item)
  if share > 0 or e.type ~= "furnace" then
    return share, false
  end
  share = Sources.share_there(e, item)
  return share, share > 0
end

-- The place `e` judged into the listing `found` of `item` ({rows; fullest: the row of the most given,
-- nil when it is one of the rows, and `most` itself; store_before: whether a place no line's furnace
-- worth a walk came before}).
local function judge(found, e, item)
  local share, of_line = open_share(e, item)
  local alone = not (of_line and found.store_before)
  local worth_walk = share >= Sources.MIN_TAKE
  local listed = worth_walk and #found.rows < PLACES_MAX
  local row = { e.position.x, e.position.y, share, e.name, alone }
  if listed then
    found.rows[#found.rows + 1] = row
  end
  if alone and share > found.most then
    found.most, found.fullest = share, not listed and row or nil
  end
  found.store_before = found.store_before or (worth_walk and not of_line)
end

-- The rows of `item` (module header) among `places` (places_by_distance).
local function rows_of(places, item)
  local found = { rows = {}, most = 0, fullest = nil, store_before = false }
  for _, place in ipairs(places) do
    local inv = Sources.source_inv(place.entity)
    local held = inv and inv.get_item_count(item) or 0
    local undecided = #found.rows < PLACES_MAX or not found.store_before
    -- (what she may take of it: area searches, so read only for a place that can change the answer)
    if held > found.most or (undecided and held >= Sources.MIN_TAKE) then
      judge(found, place.entity, item)
    end
  end
  found.rows[#found.rows + 1] = found.fullest
  return found.rows
end

local USAGE = "usage: /fac_item_places <id> <item> [<item> ...]"
commands.add_command("fac_item_places", nil, function(cmd)
  u.safe_command(function()
    local words = u.words(cmd.parameter)
    local _, c = u.find_companion(words[1])
    local items = { table.unpack(words, 2) }
    if not c or #items == 0 then
      u.json_response({ error = c and USAGE or "no companion " .. tostring(words[1]) })
      return
    end
    local places, rows = places_by_distance(c), {}
    for _, item in ipairs(items) do
      if not prototypes.item[item] then
        u.json_response({ error = "unknown item " .. item })
        return
      end
      rows[item] = rows_of(places, item)
    end
    u.json_response({ items = rows })
  end)
end)

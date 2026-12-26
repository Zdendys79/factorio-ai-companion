-- Where she can take an item and how much, for Python (CompanionAPI.item_places; factorio-ai
-- docs/game_principles.md P8, P9).
--
-- Why: Python sizes a build's part, opens a gate and plans a build's fetch by the material in her
-- reach; what she may take is this mod's to say (item_sources.lua), so Python counts the machines and
-- chests its own fetch would empty. A belt's full end, which that fetch takes from too
-- (supply_stores.belt_ends), is not listed: only the few items on the tiles in her reach are had there
-- at once, too little to plan a build by.
-- What:
--   /fac_item_places <id> <item> [<item> ...] -> {items = {[item] = [[x, y, share, name], ...]}}:
--   for the companion <id> every open place worth a walk for each item (giving Sources.MIN_TAKE),
--   nearest first -- whether the material exists is no matter of how many places hold it: her fetch
--   goes on from one to the next (task_pool_fetch.held_in_places counts them all too) --, or only the
--   place giving the most when none is worth one (a small want is met whole there). A line's furnace
--   behind a nearer store is one of them: that store is emptied first, then the furnace
--   (item_sources.pick).
local u = require("commands.init")
local Sources = require("commands.item_sources")

-- Every machine and chest that holds any of `item`, nearest to her first.
local function places_by_distance(c, item)
  local found = {}
  for _, e in ipairs(Sources.holders(c, item)) do
    found[#found + 1] = { entity = e, distance = u.distance(c.entity.position, e.position) }
  end
  table.sort(found, function(a, b)
    return a.distance < b.distance
  end)
  return found
end

-- How many of `item` she may take from the place `e`: nothing while it is closed to her.
local function open_share(e, item)
  return Sources.open_place(e) and Sources.share_there(e, item) or 0
end

-- The rows of `item` (module header) among `places` (places_by_distance).
local function rows_of(places, item)
  local rows, most, fullest = {}, 0, nil
  for _, place in ipairs(places) do
    local e = place.entity
    local held = Sources.held(e, item)
    -- (what she may take of it: area searches, so read only for a place that can change the answer)
    local share = (held >= Sources.MIN_TAKE or held > most) and open_share(e, item) or 0
    local row = { e.position.x, e.position.y, share, e.name }
    if share >= Sources.MIN_TAKE then
      rows[#rows + 1] = row
    elseif share > most then
      most, fullest = share, row
    end
  end
  return #rows > 0 and rows or { fullest }
end

local USAGE = "usage: /fac_item_places <id> <item> [<item> ...]"
commands.add_command("fac_item_places", nil, function(cmd)
  u.safe_command(function()
    local words = u.words(cmd.parameter)
    local _, c = u.find_companion(words[1])
    local items = { table.unpack(words, 2) }
    if not c then
      u.not_found(words[1])
      return
    end
    if #items == 0 then
      u.error_response(USAGE)
      return
    end
    local rows = {}
    for _, item in ipairs(items) do
      if not prototypes.item[item] then
        u.error_response("unknown item " .. item, "fac_item_places")
        return
      end
      rows[item] = rows_of(places_by_distance(c, item), item)
    end
    u.json_response({ items = rows })
  end)
end)

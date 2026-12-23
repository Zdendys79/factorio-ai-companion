-- AI Companion - the nearest entity or tile: closest_in picks it from a list, hand_target the one
-- a hand-over means; within the one in a bounded circle; nearest_entity / nearest_tile are the
-- search shared by fac_world_nearest and fac_resource_nearest. WHY: a single capped
-- find_entities_filtered returns an arbitrary subset, so "nearest of the first N found" is not the
-- nearest; here the search grows ring by ring and the answer is the true minimum distance within
-- the first ring that holds a match. WHAT: no result cap is ever applied before the minimum is taken.
local u = require("commands.init")
local seen_map = require("commands.seen_map")

local M = {}

-- only what was seen (factorio-ai game rule 82: commands/seen_map.lua)
local function seen_only(surf, list)
  local out = {}
  for _, e in ipairs(list) do
    if seen_map.is_seen(surf.index, e.position.x, e.position.y) then
      out[#out + 1] = e
    end
  end
  return out
end

-- The entity (or tile) of `list` nearest to `pos` among those `accept(e)` takes (nil: every one;
-- the first of equal distances), or nil -- a pick from an engine result, whose order is no
-- nearest-first.
-- `accept` is asked only for an entity nearer than the best so far: its test may be a dear one.
function M.closest_in(list, pos, accept)
  local best, bd = nil, math.huge
  for _, e in ipairs(list) do
    local dx, dy = e.position.x - pos.x, e.position.y - pos.y
    local d = dx * dx + dy * dy
    if d < bd and (accept == nil or accept(e)) then
      best, bd = e, d
    end
  end
  return best
end

-- how far from the position of a hand-over the centre of the machine or chest meant may lie
local HAND_RADIUS = 1

-- Why: a take or a load names its machine by the position of its centre; a neighbour must never be
-- served for one that is gone. What: the entity a hand-over of the companion `c` at `pos` means --
-- the nearest within HAND_RADIUS of the kind `name` (nil: any) that `accept(e)` takes (nil: each) --,
-- or nil; never herself, never an ore tile (it may lie as close as a chest standing on its patch).
function M.hand_target(c, pos, name, accept)
  local near = c.entity.surface.find_entities_filtered { position = pos, radius = HAND_RADIUS }
  return M.closest_in(near, pos, function(e)
    return e ~= c.entity
      and e.type ~= "resource"
      and (name == nil or e.name == name)
      and (accept == nil or accept(e))
  end)
end

-- Circle radii tried in order; past the last one the whole MAX_HALF square is searched.
local RINGS = { 32, 96, 200 }
M.MAX_HALF = 200

-- A circle of radius r holds every candidate nearer than r, so the minimum within the
-- first circle that holds one taken is the global minimum; the square is the final catch-all.
local function search_areas(center)
  local areas = {}
  for _, r in ipairs(RINGS) do
    areas[#areas + 1] = { position = center, radius = r }
  end
  local h = M.MAX_HALF
  areas[#areas + 1] = { area = { { center.x - h, center.y - h }, { center.x + h, center.y + h } } }
  return areas
end

local function with_area(filter, area)
  local f = {}
  for k, v in pairs(filter) do
    f[k] = v
  end
  for k, v in pairs(area) do
    f[k] = v
  end
  return f
end

-- The entity of `list` nearest to `center` on `surf` that `accept(e)` takes (nil: every one), or
-- nil: the engine's own pick where nothing is to be asked of each.
local function nearest_of(surf, list, center, accept)
  if accept or #list == 0 then
    return M.closest_in(list, center, accept)
  end
  local best = surf.get_closest(center, list)
  if best and best.valid then
    return best
  end
  u.log_error("surface.get_closest returned no entity for " .. #list .. " candidates", "nearest_entity")
  return M.closest_in(list, center)
end

-- The entity of `filter` (find_entities_filtered keys, no area/limit) nearest to `center`
-- on `surf` that `accept(e)` takes (nil: every one), with its distance; nil when none exists
-- within MAX_HALF.
function M.nearest_entity(surf, center, filter, accept)
  for _, area in ipairs(search_areas(center)) do
    local es = seen_only(surf, surf.find_entities_filtered(with_area(filter, area)))
    local best = nearest_of(surf, es, center, accept)
    if best then
      return best, u.distance(best.position, center)
    end
  end
  return nil
end

-- The entity of `filter` within `radius` of `center` on `surf` nearest to it that `accept(e)`
-- takes (nil: every one), or nil: nothing farther is searched.
function M.within(surf, center, filter, radius, accept)
  local near = surf.find_entities_filtered(with_area(filter, { position = center, radius = radius }))
  return M.closest_in(seen_only(surf, near), center, accept)
end

-- Tile membership in a circle is judged by the tile centre while distances use the tile
-- position (its corner), so a closer tile may sit just outside the circle that found
-- the first one; this much margin on the re-search covers it.
local TILE_MARGIN = 1.5

-- The position of the tile of `tiles` nearest to `center` and its distance, or nil.
local function min_tile(tiles, center)
  local tile = M.closest_in(tiles, center)
  if not tile then
    return nil
  end
  return tile.position, u.distance(tile.position, center)
end

-- The position of the tile of `names` nearest to `center` and its distance; nil when
-- none exists within MAX_HALF.
function M.nearest_tile(surf, center, names)
  for _, area in ipairs(search_areas(center)) do
    local tiles = seen_only(surf, surf.find_tiles_filtered(with_area({ name = names }, area)))
    if #tiles > 0 then
      local best, min = min_tile(tiles, center)
      if area.radius then
        local again = seen_only(
          surf,
          surf.find_tiles_filtered { name = names, position = center, radius = min + TILE_MARGIN }
        )
        best, min = min_tile(again, center)
      end
      return best, min
    end
  end
  return nil
end

return M

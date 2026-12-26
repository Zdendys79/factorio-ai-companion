-- What stands in a building's way and comes away by her own hands: a tree, a rock, an item lying on
-- the ground -- the mod's one meaning of an obstacle on a site (P7: what stands in a build's way is
-- cleared, never gone round; her walk's rocks are named ones, walk_obstacles.lua).
--
-- Why: a search that asks the game alone whether a building fits passes over every tree, though the
-- builder clears its place first; and a place where the water or a cliff refuses the building is
-- none, whatever tree stands on it too.
-- What (reads only; the clearing itself is commands/clearing.lua):
--   key(entity)                              -- the name an obstacle given up is remembered by
--   blocked(surface, area)                   -- whether a tree or rock stands in `area`
--   count(surface, area)                     -- how many obstacles lie in it, the items too
--   nearest(surface, from, area, skip, leave_items) -- the obstacle of `area` nearest to `from`
--                                               that `skip` (by key) does not hold, nil with none;
--                                               `leave_items`: no loose item
--   in_way(surface, name, position, direction, filled) -- the obstacles a building `name` there collides
--                                               with ({} when none) and whether a character stands
--                                               there; nil when it collides with something else
--                                               too: a machine, a unit, a cliff, water (but
--                                               where it is `filled` first)
--   placeable(surface, name, position, direction, force) -- "free" (the building stands there now),
--                                               "fell" (once what she can clear is gone -- a
--                                               character there walks on by herself) or nil
local body_collision = require("commands.body_collision")
local closest_in = require("commands.nearest").closest_in
local u = require("commands.init")

local M = {}

local FELLED_TYPES = { "tree", "simple-entity" } -- (she mines them; a rock is a simple entity)
M.LYING = "item-entity" -- (she picks it up)
local CLEARED = { tree = true, ["simple-entity"] = true, [M.LYING] = true }
local PASSING = "character" -- (a companion or a player stands there only for a moment)

function M.key(entity)
  return entity.unit_number or string.format("%.2f,%.2f", entity.position.x, entity.position.y)
end

function M.blocked(surface, area)
  return surface.count_entities_filtered { area = area, type = FELLED_TYPES } > 0
end

function M.count(surface, area)
  return surface.count_entities_filtered { area = area, type = FELLED_TYPES }
    + surface.count_entities_filtered { area = area, type = M.LYING }
end

function M.nearest(surface, from, area, skip, leave_items)
  local function open(entity)
    return entity.valid and not skip[M.key(entity)]
  end
  local felled = closest_in(surface.find_entities_filtered { area = area, type = FELLED_TYPES }, from, open)
  if leave_items then
    return felled
  end
  local items = surface.find_entities_filtered { area = area, type = M.LYING }
  local item = closest_in(items, from, function(entity)
    return open(entity) and entity.stack and entity.stack.valid_for_read
  end)
  if item and (not felled or u.distance(from, item.position) < u.distance(from, felled.position)) then
    return item
  end
  return felled
end

function M.in_way(surface, name, position, direction, filled)
  local proto = prototypes.entity[name]
  local x1, y1, x2, y2 = body_collision.box_at(proto, position, direction)
  local area = { { x1, y1 }, { x2, y2 } }
  local found, passed = {}, false
  for _, entity in ipairs(surface.find_entities_filtered { area = area }) do
    if CLEARED[entity.type] then
      found[#found + 1] = entity
    elseif entity.type == PASSING then
      passed = true
    elseif body_collision.share_layer(proto.collision_mask, entity.prototype.collision_mask) then
      return nil
    end
  end
  if not filled and surface.count_tiles_filtered { area = area, collision_mask = "water_tile" } > 0 then
    return nil
  end
  return found, passed
end

function M.placeable(surface, name, position, direction, force)
  if surface.can_place_entity { name = name, position = position, direction = direction, force = force } then
    return "free"
  end
  local cleared, passed = M.in_way(surface, name, position, direction)
  -- (nothing found: the ground itself refuses the building)
  return cleared and (passed or #cleared > 0) and "fell" or nil
end

return M

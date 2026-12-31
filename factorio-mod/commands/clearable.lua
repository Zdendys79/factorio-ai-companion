-- What stands in a building's way and comes away by her own hands: a tree, a rock -- the mod's one
-- meaning of an obstacle on a site (P7: what stands in a build's way is cleared, never gone round; her
-- walk's rocks are named ones, walk_obstacles.lua) -- and what only lies there.
--
-- Why: a search that asks the game alone whether a building fits passes over every tree, though the
-- builder clears its place first; and a place where the water or a cliff refuses the building is
-- none, whatever tree stands on it too. A loose item is no obstacle: a player builds over it and has it
-- (piece_place.lua), but the game's default check refuses the place for it.
-- What (reads only; the clearing itself is commands/clearing.lua):
--   key(entity)                              -- the name an obstacle given up is remembered by
--   blocked(surface, area)                   -- whether a tree or rock stands in `area`
--   count(surface, area)                     -- how many obstacles stand in it
--   nearest(surface, from, area, skip)       -- the obstacle of `area` nearest to `from` that `skip`
--                                               (by key) does not hold, nil with none
--   covered(name, position, direction)       -- the area {{x1, y1}, {x2, y2}} a building `name` covers there
--                                               (a rail, signal or stop: rail_parts.box)
--   lying(surface, name, position, direction) -- the loose items a building `name` there would stand on
--                                               (near a rail that lies slanted or curved: its box is known
--                                               only once it stands)
--   under(surface, piece)                    -- the loose items the standing `piece` stands on
--   in_way(surface, name, position, direction, filled) -- the obstacles a building `name` there collides
--                                               with ({} when none) and whether a character stands
--                                               there; nil when it collides with something else
--                                               too: a machine, a unit, a cliff, water (but
--                                               where it is `filled` first)
--   fits(surface, spec)                      -- whether the building `spec` ({name, position, direction,
--                                               mirror, force}) may stand there now as a player builds
--                                               it: loose items alone never refuse it
--   placeable(surface, name, position, direction, force) -- "free" (it fits now), "fell" (once what she
--                                               can clear is gone -- a character there walks on by
--                                               herself) or nil
local u = require("commands.init")
local body_collision = require("commands.body_collision")
local geometry = require("commands.geometry")
local rail_parts = require("commands.rail_parts")
local closest_in = require("commands.nearest").closest_in

local M = {}

local FELLED_TYPES = { "tree", "simple-entity" } -- (she mines them; a rock is a simple entity)
local LYING = "item-entity"
local CLEARED = { tree = true, ["simple-entity"] = true }
local PASSING = "character" -- (a companion or a player stands there only for a moment)
local STANDING_TYPES = { "tree", "simple-entity", PASSING }
local ITEM_HALF = 0.14 -- half the side of a loose item's collision box

function M.key(entity)
  return entity.unit_number or string.format("%.2f,%.2f", entity.position.x, entity.position.y)
end

function M.blocked(surface, area)
  return surface.count_entities_filtered { area = area, type = FELLED_TYPES } > 0
end

function M.count(surface, area)
  return surface.count_entities_filtered { area = area, type = FELLED_TYPES }
end

function M.nearest(surface, from, area, skip)
  local felled = surface.find_entities_filtered { area = area, type = FELLED_TYPES }
  return closest_in(felled, from, function(entity)
    return entity.valid and not skip[M.key(entity)]
  end)
end

function M.covered(name, position, direction)
  local proto = prototypes.entity[name]
  local x1, y1, x2, y2
  if rail_parts.TYPES[proto.type] then
    x1, y1, x2, y2 = rail_parts.box(name, position, rail_parts.index(direction))
  else
    x1, y1, x2, y2 = body_collision.box_at(proto, position, direction)
  end
  return { { math.min(x1, x2), math.min(y1, y2) }, { math.max(x1, x2), math.max(y1, y2) } }
end

function M.lying(surface, name, position, direction)
  local mask, out = prototypes.entity[name].collision_mask, {}
  local area = M.covered(name, position, direction)
  for _, item in ipairs(surface.find_entities_filtered { area = area, type = LYING }) do
    local held = item.valid and item.stack and item.stack.valid_for_read
    if held and body_collision.share_layer(mask, item.prototype.collision_mask) then
      out[#out + 1] = item
    end
  end
  return out
end

-- Whether a loose item at `at` touches the box `box` of a standing piece, turned as the piece is.
local function touches(box, at)
  local from, to = box.left_top, box.right_bottom
  local upright = { x1 = from.x, y1 = from.y, x2 = to.x, y2 = to.y }
  local middle = geometry.box_middle(upright)
  local dx, dy = u.turned(at.x - middle.x, at.y - middle.y, -2 * math.pi * (box.orientation or 0))
  local turned_back = { x = middle.x + dx, y = middle.y + dy }
  return geometry.box_gap(upright, turned_back) < ITEM_HALF
end

function M.under(surface, piece)
  local lying = M.lying(surface, piece.name, piece.position, piece.direction)
  if not rail_parts.TYPES[prototypes.entity[piece.name].type] then
    return lying
  end
  local out, second = {}, piece.secondary_bounding_box
  for _, item in ipairs(lying) do
    if touches(piece.bounding_box, item.position) or second and touches(second, item.position) then
      out[#out + 1] = item
    end
  end
  return out
end

function M.in_way(surface, name, position, direction, filled)
  local proto = prototypes.entity[name]
  local area = M.covered(name, position, direction)
  local found, passed = {}, false
  for _, entity in ipairs(surface.find_entities_filtered { area = area }) do
    if CLEARED[entity.type] then
      found[#found + 1] = entity
    elseif
      entity.type ~= LYING
      and body_collision.share_layer(proto.collision_mask, entity.prototype.collision_mask)
    then
      if entity.type ~= PASSING then
        return nil
      end
      passed = true
    end
  end
  if not filled and surface.count_tiles_filtered { area = area, collision_mask = "water_tile" } > 0 then
    return nil
  end
  return found, passed
end

-- Why: what else a build by hand is allowed over is not to be built over by a script: a tree is felled first,
-- a character walks on, and what a new building may take the place of is a replace's business.
local function barred(surface, spec)
  local mask = prototypes.entity[spec.name].collision_mask
  local area = M.covered(spec.name, spec.position, spec.direction)
  for _, one in ipairs(surface.find_entities_filtered { area = area, type = STANDING_TYPES }) do
    if body_collision.share_layer(mask, one.prototype.collision_mask) then
      return true
    end
  end
  return surface.can_fast_replace {
    name = spec.name,
    position = spec.position,
    direction = spec.direction,
    force = spec.force,
  }
end

-- (the game's default check refuses a place for a loose item; its check of a build by hand does not, and
-- answers for the ground, a cliff and every other building)
function M.fits(surface, spec)
  if surface.can_place_entity(spec) then
    return true
  end
  if #M.lying(surface, spec.name, spec.position, spec.direction) == 0 or barred(surface, spec) then
    return false
  end
  return surface.can_place_entity {
    name = spec.name,
    position = spec.position,
    direction = spec.direction,
    mirror = spec.mirror,
    force = spec.force,
    build_check_type = defines.build_check_type.manual,
  }
end

function M.placeable(surface, name, position, direction, force)
  if M.fits(surface, { name = name, position = position, direction = direction, force = force }) then
    return "free"
  end
  local cleared, passed = M.in_way(surface, name, position, direction)
  -- (nothing found: the ground itself refuses the building)
  return cleared and (passed or #cleared > 0) and "fell" or nil
end

return M

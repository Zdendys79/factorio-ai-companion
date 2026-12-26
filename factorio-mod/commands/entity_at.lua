-- The entity a task step means at a position (the task pool's "remove" step; its
-- pick-up itself: task_pool_remove.lua), and what no step takes down (M.kept).
local nearest = require("commands.nearest")
local rail_parts = require("commands.rail_parts")

local M = {}

-- how far off an entity's selection box a requested position may lie: callers pass a
-- position slightly off the entity's centre (a snapped pipe up to ~0.6 off); a
-- neighbouring 1x1 belt's box is 0.5 away from this tile's centre, so it never qualifies
local BOX_MARGIN = 0.25

-- The forces whose entity `name` a step may mean: her own force; the neutral one too for the
-- crash site's wrecks, which belong to it, and for a tree or a rock the step names at its own
-- position (factorio-ai game rule 20: the base's passages kept free of them); never any other
-- neutral thing.
local function step_forces(name, force)
  local proto = prototypes.entity[name]
  local natural = proto and (proto.type == "tree" or proto.type == "simple-entity")
  return (name:find("^crash%-site") or natural) and { force, "neutral" } or force
end

-- Whether `pos` lies on `e`'s selection box, widened by BOX_MARGIN.
local function on_box(e, pos)
  local bb, m = e.selection_box, BOX_MARGIN
  return not (
    pos.x < bb.left_top.x - m
    or pos.x > bb.right_bottom.x + m
    or pos.y < bb.left_top.y - m
    or pos.y > bb.right_bottom.y + m
  )
end

-- The nearest of `es` to `pos` facing `direction` (nil: any; rail_parts.same_direction), or nil.
local function nearest_facing(es, name, pos, direction)
  return nearest.closest_in(es, pos, function(e)
    return direction == nil or rail_parts.same_direction(name, e.direction, direction)
  end)
end

-- The names that may stand where a `name` was built: its own, and every kind of its
-- fast-replaceable group with the same footprint -- a building upgraded in place (factorio-ai
-- principle P5: a better kind replaces the old one; the records that name the old kind still
-- mean the building that stands there, so its take-down leaves nothing over).
local function kinds_of(name)
  local proto = prototypes.entity[name]
  local group = proto and proto.fast_replaceable_group
  if not group or group == "" then
    return { name }
  end
  local width, height = proto.tile_width, proto.tile_height
  local out = { name }
  for other, p in pairs(prototypes.get_entity_filtered({ { filter = "type", type = proto.type } })) do
    local same_size = p.tile_width == width and p.tile_height == height
    if other ~= name and p.fast_replaceable_group == group and same_size then
      out[#out + 1] = other
    end
  end
  return out
end

-- The entity `name` of `force` that `pos` means: the nearest one within 1 tile (not
-- the first found -- radius 1 round a belt tile also matches its 4 neighbours, in no
-- particular order), and only if `pos` lies on it (within BOX_MARGIN of its selection
-- box): when nothing of that name is there, the nearest match is a neighbour, which a
-- pick-up must not mine. `direction` (a defines.direction, optional): only one facing it
-- counts (a rail crossing holds two straight rails at one centre; a straight or
-- half-diagonal rail turned half round is the same rail -- rail_parts.same_direction).
-- With no `name` there, a kind that replaced it in place (kinds_of) is the one meant.
-- Returns the entity or nil.
function M.find(surface, name, pos, force, direction)
  local forces = step_forces(name, force)
  local query = { name = name, position = pos, radius = 1, force = forces }
  local t = nearest_facing(surface.find_entities_filtered(query), name, pos, direction)
  if not (t and on_box(t, pos)) then
    query.name = kinds_of(name)
    t = nearest_facing(surface.find_entities_filtered(query), name, pos, direction)
  end
  if not t or not on_box(t, pos) then
    return nil
  end
  return t
end

-- Whether a human player placed the entity (last_user is set only by a player's own placement;
-- her builds and the scripted ones leave it nil -- checked live). What a player built is never
-- taken down for its shape (factorio-ai principle P6): the pick-up and the replace step keep it.
function M.player_built(e)
  return e ~= nil and e.valid and e.last_user ~= nil
end

-- What stays where it lies for the whole game, by its name, with the reason (factorio-ai principle
-- P7: the crashed ship's main part is the companions' home base).
local STAYS = { ["crash-site-spaceship"] = "is the companions' home base" }

-- Why the entity `e` is never taken down or replaced, by whatever step names it: a player built it,
-- or it stays the whole game (STAYS). The one place that says so. Returns the reason or nil.
function M.kept(e)
  if M.player_built(e) then
    return "was built by a player"
  end
  return e ~= nil and e.valid and STAYS[e.name] or nil
end

return M

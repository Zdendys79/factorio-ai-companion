-- What fills and what empties a chest or a machine (factorio-ai docs/game_principles.md P4, P9;
-- docs/mod_base_map.md).
--
-- Why: whether a chest is a store, a buffer or a fuel chest, whether a burner or a turret is fed and
-- whether an output is hers to take all hang on one question -- which inserters and drills serve the
-- building, and what stands at an inserter's two ends. The engine names an inserter's targets only
-- once it acted: one just placed, without power or asleep has none. So the answer is read from the
-- ground, and the engine's target only spares the reading once it is set.
-- What:
-- - around(entity): the inserters and drills near enough to serve it;
-- - drops_into(source, entity): whether an inserter or a drill drops into it;
-- - into(entity): the inserters and drills that drop into it; out_of(entity): the inserters that
--   pick up from it;
-- - source_of(inserter): what stands at its pickup, or nil; target_of(server): what stands at the drop
--   spot of an inserter or a drill, or nil;
-- - takes_from(inserter, entity), picked_from(entity): whether it (any inserter) picks up from it and
--   delivers that somewhere.
-- The servers come from the base map; what stands at an inserter's end from the surface: a wagon or a
-- car is a source or a target too, and no building of the map.
local base_map = require("commands.base_map")
local nearest = require("commands.nearest")

local M = {}

local SERVER_TYPES = { "inserter", "mining-drill" }
-- how far from a building's box the centre of one serving it may lie: a big mining drill drops
-- nearly 3 tiles from its centre, a long-handed inserter reaches 2
local REACH = 3.5
-- a drop position this near a box drops into it: a drill's lies outside a furnace's box
local BOX_MARGIN = 0.3
-- what stands at an inserter's spot is looked for this far from it when no box holds the spot
local SPOT_RADIUS = 0.6
-- what is never a source or a target of an inserter
local NO_END = {
  resource = true,
  ["entity-ghost"] = true,
  ["tile-ghost"] = true,
  character = true,
  corpse = true,
  ["character-corpse"] = true,
  ["item-request-proxy"] = true,
}

-- The engine's own answer `target` (an entity's pickup_target or drop_target), or nil when it has none.
local function known(target)
  return target and target.valid and target or nil
end

function M.around(entity)
  local box = entity.bounding_box
  local left_top, right_bottom = box.left_top, box.right_bottom
  local half_x, half_y = (right_bottom.x - left_top.x) / 2, (right_bottom.y - left_top.y) / 2
  local found = base_map.find {
    surface = entity.surface,
    position = { x = left_top.x + half_x, y = left_top.y + half_y },
    radius = math.sqrt(half_x * half_x + half_y * half_y) + REACH,
    type = SERVER_TYPES,
  }
  local out = {}
  for _, server in ipairs(found) do
    if server ~= entity then
      out[#out + 1] = server
    end
  end
  return out
end

function M.drops_into(source, entity)
  local target = known(source.drop_target)
  if target then
    return target == entity
  end
  local drop, box = source.drop_position, entity.bounding_box
  return drop ~= nil
    and drop.x >= box.left_top.x - BOX_MARGIN
    and drop.x <= box.right_bottom.x + BOX_MARGIN
    and drop.y >= box.left_top.y - BOX_MARGIN
    and drop.y <= box.right_bottom.y + BOX_MARGIN
end

-- The entity standing at `spot`, an end of `server`, of no type in `skip`: one whose box holds it (a 2x2
-- furnace's centre lies 0.7 from it, so a search by centres alone misses it), else the nearest within
-- SPOT_RADIUS; or nil.
local function standing_at(server, spot, skip)
  local function is_one(entity)
    return entity.valid and entity ~= server and not NO_END[entity.type] and entity.type ~= skip
  end
  local surface = server.surface
  return nearest.closest_in(surface.find_entities_filtered { position = spot }, spot, is_one)
    or nearest.closest_in(
      surface.find_entities_filtered { position = spot, radius = SPOT_RADIUS },
      spot,
      is_one
    )
end

function M.source_of(inserter)
  return known(inserter.pickup_target) or standing_at(inserter, inserter.pickup_position)
end

-- (an item it dropped on the ground is no target)
function M.target_of(server)
  return known(server.drop_target) or standing_at(server, server.drop_position, "item-entity")
end

function M.into(entity)
  local out = {}
  for _, source in ipairs(M.around(entity)) do
    if M.drops_into(source, entity) then
      out[#out + 1] = source
    end
  end
  return out
end

function M.out_of(entity)
  local out = {}
  for _, server in ipairs(M.around(entity)) do
    if server.type == "inserter" and M.source_of(server) == entity then
      out[#out + 1] = server
    end
  end
  return out
end

-- One with nothing at its drop spot (its chest gone) feeds nothing. Python's makers read asks it too
-- (factorio-ai rebuild_bootstrap.MAKERS_LUA, through the remote interface "fac_feeds").
function M.takes_from(inserter, entity)
  return inserter.type == "inserter" and M.source_of(inserter) == entity and M.target_of(inserter) ~= nil
end

-- "May she take from this output", the one answer every taker asks.
function M.picked_from(entity)
  for _, server in ipairs(M.around(entity)) do
    if M.takes_from(server, entity) then
      return true
    end
  end
  return false
end

return M

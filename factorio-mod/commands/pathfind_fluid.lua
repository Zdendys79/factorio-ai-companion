-- The fluid entities a pipeline route (pathfind.lua) keeps off: the tiles touching their
-- footprints, collected once per search (split from pathfind.lua).
local u = require("commands.init")

local M = {}

-- entity types whose prototypes can have fluid boxes (base + Space Age; a heat exchanger
-- is a "boiler"; checked against the 2.1.24 prototype data); an assembler or
-- an electric mining drill counts even when its box is unused -- a pipe beside it could
-- still join it, so the route keeps off (conservative)
local PIPE_FLUID_TYPES = {
  "pipe",
  "pipe-to-ground",
  "storage-tank",
  "pump",
  "offshore-pump",
  "boiler",
  "generator",
  "fluid-turret",
  "mining-drill",
  "assembling-machine",
  "furnace",
  "reactor",
  "infinity-pipe",
  "valve",
  "fusion-generator",
  "fusion-reactor",
  "thruster",
  "agricultural-tower",
  "rocket-silo",
  "fluid-wagon",
}
-- The tiles around the footprint of the fluid entity `e` marked in fluid_adj under `id`.
local function mark_around(fluid_adj, e, id, tile_key)
  local b = e.bounding_box
  local x0, y0 = math.floor(b.left_top.x + 0.01), math.floor(b.left_top.y + 0.01)
  local x1, y1 = math.ceil(b.right_bottom.x - 0.01) - 1, math.ceil(b.right_bottom.y - 0.01) - 1
  local function mark(x, y)
    local k = tile_key(x, y)
    fluid_adj[k] = fluid_adj[k] or {}
    fluid_adj[k][id] = true
  end
  for x = x0, x1 do
    mark(x, y0 - 1)
    mark(x, y1 + 1)
  end
  for y = y0, y1 do
    mark(x0 - 1, y)
    mark(x1 + 1, y)
  end
end

-- fluid_adj[tile_key(x, y)] = the set of fluid entities touching that tile, for the
-- entities in `area` of `surf`.
function M.adjacent(surf, area, tile_key)
  local fluid_adj = {}
  local anon = 0 -- ids for fluid entities without a unit_number
  -- the entity types that can carry a fluid box (a long pipeline's box holds many trees
  -- and rocks -- those are not queried); each is still checked for real fluid boxes
  for _, e in pairs(surf.find_entities_filtered { area = area, type = PIPE_FLUID_TYPES }) do
    local ok, boxes = pcall(function()
      return e.prototype.fluidbox_prototypes
    end)
    if not ok then
      u.log_error("fluid route: fluid boxes of " .. e.name .. " unreadable: " .. tostring(boxes), "pathfind")
    elseif boxes and #boxes > 0 then
      anon = anon + 1
      mark_around(fluid_adj, e, e.unit_number or ("anon" .. anon), tile_key)
    end
  end
  return fluid_adj
end

return M

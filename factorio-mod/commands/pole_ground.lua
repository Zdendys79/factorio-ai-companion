-- AI Companion -- what the ground of one spot of a pole route's search says (commands/pole_route.lua):
-- free, a deposit's ore, water that landfill makes ground (P35; only in a search with `fill`: landfill
-- is researched), or no place for a pole.
local clearable = require("commands.clearable")
local landfill_tile = require("commands.landfill_tile")
local seen_map = require("commands.seen_map")

local M = {}

M.ORE, M.WATER = 2, 3 -- (1: free)
-- tiles from which she lays a piece (her build reach less 2: task_pool_lay): water farther from any
-- ground she could stand on is filled by nobody
local BANK_REACH = 8

local function dry(tile)
  return not tile.collides_with("water_tile")
end

-- Whether seen ground lies within BANK_REACH of tile (tx, ty) along the axes and the diagonals.
local function bank_near(surf, tx, ty)
  for dx = -1, 1 do
    for dy = -1, 1 do
      local steps = dx * dy == 0 and BANK_REACH or math.floor(BANK_REACH / math.sqrt(2))
      for step = 1, steps do
        local x, y = tx + dx * step, ty + dy * step
        if seen_map.is_seen(surf.index, x, y) and dry(surf.get_tile(x, y)) then
          return true
        end
      end
    end
  end
  return false
end

-- Whether the pole of tile (tx, ty) stands on its water once that is filled: nothing else in its way.
local function fillable_spot(surf, s, tx, ty, centre)
  if not clearable.in_way(surf, s.name, centre, nil, true) then
    return false
  end
  local last, result = (s.size or 1) - 1, landfill_tile.result()
  for ix = 0, last do
    for iy = 0, last do
      local tile = surf.get_tile(tx + ix, ty + iy)
      if not dry(tile) and not landfill_tile.fillable(tile, result) then
        return false
      end
    end
  end
  return bank_near(surf, tx, ty)
end

-- What the seen ground of tile (tx, ty) says to the search `s`'s pole there, its middle `centre`, `off`
-- the half of its side: false, 1 (free), ORE or WATER.
function M.answer(surf, s, tx, ty, centre, off)
  if not clearable.placeable(surf, s.name, centre, nil, "player") then
    return s.fill and fillable_spot(surf, s, tx, ty, centre) and M.WATER or false
  end
  local ore = surf.count_entities_filtered { type = "resource", position = centre, radius = off }
  return ore > 0 and M.ORE or 1
end

return M

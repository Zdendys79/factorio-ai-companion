-- The build area (factorio-ai game rules 99 (1), 100 (7), 105): every build stands within
-- +-BOUND on both map coordinates -- the base and all its mining inside the square of
-- +-750 less the rail cross-piece's half width (8 of 16); deposits beyond it reach the base by
-- train only. Python's site searches keep inside it; this is the last check before a
-- placement, and the belt route search treats the ground outside as blocked.
local M = {}

M.BOUND = 742

-- Whether an entity `name` at its centre `pos` facing `dir` (a defines.direction) would
-- reach outside the build area. An entity the game does not know is judged by its centre.
function M.outside(name, pos, dir)
  local proto = prototypes.entity[name]
  local hw, hh = 0, 0
  if proto then
    hw, hh = (proto.tile_width or 1) / 2, (proto.tile_height or 1) / 2
    if dir == defines.direction.east or dir == defines.direction.west then
      hw, hh = hh, hw
    end
  end
  return math.abs(pos.x) + hw > M.BOUND or math.abs(pos.y) + hh > M.BOUND
end

-- The failure text for a placement outside the build area, or nil inside it.
function M.refusal(name, pos, dir)
  if not M.outside(name, pos, dir) then return nil end
  return string.format("outside the build area (+-%d): %s at (%s,%s)", M.BOUND, name,
                       pos.x, pos.y)
end

-- Whether the tile with top-left corner (x, y) lies outside the build area.
function M.tile_outside(x, y)
  return x < -M.BOUND or x >= M.BOUND or y < -M.BOUND or y >= M.BOUND
end

return M

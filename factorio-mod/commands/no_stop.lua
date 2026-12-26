-- What she may never stop on: one table of the entity types and the one test of a point.
--
-- Why: a belt carries her away from her work and a train would hit her; every stop of hers asks this
-- one rule (commands/stand_spot.lua, whose walks, stands and steps off use it).
-- What:
--   why_not(surface, p) -- the text naming what stands at `p`, nil when she may stop there
--   CONVEYING, RAILS    -- the entity types (belts; rails and what belongs to a track)
--   HER_HALF            -- the half side of her own collision box
local build_area = require("commands.build_area")

local M = {}

-- the entity types that carry a character standing on them (the game's own prototypes)
M.CONVEYING = {
  "transport-belt",
  "underground-belt",
  "splitter",
  "lane-splitter",
  "linked-belt",
  "loader",
  "loader-1x1",
}
-- the rail entity types, the elevated ones too: a train runs over their tiles
M.RAILS = {
  "straight-rail",
  "curved-rail-a",
  "curved-rail-b",
  "half-diagonal-rail",
  "legacy-straight-rail",
  "legacy-curved-rail",
  "rail-ramp",
  "rail-support",
  "elevated-straight-rail",
  "elevated-curved-rail-a",
  "elevated-curved-rail-b",
  "elevated-half-diagonal-rail",
  "rail-signal",
  "rail-chain-signal",
  "train-stop",
}
local NO_STOP, CONVEYS = {}, {}
for _, list in ipairs({ M.CONVEYING, M.RAILS }) do
  for _, kind in ipairs(list) do
    NO_STOP[#NO_STOP + 1] = kind
    CONVEYS[kind] = list == M.CONVEYING
  end
end
M.HER_HALF = 0.2
-- what a belt's collision box leaves free of its tile on each side (0.1, and the game's rounding)
local BELT_RIM = 0.11

-- Whether (x, y) lies on the rail corridor round the build bound (+-742..+-758).
local function in_corridor(p)
  local m = math.max(math.abs(p.x), math.abs(p.y))
  return m >= build_area.BOUND and m <= build_area.RING
end

-- Whether `p` lies within the collision box of `e` turned by its direction (a curved or diagonal
-- rail's box along its track, not the axis-aligned box round it); of what conveys within its whole tiles.
local function covers(e, p)
  local box = e.prototype.collision_box
  local rim = CONVEYS[e.type] and BELT_RIM or 0
  local turn = -(e.direction or 0) / 16 * 2 * math.pi
  local dx, dy = p.x - e.position.x, p.y - e.position.y
  local x = dx * math.cos(turn) - dy * math.sin(turn)
  local y = dx * math.sin(turn) + dy * math.cos(turn)
  return x >= box.left_top.x - rim and x <= box.right_bottom.x + rim
    and y >= box.left_top.y - rim and y <= box.right_bottom.y + rim
end

-- Why she may not stop at `p` on `surface` (a text naming what stands there), or nil: an
-- entity of NO_STOP that covers it (a search by the point alone misses a belt at its tile's rim).
-- Any one found blocks the spot -- which one only names it.
function M.why_not(surface, p)
  local body = { { p.x - M.HER_HALF, p.y - M.HER_HALF }, { p.x + M.HER_HALF, p.y + M.HER_HALF } }
  for _, found in ipairs(surface.find_entities_filtered({ area = body, type = NO_STOP })) do
    if covers(found, p) then
      return string.format("a %s at (%.1f,%.1f)", found.name, found.position.x, found.position.y)
    end
  end
  if in_corridor(p) then
    local band = {
      { p.x - build_area.RING + build_area.BOUND, p.y - build_area.RING + build_area.BOUND },
      { p.x + build_area.RING - build_area.BOUND, p.y + build_area.RING - build_area.BOUND },
    }
    if surface.count_entities_filtered({ area = band, type = M.RAILS, limit = 1 }) > 0 then
      return "the rail corridor round the bound, rails standing on it"
    end
  end
  return nil
end

return M

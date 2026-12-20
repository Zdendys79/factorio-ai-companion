-- Where a clearing's turret creep sets its gun turrets round a worm (factorio-ai docs/combat.md
-- 3.5; commands/nest_technique.lua picks them when it judges, commands/nest_worm_fight.lua places
-- them).
--
-- Why: a fixed spot on a tree, a rock or water failed the order only after her walk in, and the
-- next order failed the same way; a spot is chosen only where a turret can stand now, or where
-- only trees and rocks stand that she fells first (P7: what stands in a build's way is felled).
-- What:
-- - pick(surface, force, worm, toward, off, count, taken): `count` spots `off` tiles from the
--   worm's position `worm`, on the arc round it nearest the point `toward` (the base), SPOT_GAP
--   apart, none nearer than a turret's side to a spot of `taken` (other worms', the ones given up),
--   tried outward from the middle up to TRIES x `count` places; each {x, y}; nil when fewer stand;
-- - blockers(surface, spot): the trees and rocks standing on a spot (her felling), {} when none;
-- - state(surface, force, spot): "free", "fell" (only trees, rocks or a character on it) or nil.
local u = require("commands.init")
local tools = require("commands.combat_tools")

local M = {}

M.SPOT_GAP = 2.5 -- tiles between two turret spots (a gun turret is 2 x 2)
M.TRIES = 4 -- arc places tried for each turret
local HALF = 1 -- half a gun turret's side
local FELLED = { tree = true, ["simple-entity"] = true } -- (trees and rocks: she mines them)
local PASSING = { character = true } -- (a member stands there only for a moment)

local function box(spot)
  return { { spot.x - HALF, spot.y - HALF }, { spot.x + HALF, spot.y + HALF } }
end

function M.blockers(surface, spot)
  local out = {}
  for _, entity in pairs(surface.find_entities_filtered({ area = box(spot) })) do
    if FELLED[entity.type] then
      out[#out + 1] = entity
    end
  end
  return out
end

function M.state(surface, force, spot)
  if surface.can_place_entity({ name = tools.TURRET, position = spot, force = force }) then
    return "free"
  end
  local found = surface.find_entities_filtered({ area = box(spot) })
  if #found == 0 then
    return nil -- (water, a cliff's ground: nothing she can clear)
  end
  for _, entity in pairs(found) do
    if not (FELLED[entity.type] or PASSING[entity.type]) then
      return nil
    end
  end
  return "fell"
end

-- The arc's place `k` steps from its middle (the side `toward`), snapped to a turret's grid.
local function arc_place(worm, dx, dy, off, k)
  local a = k * M.SPOT_GAP / off
  local vx, vy = dx * math.cos(a) - dy * math.sin(a), dx * math.sin(a) + dy * math.cos(a)
  return { x = math.floor(worm.x + vx * off + 0.5), y = math.floor(worm.y + vy * off + 0.5) }
end

-- Whether `spot` keeps a turret's side off every spot of `taken`.
local function apart(spot, taken)
  for _, other in ipairs(taken) do
    if u.distance(spot, other) < 2 * HALF then
      return false
    end
  end
  return true
end

function M.pick(surface, force, worm, toward, off, count, taken)
  local length = u.distance(worm, toward)
  local dx, dy = 1, 0
  if length > 0 then
    dx, dy = (toward.x - worm.x) / length, (toward.y - worm.y) / length
  end
  local out = {}
  for i = 0, M.TRIES * count - 1 do
    local k = (i % 2 == 0) and i / 2 or -(i + 1) / 2
    local spot = arc_place(worm, dx, dy, off, k)
    if apart(spot, taken or {}) and M.state(surface, force, spot) then
      out[#out + 1] = spot
      if #out == count then
        return out
      end
    end
  end
  return nil
end

return M

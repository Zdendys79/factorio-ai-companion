-- Where a clearing sets its gun turrets: the backline's arc round the nest and its turrets inside it
-- (factorio-ai docs/combat.md 3.5; commands/nest_backline.lua picks them when it judges,
-- commands/nest_backline_place.lua places them), a stand's beside her (combat_stand.lua).
--
-- Why: a fixed spot on a tree, a rock or water failed the order only after her walk in, and the
-- next order failed the same way; a spot is chosen only where a turret can stand now, or where
-- only trees and rocks stand that she fells first (P7: what stands in a build's way is felled).
-- What:
-- - pick(surface, force, centre, toward, off, count, taken, fits): `count` spots `off` tiles from
--   `centre`, on the arc round it nearest the point `toward`, SPOT_GAP apart, none nearer than a
--   turret's side to another of them or to a spot of `taken` (spots already given, the ones given
--   up) -- their rounding to the grid may bring two arc places closer -- and each one
--   `fits(spot)` accepts -- its test includes the ground's (state); nil: any place whose state
--   is one -- tried outward from the middle up to TRIES x `count` places;
--   each {x, y}; nil when fewer stand;
-- - pick_along(surface, force, centre, toward, off, count, taken, fits): pick's window of places
--   slid along the arc by its own width, to either side in turn, while the window's middle stays
--   within SIDE_ANGLE of the point `toward` either way -- the half circle facing it (the backline
--   stays on the gather point's side of the nest, its turrets side by side); the nearest window
--   holding `count` spots, or nil;
-- - places_along(off, count): the most places pick_along tests there (every window's);
-- - collect(count, taken, gap, place_at, fits): the search every set of turret spots runs by: the
--   places `place_at(k)` (nil: none there) of the steps k = 0, -1, 1, -2, 2 ..., TRIES x `count`
--   of them, each on a turret's grid (whole), `gap` off every spot of `taken` and of its own, and
--   one `fits(spot)` accepts: the first `count`, or nil when fewer stand;
-- - whole(p): the point on a gun turret's grid (its centre a whole tile);
-- - blockers(surface, spot): the trees and rocks standing on a spot (her felling), {} when none;
-- - fell_ticks(e, spot, look): the ticks she fells them in -- each one's mining time (its
--   prototype's mineable_properties) at her mining speed (her prototype's, with the force's manual
--   and her own modifiers), rounded up to her looks (`look` ticks: one is mined at a time);
-- - state(surface, force, spot): "free", "fell" (only trees, rocks or a character on it) or nil.
local u = require("commands.init")
local geometry = require("commands.geometry")
local tools = require("commands.combat_tools")

local M = {}

M.SPOT_GAP = 2.5 -- tiles between two turret spots (a gun turret is 2 x 2)
M.TRIES = 4 -- places tried for each turret
M.SIDE_ANGLE = math.pi / 2 -- radians to either side of the gather point pick_along slides to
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

function M.fell_ticks(e, spot, look)
  local speed = e.prototype.mining_speed
    * (1 + e.force.manual_mining_speed_modifier + (e.character_mining_speed_modifier or 0))
  local ticks = 0
  for _, blocker in ipairs(M.blockers(e.surface, spot)) do
    local mining = blocker.prototype.mineable_properties.mining_time * 60 / speed
    ticks = ticks + math.ceil(mining / look) * look
  end
  return ticks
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

function M.whole(p)
  return { x = math.floor(p.x + 0.5), y = math.floor(p.y + 0.5) }
end

-- The arc's place `k` steps of SPOT_GAP from its middle in the direction (dx, dy).
local function arc_place(centre, dx, dy, off, k)
  local vx, vy = u.turned(dx, dy, k * M.SPOT_GAP / off)
  return { x = centre.x + vx * off, y = centre.y + vy * off }
end

-- Whether `spot` keeps `gap` tiles off every spot of `taken`.
local function apart(spot, taken, gap)
  for _, other in ipairs(taken) do
    if u.distance(spot, other) < gap then
      return false
    end
  end
  return true
end

function M.collect(count, taken, gap, place_at, fits)
  local out = {}
  for i = 0, M.TRIES * count - 1 do
    local place = place_at((i % 2 == 0) and i / 2 or -(i + 1) / 2)
    local spot = place and M.whole(place)
    if spot and apart(spot, taken, gap) and apart(spot, out, gap) and fits(spot) then
      out[#out + 1] = spot
      if #out == count then
        return out
      end
    end
  end
  return nil
end

-- The test of a place by its ground alone (state): pick's test when it is given none.
local function accepts_ground(surface, force)
  return function(spot)
    return M.state(surface, force, spot) ~= nil
  end
end

function M.pick(surface, force, centre, toward, off, count, taken, fits)
  local dx, dy = geometry.heading(centre, toward)
  local function place_at(k)
    return arc_place(centre, dx, dy, off, k)
  end
  return M.collect(count, taken or {}, 2 * HALF, place_at, fits or accepts_ground(surface, force))
end

-- The width of pick's window of `count` spots and the arc places to either side of the point
-- `toward` pick_along slides it over, `off` tiles from the centre.
local function window(off, count)
  return M.TRIES * count, M.SIDE_ANGLE * off / M.SPOT_GAP
end

function M.places_along(off, count)
  local width, span = window(off, count)
  return (2 * math.floor(span / width) + 1) * width
end

function M.pick_along(surface, force, centre, toward, off, count, taken, fits)
  local dx, dy = geometry.heading(centre, toward)
  local width, span = window(off, count)
  for shift = 0, span, width do
    for _, side in ipairs(shift == 0 and { 1 } or { 1, -1 }) do
      local middle = arc_place(centre, dx, dy, off, side * shift)
      local at = M.pick(surface, force, centre, middle, off, count, taken, fits)
      if at then
        return at
      end
    end
  end
  return nil
end

return M

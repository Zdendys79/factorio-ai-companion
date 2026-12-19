-- Where a companion flees to (factorio-ai docs/combat.md 3.4, 3.7; commands/combat_loop.lua):
-- away from the threat, towards her haven -- the nearest of her force's gun turrets, a guard (for
-- a builder: one not fighting) and her base (her spiral's centre, else her force's spawn) that
-- lies off every seen nest's reach along a way clear of them -- turned off every seen nest's
-- reach (P28: the nest book only), never farther than the flight's reach.
--   in_danger(surface, p, wave_extra) -- the nearest seen nest structure whose reach
--                               (combat_numbers.reach) + WORM_MARGIN point `p` lies within, else a
--                               wave at the base whose area (commands/attack_book.lua) + her watch
--                               (+ wave_extra) holds it, or nil
--   escapes(e, group)        -- whether she outruns `group`: its fastest unit is no faster than
--                               her, or gains less over its pursuit time than the gap to its
--                               nearest unit
--   refuge(cid, e, reach, may_join) -- the nearest safe gun turret or guard that may join her
--                               within `reach` (no base: a fight there, not a hiding place), or nil
--   reach(e, group)          -- how far a flight from `group` goes: out of her watch of its
--                               farthest unit (combat_threat.WATCH beyond its spread round its
--                               centre), plus what its fastest unit gains on her over its
--                               pursuit time; at least her sight
--   goal(cid, e, group, may_join, reach, turn) -- the flee goal `reach` tiles away; `turn` (a
--                               flight that made no progress: its count of turns) -- straight
--                               away from the group turned by TURNS[turn + 1], no haven blended
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local nest_book = require("commands.nest_book")
local attack_book = require("commands.attack_book")

local M = {}

-- the turns (degrees) off her straight flight tried in order when its way crosses a seen nest
M.TURNS = { 0, 30, -30, 60, -60, 90, -90, 120, -120, 150, -150, 180 }
M.SAMPLE_STEP = 16 -- tiles between two points of a way checked against the seen nests (under
-- the smallest reach: a small worm's 25 + 2)

function M.in_danger(surface, p, wave_extra)
  return nest_book.within(surface.index, p, function(rec)
    return numbers.reach(rec.name) + threat.WORM_MARGIN
  end) or attack_book.wave_at(surface.index, p, threat.WATCH + (wave_extra or 0))
end

function M.escapes(e, group)
  local gain = (group.speed or 0) - prototypes.entity[e.name].running_speed
  local gap = group.nearest and group.nearest.distance or 0
  return gain <= 0 or gain * (group.pursue_ticks or 0) < gap
end

-- Whether the straight way from `from` by (dx, dy) x `reach` stays clear of every seen nest.
local function clear_way(e, from, dx, dy, reach)
  local samples = math.max(1, math.ceil(reach / M.SAMPLE_STEP))
  for k = 1, samples do
    local t = reach * k / samples
    if M.in_danger(e.surface, { x = from.x + dx * t, y = from.y + dy * t }) ~= nil then
      return false
    end
  end
  return true
end

-- The direction (dx, dy) turned by `degrees`.
local function turned(dx, dy, degrees)
  local a = math.rad(degrees)
  return dx * math.cos(a) - dy * math.sin(a), dx * math.sin(a) + dy * math.cos(a)
end

local function unit(dx, dy)
  local length = math.sqrt(dx * dx + dy * dy)
  return length > 0 and dx / length or 0, length > 0 and dy / length or 0
end

function M.reach(e, group)
  local her = prototypes.entity[e.name].running_speed
  local gain = math.max(0, (group.speed or 0) - her) * (group.pursue_ticks or 0)
  local p = e.position
  local near = math.sqrt((p.x - group.x) ^ 2 + (p.y - group.y) ^ 2)
  return math.max(threat.SIGHT, threat.WATCH + (group.spread or 0) - near) + gain
end

-- Whether point `q` is a safe haven from where she stands: off every seen nest's reach, the
-- straight way to it clear of them.
local function safe(e, q)
  local p = e.position
  local dx, dy = unit(q.x - p.x, q.y - p.y)
  local distance = math.sqrt((q.x - p.x) ^ 2 + (q.y - p.y) ^ 2)
  return M.in_danger(e.surface, q) == nil and clear_way(e, p, dx, dy, distance)
end

-- The places she may run to (module header): her force's gun turrets within `reach`, the guards
-- `may_join` allows, her base.
local function havens(cid, e, reach, may_join, base)
  local out = {}
  local turrets = e.surface.find_entities_filtered({
    position = e.position,
    radius = reach,
    force = e.force,
    type = "ammo-turret",
  })
  for _, turret in pairs(turrets) do
    out[#out + 1] = turret.position
  end
  for other, c in pairs(storage.companions or {}) do
    if other ~= cid and c.entity and c.entity.valid and may_join(other, c) then
      out[#out + 1] = c.entity.position
    end
  end
  local spiral = storage.scout_spiral and storage.scout_spiral[cid]
  if base then
    out[#out + 1] = spiral and { x = spiral.cx, y = spiral.cy } or e.force.get_spawn_position(e.surface)
  end
  return out
end

-- The nearest safe haven, or nil.
local function haven(cid, e, reach, may_join, base)
  local best, best_distance = nil, math.huge
  for _, q in ipairs(havens(cid, e, reach, may_join, base)) do
    local distance = math.sqrt((q.x - e.position.x) ^ 2 + (q.y - e.position.y) ^ 2)
    if distance < best_distance and safe(e, q) then
      best, best_distance = q, distance
    end
  end
  return best
end

-- The flee goal (module header): away from the group's centre and towards her haven -- with
-- none safe, away only -- `reach` tiles, turned by the least of TURNS whose way keeps clear of
-- the seen nests.
function M.goal(cid, e, group, may_join, reach, turn)
  local p = e.position
  local base = not turn and haven(cid, e, reach, may_join, true) or p
  local ax, ay = unit(p.x - group.x, p.y - group.y)
  if turn then
    ax, ay = turned(ax, ay, M.TURNS[turn % #M.TURNS + 1])
  end
  local bx, by = unit(base.x - p.x, base.y - p.y)
  local dx, dy = unit(ax + bx, ay + by)
  if dx == 0 and dy == 0 then
    dx, dy = ax, ay
  end
  for _, degrees in ipairs(M.TURNS) do
    local tx, ty = turned(dx, dy, degrees)
    if clear_way(e, p, tx, ty, reach) then
      dx, dy = tx, ty
      break
    end
  end
  return { x = p.x + dx * reach, y = p.y + dy * reach }
end

function M.refuge(cid, e, reach, may_join)
  local q = haven(cid, e, reach, may_join, false)
  return q and math.sqrt((q.x - e.position.x) ^ 2 + (q.y - e.position.y) ^ 2) <= reach and q or nil
end

return M

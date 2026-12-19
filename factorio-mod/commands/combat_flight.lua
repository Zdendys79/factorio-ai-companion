-- Where a companion flees to (factorio-ai docs/combat.md 3.4, 3.7; commands/combat_loop.lua):
-- away from the threat, towards her haven -- the nearest of her force's gun turrets, a guard (for
-- a builder: one not fighting) and her base (her spiral's centre, else her force's spawn) that
-- lies off every seen nest's reach along a way clear of them -- turned off every seen nest's
-- reach (P28: the nest book only), never farther than the flight's reach.
--   in_danger(surface, p, wave_extra, skip) -- the nearest seen nest structure (but those `skip`
--                               holds by unit: a clearing's) whose reach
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
--                               away from the group turned by TURNS[turn + 1], no haven blended;
--                               one rule for every goal: of its candidate ways (TURNS round that
--                               direction, then straight to her base) the first safe one -- on
--                               known ground, off every seen nest and wave, no unit of the group
--                               near -- else the least threatened; nil at her base with every way
--                               threatened (she holds there)
--   known(si, q)             -- whether every chunk within the largest worm reach of q was seen
--   way_clear(e, q)          -- whether her straight way to q is known ground off every seen nest
local u = require("commands.init")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local nest_book = require("commands.nest_book")
local attack_book = require("commands.attack_book")
local seen_map = require("commands.seen_map")

local M = {}

-- the turns (degrees) off her straight flight tried in order when its way crosses a seen nest
M.TURNS = { 0, 30, -30, 60, -60, 90, -90, 120, -120, 150, -150, 180 }
M.SAMPLE_STEP = 16 -- tiles between two points of a way checked against the seen nests (under
-- the smallest reach: a small worm's 25 + 2)

function M.in_danger(surface, p, wave_extra, skip)
  return nest_book.within(surface.index, p, function(rec)
    return skip and skip[rec.unit] and -1 or numbers.reach(rec.name) + threat.WORM_MARGIN
  end) or attack_book.wave_at(surface.index, p, threat.WATCH + (wave_extra or 0))
end

function M.escapes(e, group)
  local gain = (group.speed or 0) - prototypes.entity[e.name].running_speed
  local gap = group.nearest and group.nearest.distance or 0
  return gain <= 0 or gain * (group.pursue_ticks or 0) < gap
end

-- Tiles round a point that must have been seen for it to be known ground: the largest reach of
-- an enemy structure the game has (a worm's range, combat_numbers.reach) + WORM_MARGIN.
local known_reach
local function known_margin()
  if not known_reach then
    known_reach = 0
    for name in pairs(prototypes.get_entity_filtered({ { filter = "type", type = { "turret" } } })) do
      known_reach = math.max(known_reach, numbers.reach(name))
    end
    known_reach = known_reach + threat.WORM_MARGIN
  end
  return known_reach
end

-- Whether point `q` on surface `si` is known ground (P28: what was never seen may hold a nest):
-- every chunk within known_margin of it was seen.
function M.known(si, q)
  local r = known_margin()
  for cx = math.floor((q.x - r) / 32), math.floor((q.x + r) / 32) do
    for cy = math.floor((q.y - r) / 32), math.floor((q.y + r) / 32) do
      if not seen_map.is_seen(si, cx * 32, cy * 32) then
        return false
      end
    end
  end
  return true
end

-- The threat on the straight way from `from` by (dx, dy) x `reach`: at each of its points one for
-- ground never seen (M.known), two for a seen nest's reach or -- `waves` -- a wave's area, and one
-- for each unit of `units` within her watch of it that the way brings her nearer to; 0: a safe way.
local function way_threat(e, from, dx, dy, reach, units, waves)
  local samples = math.max(1, math.ceil(reach / M.SAMPLE_STEP))
  local si, total = e.surface.index, 0
  for k = 1, samples do
    local t = reach * k / samples
    local q = { x = from.x + dx * t, y = from.y + dy * t }
    total = total + (M.known(si, q) and 0 or 1)
    local nest = nest_book.within(si, q, function(rec)
      return numbers.reach(rec.name) + threat.WORM_MARGIN
    end)
    if nest or (waves and attack_book.wave_at(si, q, threat.WATCH)) then
      total = total + 2
    end
    for _, one in ipairs(units or {}) do
      local at = one.entity.valid and one.entity.position
      if at and u.distance(at, q) <= threat.WATCH and u.distance(at, q) < u.distance(at, from) then
        total = total + 1
      end
    end
  end
  return total
end

local function clear_way(e, from, dx, dy, reach)
  return way_threat(e, from, dx, dy, reach, nil, true) == 0
end

-- Whether the straight way from where she stands to `q` is safe ground off every seen nest (a
-- wave's area aside: a guard walks to it -- commands/combat_errand.lua's defence).
function M.way_clear(e, q)
  local p = e.position
  local length = u.distance(p, q)
  if length == 0 then
    return true
  end
  return way_threat(e, p, (q.x - p.x) / length, (q.y - p.y) / length, length, nil, false) == 0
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

-- Her base: her spiral's centre, else her force's spawn.
local function home_of(cid, e)
  local spiral = storage.scout_spiral and storage.scout_spiral[cid]
  return spiral and { x = spiral.cx, y = spiral.cy } or e.force.get_spawn_position(e.surface)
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
  if base then
    out[#out + 1] = home_of(cid, e)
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

-- The ways a flight may take (module header): away from the group's centre blended towards her
-- haven -- with none safe, towards her base -- turned by each of TURNS, then straight to her base
-- (unless she stands there), each {dx, dy, length}.
local function candidates(cid, e, group, may_join, reach, turn)
  local p = e.position
  local haven_q = not turn and haven(cid, e, reach, may_join, true) or nil
  local ax, ay = unit(p.x - group.x, p.y - group.y)
  if turn then
    ax, ay = turned(ax, ay, M.TURNS[turn % #M.TURNS + 1])
  end
  local home = home_of(cid, e)
  local toward = haven_q or home
  local bx, by = unit(toward.x - p.x, toward.y - p.y)
  local dx, dy = unit(ax + bx, ay + by)
  if dx == 0 and dy == 0 then
    dx, dy = ax, ay
  end
  local out = {}
  for _, degrees in ipairs(M.TURNS) do
    local tx, ty = turned(dx, dy, degrees)
    out[#out + 1] = { tx, ty, reach }
  end
  local to_home = u.distance(p, home)
  if to_home > u.ARRIVE then
    local hx, hy = unit(home.x - p.x, home.y - p.y)
    out[#out + 1] = { hx, hy, math.min(reach, to_home) }
  end
  return out
end

-- The flee goal (module header): the first candidate way that is safe (way_threat 0), else the
-- least threatened one; nil when every way is threatened and she stands at her base -- she holds
-- there.
function M.goal(cid, e, group, may_join, reach, turn)
  local p = e.position
  local best, least = nil, math.huge
  for _, way in ipairs(candidates(cid, e, group, may_join, reach, turn)) do
    local cost = way_threat(e, p, way[1], way[2], way[3], group.units, true)
    if cost == 0 then
      return { x = p.x + way[1] * way[3], y = p.y + way[2] * way[3] }
    end
    if cost < least then
      best, least = way, cost
    end
  end
  if u.distance(p, home_of(cid, e)) <= u.ARRIVE then
    return nil
  end
  return { x = p.x + best[1] * best[3], y = p.y + best[2] * best[3] }
end

function M.refuge(cid, e, reach, may_join)
  local q = haven(cid, e, reach, may_join, false)
  return q and math.sqrt((q.x - e.position.x) ^ 2 + (q.y - e.position.y) ^ 2) <= reach and q or nil
end

return M

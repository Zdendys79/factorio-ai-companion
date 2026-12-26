-- Where a flight from a wave goes and which of our turrets is her best refuge (factorio-ai
-- docs/combat.md 3.7; P28: a flight from moving enemies goes to our armed turrets).
--
-- Why: a wave marches from its spawner onto the base; a flight straight away from its units runs
-- ahead of it, with its faster units on her all the way. Out of its path -- across its heading --
-- it passes her by. And among our armed turrets the one with the most others in its fire is the
-- one that holds: a lone turret is overrun.
-- What:
-- - side_ways(cid, e, group): the ways ({dx, dy, across}) across the course of `group`, straight (`across`)
--   and turned 30 and 60 degrees towards its rear -- a flight's first candidate ways (combat_flight.goal
--   judges them as every other: free end, known ground, nests, waves, failed places, threat) --, on her own
--   side of its line, and in its path on either: the less threatened one is taken. Its course:
--   its centre in a wave's area (attack_book.wave_at with her watch as margin), that wave's from its spawner
--   to its first hit, else from its units to its centre; else, before it has hit anything, the one she
--   watches a marching group on (roam_motion.heading). None known: no way;
-- - across(p, group, hx, hy): the unit vector across the run (hx, hy) of `group` on the side of its line the
--   place `p` lies on;
-- - cover(points, q): how many of `points` (our armed turrets) stand within a gun turret's range
--   of `q` (its prototype's attack range; it counts itself).
local u = require("commands.init")
local geometry = require("commands.geometry")
local motion = require("commands.roam_motion")
local attack_book = require("commands.attack_book")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")

local M = {}

local TURNS = { 0, 30, 60 } -- (degrees from straight across, towards the wave's rear)

-- The wave's heading as a unit vector, or nil.
local function heading(record, wave, group)
  local fx, fy, tx, ty = record.sx, record.sy, record.hx, record.hy
  if not (fx and tx) then
    fx, fy, tx, ty = group.x, group.y, wave.x, wave.y
  end
  local dx, dy, length = geometry.unit(tx - fx, ty - fy)
  if length == 0 then
    return nil
  end
  return dx, dy
end

-- Whether a unit of `group` marches in a unit group of the game's (combat_threat.wave_of).
local function marches(group)
  for _, one in ipairs(group.units) do
    if threat.wave_of(one.entity) then
      return true
    end
  end
  return false
end

function M.across(p, group, hx, hy)
  local nx, ny = -hy, hx
  if (p.x - group.x) * nx + (p.y - group.y) * ny < 0 then
    return -nx, -ny
  end
  return nx, ny
end

-- The course of `group` she (`cid`, body `e`) flees across, or nil: that of the wave whose area its centre
-- lies in, else the one she watches it march on (a pack that hunts her turns with her).
local function course_of(cid, e, group)
  local wave = attack_book.wave_at(e.surface.index, group, threat.WATCH)
  if wave then
    return heading(storage.attack_book.attacks[wave.wave], wave, group)
  end
  local run = marches(group) and motion.heading(cid, group.units)
  if not run then
    return nil
  end
  local dx, dy = geometry.unit(run.x, run.y)
  return dx, dy
end

-- The sides of the line of `group`'s course (hx, hy) she at `p` may flee to: her own, and, in its path
-- (within its spread of that line), the other too.
local function sides_of(p, group, hx, hy)
  local nx, ny = M.across(p, group, hx, hy)
  local off = (p.x - group.x) * nx + (p.y - group.y) * ny
  return off <= (group.spread or 0) and { { nx, ny }, { -nx, -ny } } or { { nx, ny } }
end

function M.side_ways(cid, e, group)
  if not (group.units and #group.units > 0 and group.x) then
    return {}
  end
  local hx, hy = course_of(cid, e, group)
  if not hx then
    return {}
  end
  local out = {}
  for _, side in ipairs(sides_of(e.position, group, hx, hy)) do
    for _, degrees in ipairs(TURNS) do
      local a = math.rad(degrees)
      out[#out + 1] = { side[1] * math.cos(a) - hx * math.sin(a), side[2] * math.cos(a) - hy * math.sin(a),
        across = degrees == 0 }
    end
  end
  return out
end

function M.cover(points, q)
  local range, count = tools.turret_range(), 0
  for _, other in ipairs(points) do
    count = count + (u.distance(q, other) <= range and 1 or 0)
  end
  return count
end

return M

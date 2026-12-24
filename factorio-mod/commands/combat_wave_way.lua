-- Where a flight from a wave goes and which of our turrets is her best refuge (factorio-ai
-- docs/combat.md 3.7; P28: a flight from moving enemies goes to our armed turrets).
--
-- Why: a wave marches from its spawner onto the base; a flight straight away from its units runs
-- ahead of it, with its faster units on her all the way. Out of its path -- across its heading --
-- it passes her by. And among our armed turrets the one with the most others in its fire is the
-- one that holds: a lone turret is overrun.
-- What:
-- - side_ways(e, group): when `group`'s centre lies in a wave's area (attack_book.wave_at with
--   her watch as margin) whose heading is known (its spawner to its first hit, else its centre
--   from the units'), the ways ({dx, dy}) across that heading on her own side of its line, turned
--   0, 30 and 60 degrees towards its rear -- a flight's first candidate ways (combat_flight.goal
--   judges them as every other: free end, known ground, nests, waves, failed places, threat);
--   else none;
-- - across(e, group, hx, hy): the unit vector across the run (hx, hy) of `group` on her own side of
--   its line;
-- - cover(points, q): how many of `points` (our armed turrets) stand within a gun turret's range
--   of `q` (its prototype's attack range; it counts itself).
local u = require("commands.init")
local geometry = require("commands.geometry")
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

function M.across(e, group, hx, hy)
  local p, nx, ny = e.position, -hy, hx
  if (p.x - group.x) * nx + (p.y - group.y) * ny < 0 then
    return -nx, -ny
  end
  return nx, ny
end

function M.side_ways(e, group)
  if not (group.units and #group.units > 0 and group.x) then
    return {}
  end
  local wave = attack_book.wave_at(e.surface.index, group, threat.WATCH)
  local record = wave and storage.attack_book.attacks[wave.wave]
  local hx, hy = nil, nil
  if record then
    hx, hy = heading(record, wave, group)
  end
  if not hx then
    return {}
  end
  local nx, ny = M.across(e, group, hx, hy)
  local out = {}
  for _, degrees in ipairs(TURNS) do
    local a = math.rad(degrees)
    out[#out + 1] = { nx * math.cos(a) - hx * math.sin(a), ny * math.cos(a) - hy * math.sin(a) }
  end
  return out
end

function M.cover(points, q)
  local proto = prototypes.entity[tools.TURRET]
  local range = proto and proto.attack_parameters and proto.attack_parameters.range or 0
  local count = 0
  for _, other in ipairs(points) do
    count = count + (u.distance(q, other) <= range and 1 or 0)
  end
  return count
end

return M

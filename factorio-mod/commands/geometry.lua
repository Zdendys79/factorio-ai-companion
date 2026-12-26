-- Plane geometry of the map: segments, directions, bearings and boxes on plain numbers and
-- {x, y} points. It requires no module, so every module may ask it.
--
-- Why: the walks, flights, nests, waves and camps all ask the same few questions -- how near a leg
-- comes to a point, which way a point lies, what box holds a set of places -- and each is answered
-- here once. A distance, the point towards another, a turned direction and the eight sides are
-- commands/init.lua's (distance, toward, turned, SIDES).
-- What:
-- - leg_share(px, py, ax, ay, bx, by): where the segment a -> b comes nearest to the point p: its
--   share of the segment (0 at `a`, 1 at `b`) and the squared distance there;
-- - unit(dx, dy): the unit vector of a step and the step's length; 0, 0, 0 for no step;
-- - heading(from, to): the unit vector from one point to another and their distance; for two equal
--   points a fixed direction, due east, and 0 -- whoever must go some way always has one;
-- - at_bearing(centre, radius, angle): the point at a bearing (radians from east, clockwise on the
--   map) and distance;
-- - point_on(from, to, share): the point at that share of a leg;
-- - leg_points(from, to, step): the points of a leg after its start, evenly spaced at most `step`
--   apart, its end the last;
-- - widen(box, x, y): `box` {x1, y1, x2, y2} (one with no corners yet: empty) grown to hold a point;
-- - box_of(points): the box of a list of points ({} for none);
-- - box_middle(box): the middle of a box that holds a point, and half its diagonal;
-- - route(stops, from): the stops of one trip from the point `from` in walking order, each the
--   nearest to the one before it.
-- - tiles_round(p, radius, inner): the tile centres round the point p, nearest first, from `inner`
--   tiles (nil: 0) to `radius` tiles away;
-- - gathered(points, count, radius): whether `count` of the points lie within `radius` of one place;
-- - box_gap(box, p): how far point p lies from the box (0 inside it): no point of the box is nearer.
local M = {}

function M.leg_share(px, py, ax, ay, bx, by)
  local dx, dy = bx - ax, by - ay
  local length2 = dx * dx + dy * dy
  local share = length2 > 0 and ((px - ax) * dx + (py - ay) * dy) / length2 or 0
  share = share < 0 and 0 or (share > 1 and 1 or share)
  local ox, oy = ax + dx * share - px, ay + dy * share - py
  return share, ox * ox + oy * oy
end

function M.unit(dx, dy)
  local length = math.sqrt(dx * dx + dy * dy)
  if length == 0 then
    return 0, 0, 0
  end
  return dx / length, dy / length, length
end

function M.heading(from, to)
  local ux, uy, length = M.unit(to.x - from.x, to.y - from.y)
  if length == 0 then
    return 1, 0, 0
  end
  return ux, uy, length
end

function M.at_bearing(centre, radius, angle)
  return { x = centre.x + radius * math.cos(angle), y = centre.y + radius * math.sin(angle) }
end

function M.point_on(from, to, share)
  return { x = from.x + (to.x - from.x) * share, y = from.y + (to.y - from.y) * share }
end

function M.leg_points(from, to, step)
  local _, _, length = M.unit(to.x - from.x, to.y - from.y)
  local count = math.max(1, math.ceil(length / step))
  local points = {}
  for k = 1, count do
    points[k] = M.point_on(from, to, k / count)
  end
  return points
end

function M.widen(box, x, y)
  box.x1, box.y1 = math.min(box.x1 or x, x), math.min(box.y1 or y, y)
  box.x2, box.y2 = math.max(box.x2 or x, x), math.max(box.y2 or y, y)
end

function M.box_of(points)
  local box = {}
  for _, p in ipairs(points) do
    M.widen(box, p.x, p.y)
  end
  return box
end

function M.box_middle(box)
  local _, _, diagonal = M.unit(box.x2 - box.x1, box.y2 - box.y1)
  return { x = (box.x1 + box.x2) / 2, y = (box.y1 + box.y2) / 2 }, diagonal / 2
end

-- The index of the point of `points` nearest to `from` (the first of equals).
local function nearest_index(points, from)
  local best, best_length = nil, math.huge
  for i, p in ipairs(points) do
    local _, _, length = M.unit(p.x - from.x, p.y - from.y)
    if length < best_length then
      best, best_length = i, length
    end
  end
  return best
end

function M.route(stops, from)
  local left, walked = { table.unpack(stops) }, {}
  while #left > 0 do
    from = table.remove(left, nearest_index(left, from))
    walked[#walked + 1] = from
  end
  return walked
end

function M.tiles_round(p, radius, inner)
  local cx, cy = math.floor(p.x) + 0.5, math.floor(p.y) + 0.5
  local reach, least = math.ceil(radius), inner or 0
  local found = {}
  for dx = -reach, reach do
    for dy = -reach, reach do
      local tile = { x = cx + dx, y = cy + dy }
      local gap2 = (tile.x - p.x) ^ 2 + (tile.y - p.y) ^ 2
      if gap2 >= least * least and gap2 <= radius * radius then
        found[#found + 1] = { tile = tile, gap2 = gap2 }
      end
    end
  end
  table.sort(found, function(a, b)
    return a.gap2 < b.gap2
  end)
  local tiles = {}
  for i, candidate in ipairs(found) do
    tiles[i] = candidate.tile
  end
  return tiles
end

-- How many of `points` lie within `radius` of (x, y), its edge with them.
local function within(points, x, y, radius)
  local found = 0
  for _, p in ipairs(points) do
    found = found + ((p.x - x) ^ 2 + (p.y - y) ^ 2 <= radius ^ 2 + 1e-6 and 1 or 0)
  end
  return found
end

-- (a circle that holds the most of them has two of them on its edge, or one of them in its middle)
function M.gathered(points, count, radius)
  for i, p in ipairs(points) do
    if within(points, p.x, p.y, radius) >= count then
      return true
    end
    for j = i + 1, #points do
      local ux, uy, apart = M.unit(points[j].x - p.x, points[j].y - p.y)
      local off = radius ^ 2 - (apart / 2) ^ 2
      if apart > 0 and off >= 0 then
        local x, y, side = p.x + ux * apart / 2, p.y + uy * apart / 2, math.sqrt(off)
        if within(points, x - uy * side, y + ux * side, radius) >= count
          or within(points, x + uy * side, y - ux * side, radius) >= count then
          return true
        end
      end
    end
  end
  return false
end

function M.box_gap(box, p)
  local dx = math.max(box.x1 - p.x, 0, p.x - box.x2)
  local dy = math.max(box.y1 - p.y, 0, p.y - box.y2)
  return math.sqrt(dx ^ 2 + dy ^ 2)
end

return M

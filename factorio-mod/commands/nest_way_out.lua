-- The way of a clearing's member out of the nest she stands in, round it to the gather point (factorio-ai
-- docs/combat.md 3.5; P28: an attack ends only by lack of ammunition or health) -- for
-- commands/nest_gather.lua, whose straight and once-turned ways serve who comes from outside.
--
-- Why: more stood at the nest than the attack reckoned and its kit was to be fetched; every way back to the
-- gather point led past a spawner of that very nest, so the order ended there and all walked home.
-- What:
-- - points(m, gather): the waypoints of member `m` ({cid, e, walk}: a gather walk) from inside her own
--   order's nest to `gather`: `out`, off all of that nest's structures at her own side of it or as near to
--   that as leads into no other danger, then along the circle round them; nil where she stands outside, or
--   no such way leads over known ground;
-- - walk_to(points, walk): the walk she makes to points[1]: on her way out the nest's own structures are no
--   entry of hers, she leaves them;
-- - enters(e, points, walk): what bars that whole way from where she stands, or nil.
local u = require("commands.init")
local geometry = require("commands.geometry")
local backline_way = require("commands.nest_backline_way")
local flight_way = require("commands.combat_flight")
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")

local M = {}

-- the bearings tried for her way out, off her own, in turns
local EXITS = { 0, 1 / 8, -1 / 8, 1 / 4, -1 / 4, 3 / 8, -3 / 8, 1 / 2 }

function M.walk_to(points, walk)
  if not points.out or points[1] ~= points.out then
    return walk
  end
  return { purpose = walk.purpose, own = walk.own, skip = nest_book.units_of(walk.own.parts) }
end

function M.enters(e, points, walk)
  return flight_way.way_enters(e, { e.position, points[1] }, M.walk_to(points, walk))
    or flight_way.way_enters(e, points, walk)
end

-- Whether every point of `points` is known ground for her body `e`.
local function is_known(e, points)
  for _, q in ipairs(points) do
    if not flight_way.known(e, q) then
      return false
    end
  end
  return true
end

-- The points from `out` along `circle` to `gather`, the shorter way round first; nil: none is free.
local function round_from(m, circle, out, gather)
  for _, side in ipairs({ 0, 1, -1 }) do
    local points = backline_way.route(circle, out, gather, side ~= 0 and side or nil)
    points.out = out
    if is_known(m.e, points) and not M.enters(m.e, points, m.walk) then
      return points
    end
  end
  return nil
end

-- The circle round the nest `own` with every keep-off of its structures in it.
local function circle_round(own, e)
  local radius = 0
  for _, rec in ipairs(own.parts) do
    radius = math.max(radius, u.distance(own, rec) + threat.structure_reach(rec.name, e))
  end
  return { centre = own, radius = radius }
end

function M.points(m, gather)
  local own, from = m.walk and m.walk.own, m.e.position
  local circle = own and own.parts and circle_round(own, m.e)
  if not circle or u.distance(from, own) >= circle.radius then
    return nil
  end
  local bearing = math.atan2(from.y - own.y, from.x - own.x)
  for _, turn in ipairs(EXITS) do
    local out = geometry.at_bearing(own, circle.radius + u.ARRIVE, bearing + turn * 2 * math.pi)
    local points = round_from(m, circle, out, gather)
    if points then
      return points
    end
  end
  return nil
end

return M

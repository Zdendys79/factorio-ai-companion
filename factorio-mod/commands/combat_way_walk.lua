-- What her body can walk of a straight way: whether the first stretch of a flight's is free, and where
-- a way off a group's course leads round what stands on it (factorio-ai docs/combat.md 3.4, 3.7;
-- commands/combat_flight.lua picks the goals, commands/combat_flight_check.lua judges a flight's
-- progress, commands/combat_aside_way.lua weighs the ways off a course).
--
-- Why: a flight's leg walks straight at once while its route is found (standing in the units'
-- reach kills her: combat_loop's leg); a goal whose straight way her body cannot pass -- a tree,
-- a rock, water, a building, the units themselves -- leaves her pushing against it, a check later
-- turned or renewed as stuck, while units faster than her close in. A goal is picked only for a way
-- she can walk at least as far as the progress check judges her by. And what stands on a way costs a
-- step or two when it is a tree, all the time she has when it is a lake or a long wall: only where it
-- can be passed tells which.
-- What:
-- - CHECK_TICKS: ticks between two looks at a flight's progress (combat_flight_check.PROGRESS_TICKS);
-- - blocked(e, from, q): the first point of the straight way from `from` to `q` -- within
--   CHECK_TICKS of her run (combat_threat.run_speed) -- where her body does not fit
--   (can_place_entity of her prototype, looked at every width of her collision box), or nil;
-- - track(e, q, tiles): the way she gets towards `q` in `tiles` tiles of walking, as the points she
--   walks through, her body free on each: straight on, at what stops her along its edge -- out of a bay,
--   round a corner --, on the side that takes fewer steps, to where the way to `q` is free past the place
--   she was stopped at, then straight at `q` again. It ends before `q` where those tiles are used up, or
--   where neither side leads past -- as far as her sight (combat_threat.SIGHT) and the seen map go: what
--   nobody saw is no way past.
local u = require("commands.init")
local geometry = require("commands.geometry")
local seen_map = require("commands.seen_map")
local threat = require("commands.combat_threat")

local M = {}

M.CHECK_TICKS = 120

-- The width of her body (her prototype's collision box), the step of the look along a way.
local function body_width(e)
  local box = prototypes.entity[e.name].collision_box
  return box.right_bottom.x - box.left_top.x
end

local function fits(e, at)
  return e.surface.can_place_entity({ name = e.name, position = at, force = e.force })
end

-- The first step of a way from `from` to look at: beyond her own body.
local function first_step(e, from, step)
  return u.distance(from, e.position) < step and 2 or 1
end

-- The first point of the straight way from `from` to `q`, within `stretch` tiles, where her body does
-- not fit, and the last free one before it; nil: none.
local function first_stop(e, from, q, stretch)
  local step = body_width(e)
  local first = first_step(e, from, step)
  for k = first, math.floor(stretch / step) do
    local at = u.toward(from, q, step * k)
    if not fits(e, at) then
      return at, k == first and from or u.toward(from, q, step * (k - 1))
    end
  end
  return nil
end

function M.blocked(e, from, q)
  local stretch = math.min(u.distance(from, q), threat.run_speed(e) * M.CHECK_TICKS)
  return (first_stop(e, from, q, stretch))
end

-- Whether her body stands free at `at`, on seen ground within her sight.
local function open_at(e, at)
  return u.distance(e.position, at) <= threat.SIGHT and seen_map.is_seen(e.surface.index, at.x, at.y)
    and fits(e, at)
end

-- The spot one step of `step` tiles from `at` at `turn` eighths of a turn off the heading {x, y}.
local function eighth(at, heading, turn, step)
  local angle = math.pi / 4 * turn
  local cos, sin = math.cos(angle) * step, math.sin(angle) * step
  return { x = at.x + heading.x * cos - heading.y * sin, y = at.y + heading.x * sin + heading.y * cos }
end

-- One step on of the walk `side` {points, walked, turn, hand} round what stops her, her hand on it: the
-- first free spot from the obstacle on, turning away from it. A corner's step is as long as the two it
-- cuts, its middle free too. false: none.
local function step_round(e, side, heading, step)
  local at = side.points[#side.points]
  for k = 0, 7 do
    local turn = side.turn + side.hand * k
    local corner = turn % 2 == 1
    local length = corner and step * math.sqrt(2) or step
    local spot = eighth(at, heading, turn, length)
    if open_at(e, spot) and (not corner or fits(e, geometry.point_on(at, spot, 0.5))) then
      side.points[#side.points + 1] = spot
      side.walked = side.walked + length
      side.turn = turn - side.hand * (corner and 3 or 2) -- (where the obstacle is, seen from there)
      return true
    end
  end
  return false
end

-- Whether her straight way from `at` to `q` is free until it is nearer to `q` than the `gap` at which she
-- was stopped: the obstacle is passed. Looked at from its far end: the obstacle lies there as a rule.
local function passed(e, at, q, gap)
  local step = body_width(e)
  local stretch = math.max(0, u.distance(at, q) - gap) + 2 * step
  for k = math.floor(stretch / step), first_step(e, at, step), -1 do
    if not fits(e, u.toward(at, q, step * k)) then
      return false
    end
  end
  return true
end

-- Her walk from `at`, stopped there on her way to `q`, along the obstacle to where it is passed, on the
-- side that takes the fewer tiles, `tiles` at most: its points and length; nil: neither side leads past.
local function round(e, at, q, tiles)
  local step, gap, heading = body_width(e), u.distance(at, q), {}
  heading.x, heading.y = geometry.heading(at, q)
  local sides = { { points = { at }, walked = 0, turn = 0, hand = 1 },
    { points = { at }, walked = 0, turn = 0, hand = -1 } }
  while #sides > 0 do
    local k = sides[2] and sides[2].walked < sides[1].walked and 2 or 1
    local side = sides[k]
    local goes = step_round(e, side, heading, step) and side.walked <= tiles
    local spot = side.points[#side.points]
    if not goes or u.distance(spot, at) < step / 2 then -- (once round it, back where she was stopped)
      table.remove(sides, k)
    elseif passed(e, spot, q, gap) then
      return side.points, side.walked
    end
  end
  return nil
end

function M.track(e, q, tiles)
  local points, at, left = {}, e.position, tiles
  while left > 0 do
    local length = u.distance(at, q)
    local stop, before = first_stop(e, at, q, math.min(length, left))
    if not stop then
      points[#points + 1] = left < length and u.toward(at, q, left) or q
      return points
    end
    left = left - u.distance(at, before)
    local past, walked = round(e, before, q, left)
    if not past then
      points[#points + 1] = before
      return points
    end
    for _, point in ipairs(past) do
      points[#points + 1] = point
    end
    left, at = left - walked, past[#past]
  end
  return points
end

return M

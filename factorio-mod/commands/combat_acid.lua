-- Where acid burns, and the way out of it and round it (factorio-ai docs/combat.md 2; P28, his answer to
-- question 5: the puddles a worm's spit leaves are kept off) -- the one owner of both questions for every
-- step of a fight: a walk, a stand to shoot from, a throw (commands/combat_dodge.lua takes the steps).
--
-- Why: a spit leaves a puddle (a "fire" entity of the enemy force, the stream's splash_fire_name:
-- acid-splash-fire-*, data/base/prototypes/entity/enemy-projectiles.lua) that bites whoever stands in it
-- for half a minute, its worm living or dead, and slows her. A step judged by its end alone crosses one to
-- and fro: both its edges are free of it.
-- What:
-- - KEEP: tiles off a puddle's centre she keeps: the arena saw them bitten up to 2 tiles off one (the
--   run-time API gives no fire's extent), and her body and a look's error of her place take the rest;
-- - DEAR: what a tile in a puddle costs of one off it; each worm that reaches a tile costs UNDER_FIRE
--   more: the way round one puddle led her under all the other worms, through the nest and alone;
-- - at(e): the nearest puddle within KEEP of her, or nil;
-- - near(e, goal): the places of the puddles in her sight her way to `goal` may meet;
-- - covers(puddles, p): whether the point `p` lies in one of them;
-- - tiles(puddles, from, goal): the tiles of the straight leg to `goal` that lie in one of them;
-- - way(e, goal, puddles): nil while the leg to `goal` is free of them, else the end of her next step round
--   them: the first of the cheapest way there in steps as she takes them -- one of eight directions, kept a
--   look: a free spot between two puddles where she cannot stop leads her from one into the other and back
--   --, her body free at each. Acid costs DEAR, so the way leads out of what she stands in first and then
--   round the rest, on the side the fewest worms reach; where the goal burns, or none leads there, to the
--   free place nearest to it; nil too with no step free.
-- A goal is {x, y} and `within`: the tiles off it that will do (nil: none).
local u = require("commands.init")
local geometry = require("commands.geometry")
local nearest = require("commands.nearest")
local threat = require("commands.combat_threat")

local M = {}

M.KEEP = 2.5

M.DEAR = 13 -- (off the worms a way less than 12 tiles longer is taken rather than one tile in a puddle)
local UNDER_FIRE = 2 -- tiles a tile costs more for each worm that reaches it
local ROOM = 12 -- tiles round her and her goal a way may lead through
local GRAIN = 0.5 -- tiles between two points a leg is looked at
-- the least tiles of a step of that search: slowed further she may turn on the way, and a shorter one would
-- end on the tile it began on
local LEAST_RUN = 1.4
local COST = 10 -- what a tile off the acid costs, in the whole numbers the search counts by

-- The enemy puddles that bite within `radius` tiles of `middle`.
local function burning(surface, middle, radius)
  return surface.find_entities_filtered({
    position = middle,
    radius = radius + M.KEEP,
    type = "fire",
    force = "enemy",
  })
end

-- The tiles from `p` to where `goal` is reached.
local function tiles_to(p, goal)
  return math.max(0, u.distance(p, goal) - (goal.within or 0))
end

function M.covers(puddles, p)
  for _, at in ipairs(puddles) do
    if u.distance(at, p) <= M.KEEP then
      return true
    end
  end
  return false
end

function M.at(e)
  return nearest.closest_in(burning(e.surface, e.position, 0), e.position)
end

function M.near(e, goal)
  local far = u.distance(e.position, goal) + ROOM * math.sqrt(2)
  local puddles = burning(e.surface, e.position, math.min(far, threat.SIGHT))
  for i, puddle in ipairs(puddles) do
    puddles[i] = puddle.position
  end
  return puddles
end

function M.tiles(puddles, from, goal)
  local length = tiles_to(from, goal)
  if #puddles == 0 or length == 0 then
    return 0
  end
  local leg, inside = geometry.leg_points(from, u.toward(from, goal, length), GRAIN), 0
  for _, p in ipairs(leg) do
    inside = inside + (M.covers(puddles, p) and 1 or 0)
  end
  return inside / #leg * length
end

-- The number of the square with sides of `side` tiles that (x, y) lies on, over the whole map.
local function square(x, y, side)
  return math.floor(y / side) * 2 ^ 24 + math.floor(x / side)
end

-- The squares of GRAIN tiles that lie in one of `puddles`, by their number.
local function burning_squares(puddles)
  local squares, reach = {}, math.ceil(M.KEEP / GRAIN) * GRAIN
  for _, at in ipairs(puddles) do
    local left, top = math.floor(at.x / GRAIN) * GRAIN, math.floor(at.y / GRAIN) * GRAIN
    for x = left - reach + GRAIN / 2, at.x + M.KEEP, GRAIN do
      for y = top - reach + GRAIN / 2, at.y + M.KEEP, GRAIN do
        if (x - at.x) ^ 2 + (y - at.y) ^ 2 <= M.KEEP ^ 2 then
          squares[square(x, y, GRAIN)] = true
        end
      end
    end
  end
  return squares
end

-- The worms in the watch of her body `e`, each with the tiles it reaches ({at, reach}).
local function worms_of(e)
  local out = {}
  for _, one in ipairs(threat.structures(e)) do
    if one.valid and one.type == "turret" then
      out[#out + 1] = { at = one.position, reach = threat.structure_reach(one.name, e) }
    end
  end
  return out
end

-- How many of the search's worms reach the tile of `p`.
local function under_fire(search, p)
  local tile = square(p.x, p.y, 1)
  if not search.fire[tile] then
    local count = 0
    for _, worm in ipairs(search.worms) do
      count = count + (u.distance(worm.at, p) <= worm.reach and 1 or 0)
    end
    search.fire[tile] = count
  end
  return search.fire[tile]
end

-- What the search's step from `from` to `to` costs.
local function step_cost(search, from, to)
  local inside, count = 0, math.ceil(search.run / GRAIN)
  for k = 1, count do
    local at = geometry.point_on(from, to, k / count)
    local burns = search.burns[square(at.x, at.y, GRAIN)]
    inside = inside + (burns and 1 or 0)
  end
  local tile = 1 + (M.DEAR - 1) * inside / count + UNDER_FIRE * under_fire(search, to)
  return math.ceil(COST * search.run * tile)
end

-- Whether her body `e` gets by the search's step to its end `spot`.
local function walkable(e, spot)
  for _, p in ipairs({ geometry.point_on(spot.from, spot, 0.5), spot }) do
    if not e.surface.can_place_entity({ name = e.name, position = p, force = e.force }) then
      return false
    end
  end
  return true
end

-- `spot` {x, y, cost, from = the spot the step to it begins at, first = the end of the way's first step}
-- noted to be looked at in the order of the least its whole way can cost.
local function note(search, spot)
  local left = math.max(0, u.distance(spot, search.goal) - search.within)
  local whole = math.max(search.cost, spot.cost + math.floor(COST * left))
  search.least[square(spot.x, spot.y, 1)] = spot.cost
  search.due[whole] = search.due[whole] or {}
  table.insert(search.due[whole], spot)
  search.open = search.open + 1
end

-- The eight steps on from `spot` noted: those that stay on the search's ground, to a tile not reached for
-- less.
local function step_on(search, spot)
  for eighth = 0, 7 do
    local to = geometry.at_bearing(spot, search.run, eighth * math.pi / 4)
    local least = search.least[square(to.x, to.y, 1)] or math.huge
    -- (the step's cost off the acid asked first: its squares are looked at only where it can be less)
    if spot.cost + COST * search.run < least and geometry.box_gap(search.box, to) <= ROOM then
      to.cost = spot.cost + step_cost(search, spot, to)
      if to.cost < least then
        to.from, to.first = spot, spot.first or { x = to.x, y = to.y }
        note(search, to)
      end
    end
  end
end

-- The next spot of `search`, its tile reached for no less since and her body `e` free on the way there, or
-- nil: no more.
local function next_spot(e, search)
  while search.open > 0 do
    local spot = table.remove(search.due[search.cost] or {})
    if not spot then
      search.cost = search.cost + 1
    else
      search.open = search.open - 1
      local tile = square(spot.x, spot.y, 1)
      if search.least[tile] == spot.cost then
        if not spot.from or walkable(e, spot) then
          return spot
        end
        search.least[tile] = nil -- (another step may get there)
      end
    end
  end
  return nil
end

function M.way(e, goal, puddles)
  if not M.covers(puddles, e.position) and M.tiles(puddles, e.position, goal) == 0 then
    return nil
  end
  if u.distance(e.position, goal) > threat.SIGHT then
    goal = u.toward(e.position, goal, threat.SIGHT) -- (no puddle is known beyond)
  end
  local run = math.max(threat.look_run(e), LEAST_RUN)
  local search = { goal = goal, within = math.max(goal.within or 0, run), run = run,
    box = geometry.box_of({ e.position, goal }), burns = burning_squares(puddles),
    worms = worms_of(e), fire = {}, least = {}, due = {}, open = 0, cost = 0 }
  note(search, { x = e.position.x, y = e.position.y, cost = 0 })
  local best, gap = nil, math.huge
  local spot = next_spot(e, search)
  while spot and gap > search.within do
    local off = u.distance(spot, goal)
    if off < gap and not search.burns[square(spot.x, spot.y, GRAIN)] then
      best, gap = spot, off
    end
    step_on(search, spot)
    spot = next_spot(e, search)
  end
  return best and best.first
end

return M

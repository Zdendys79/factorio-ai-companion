-- What a companion keeps off in a worm's reach (factorio-ai docs/combat.md 3.5; P28, his answer to
-- question 5: a worm hits only a target that moves in a constant direction -- she moves in turns --
-- and the acid puddles its spit leaves are kept off).
--
-- Why: a worm's stream leaves a puddle (a "fire" entity of the enemy force, the stream's
-- splash_fire_name: acid-splash-fire-worm-*, data/base/prototypes/entity/enemy-projectiles.lua)
-- that damages a ground unit standing in it for up to its lifetime (1800 ticks); standing still
-- in it to heal killed her (run 1220zj).
--   acid_at(e)            -- the nearest enemy puddle within ACID_KEEP of her, or nil
--   circle(cid, e, goal)  -- her step towards `goal` in a worm's reach ({step = direction}): turned
--                            45 degrees off the straight line, to the other side at every look (a
--                            worm's spit, led for a constant direction, misses), the first of
--                            those, straight, or 90 degrees off whose next look's point lies off
--                            every acid puddle
--   unsafe(e)             -- where she must not stand still to heal, and why: a seen nest's reach
--                            (a clearing's own worms too -- a heal is no errand: "nest"), a
--                            wave's area ("wave"), an acid puddle ("acid"); nil when none
--   ACID_KEEP             -- tiles off a puddle's centre: the largest stream splash radius of the
--                            game's worms (behemoth 2, enemy-constants.lua) -- the run-time API
--                            gives no fire's extent
local u = require("commands.init")
local flight_way = require("commands.combat_flight")
local threat = require("commands.combat_threat")

local M = {}

M.ACID_KEEP = 2

-- The nearest enemy puddle within ACID_KEEP of point `p` on `surface`, or nil.
local function acid_near(surface, p)
  local found = surface.find_entities_filtered({
    position = p,
    radius = M.ACID_KEEP,
    type = "fire",
    force = "enemy",
  })
  local best, best_distance = nil, math.huge
  for _, puddle in pairs(found) do
    local dx, dy = puddle.position.x - p.x, puddle.position.y - p.y
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance < best_distance then
      best, best_distance = puddle, distance
    end
  end
  return best
end

function M.acid_at(e)
  return acid_near(e.surface, e.position)
end

-- The direction (dx, dy) turned by `degrees`.
local function turned(dx, dy, degrees)
  local a = math.rad(degrees)
  return dx * math.cos(a) - dy * math.sin(a), dx * math.sin(a) + dy * math.cos(a)
end

function M.circle(cid, e, goal)
  storage.dodge = storage.dodge or {}
  local side = -(storage.dodge[cid] or 1)
  storage.dodge[cid] = side
  local p = e.position
  local length = u.distance(p, goal)
  local dx, dy = 1, 0
  if length > 0 then
    dx, dy = (goal.x - p.x) / length, (goal.y - p.y) / length
  end
  local ahead = prototypes.entity[e.name].running_speed * threat.LOOK_TICKS
  local first
  for _, degrees in ipairs({ 45 * side, -45 * side, 0, 90 * side, -90 * side }) do
    local vx, vy = turned(dx, dy, degrees)
    local q = { x = p.x + vx * ahead, y = p.y + vy * ahead }
    first = first or q
    if not acid_near(e.surface, q) then
      return { step = u.get_direction(p, q) }
    end
  end
  return { step = u.get_direction(p, first) }
end

function M.unsafe(e)
  local danger = flight_way.in_danger(e.surface, e.position)
  if danger then
    return danger, danger.wave and "wave" or "nest"
  end
  local puddle = M.acid_at(e)
  return puddle and puddle.position, "acid"
end

return M

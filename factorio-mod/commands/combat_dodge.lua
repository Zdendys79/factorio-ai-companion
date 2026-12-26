-- What a companion keeps off in a worm's reach (factorio-ai docs/combat.md 3.5; P28, his answer to
-- question 5: a worm hits only a target that moves in a constant direction -- she moves in turns --
-- and the acid puddles its spit leaves are kept off).
--
-- Why: every step of a fight must keep one more thing off her than the one it is taken for: the spits in
-- flight, and the acid of those that fell (commands/combat_acid.lua: where it burns, the way out and round).
-- What: a step is judged by the whole run of a look, never by its end alone, and none of them passes a
-- puddle while another does not; standing in one she leaves it by the shortest way, unturned: its bites and
-- its slow cost her more than a spit led for so short a run.
--   acid_at(e), ACID_KEEP -- combat_acid's: the nearest puddle that bites her where she stands, or nil
--   circle(cid, e, goal, safe) -- her step towards `goal` ({x, y}; `within`: the tiles off it that will do)
--                            in a worm's reach ({step = direction}): turned 45 degrees off her way there,
--                            to the other side at every look (a worm's spit, led for a constant direction,
--                            misses); of those, straight, and 90 degrees off, the first that meets no
--                            puddle, else the one with the fewest tiles in one (and `safe(q)` holds at
--                            its end, when given: none then is {step = nil})
--   run(e, goal, safe)    -- her step towards `goal` without those turns, at her full speed: turned as
--                            little as it takes to keep off the puddles and to where `safe(q)` holds,
--                            unturned where nothing does
--   clear(e, goal)        -- whether neither she nor her straight way to `goal` lies in a puddle
--   walk(e, goal)         -- that step where a puddle lies on the next WALK_LOOKS looks of her straight way
--                            to `goal`, or where she stands; nil: her walk may go on
--   straight(e, ways, safe) -- her step along the first of the directions `ways` ({dx, dy} each) that
--                            meets no puddle and is safe, at her full speed, or nil
--   orbit(cid, e, centre, radius, safe) -- her step round `centre` at `radius` (the arcs and circles of
--                            every movement in an attack, P28): towards the point one look's run
--                            ahead on that circle, in her own sense of turning, by circle's turns
--   arc(cid, e, centre, radius, safe) -- that step by `run`: the side changes make a spit miss and cost her
--                            half her run, which a biter gains on her
--   round_refuge(cid, e, place) -- her step round a refuge (a turret, a guard, her backline's home)
--                            at a turret spot's gap: the one circle she keeps to at any refuge
--   spiral(cid, e, centre) -- her step by circle's turns out from `centre` and half round it in her orbit's
--                            sense: two whose orbits are turned toward each other come together on their ways
--                            out
--   orbit_goal(cid, e, centre, radius) -- that point one look's run ahead on the circle, or the first after
--                            it no puddle lies on: she goes on round it, never waits before one
--   reverse(cid)          -- her orbit's sense of turning turned round (an arc's end)
--   turn_together(centre, one, other) -- the orbits of two companions ({cid, e} each) round `centre`
--                            turned toward each other, each by the shorter way round
--   turn_alike(members)   -- the orbits of `members` ({cid, e} each) turned one way: near each other they
--                            stay so
--   unsafe(e, skip)       -- where she must not stand still to heal, and why: a seen nest's reach
--                            (a clearing's own worms too -- a heal is no errand: "nest"; the
--                            structures of `skip`, her order's spawners, not), a wave's area
--                            ("wave"), an acid puddle ("acid"); nil when none
local u = require("commands.init")
local body_speed = require("commands.body_speed")
local geometry = require("commands.geometry")
local acid = require("commands.combat_acid")
local flight_way = require("commands.combat_flight")
local threat = require("commands.combat_threat")
local spots = require("commands.nest_turret_spots")

local M = {}

M.acid_at, M.ACID_KEEP = acid.at, acid.KEEP

local WALK_LOOKS = 2 -- looks of her run a walk's way is looked ahead for a puddle

-- the turns off her way tried in order, degrees: at her full speed; `side` of 1 or -1: in a worm's reach
local SHORTEST = { 0, 45, -45, 90, -90 }
local function turns_to(side)
  return { 45 * side, -45 * side, 0, 90 * side, -90 * side }
end

-- The direction (dx, dy) as her walk takes it: the nearest of the eight a walk has (a step's
-- direction, init.get_direction) -- the point it reaches is the one judged safe, never the
-- unrounded one up to 22.5 degrees off it.
local function walked(dx, dy)
  local a = math.rad(math.floor(math.deg(math.atan2(dy, dx)) / 45 + 0.5) * 45) -- (Lua 5.2: atan2)
  return math.cos(a), math.sin(a)
end

-- The most tiles she runs in one look: slowed by acid now, she may be out of it before the next.
local function longest_run(e)
  return math.max(threat.look_run(e), body_speed.unslowed(e) * threat.LOOK_TICKS)
end

-- Where `run` tiles along the direction `way` {dx, dy} really take her.
local function run_end(e, way, run)
  local vx, vy = walked(way[1], way[2])
  return { x = e.position.x + vx * run, y = e.position.y + vy * run }
end

-- Her step along the first of the directions `ways` whose run until the next look meets the least of
-- `puddles`, then the way on from its end to `goal` (nil: none asked) -- a turn that leads her where a puddle
-- bars it would be taken back at her next look --; of those only whose end is `safe` (when given). The step
-- (nil: none) and what the acid on it costs (0: none).
local function best_step(e, ways, safe, puddles, goal)
  local best, least = nil, math.huge
  for _, way in ipairs(ways) do
    local q = run_end(e, way, threat.look_run(e))
    if least > 0 and (not safe or safe(q)) then
      local farthest = run_end(e, way, longest_run(e))
      local onward = goal and acid.tiles(puddles, farthest, goal) or 0
      local cost = acid.DEAR * acid.tiles(puddles, e.position, farthest) + onward
      if cost < least then
        -- (slowed, a look's run is less than the walk's dead zone: 0)
        best, least = u.get_direction(e.position, q, 0), cost
      end
    end
  end
  return best, least
end

-- Her step to `goal`: turned off the straight way by the first of `turns` (degrees) that will do
-- (best_step) while that is free; else, or in a puddle, the next one of her way round the acid itself.
local function step_on(e, goal, turns, safe)
  local puddles = acid.near(e, goal)
  local round = acid.way(e, goal, puddles)
  local dx, dy = geometry.heading(e.position, round or goal)
  local ways = {}
  for i, degrees in ipairs(round and SHORTEST or turns) do
    ways[i] = { u.turned(dx, dy, math.rad(degrees)) }
  end
  return (best_step(e, ways, safe, round and {} or puddles, goal))
end

function M.straight(e, ways, safe)
  local step, cost = best_step(e, ways, safe, acid.near(e, e.position))
  return cost == 0 and not acid.at(e) and step or nil
end

function M.circle(cid, e, goal, safe)
  storage.dodge = storage.dodge or {}
  local side = -(storage.dodge[cid] or 1)
  storage.dodge[cid] = side
  return { step = step_on(e, goal, turns_to(side), safe) }
end

function M.run(e, goal, safe)
  return step_on(e, goal, SHORTEST, safe) or u.get_direction(e.position, goal, 0)
end

function M.clear(e, goal)
  return not acid.at(e) and acid.tiles(acid.near(e, goal), e.position, goal) == 0
end

function M.walk(e, goal)
  local stretch = math.min(u.distance(e.position, goal), WALK_LOOKS * longest_run(e))
  return not M.clear(e, u.toward(e.position, goal, stretch)) and M.run(e, goal) or nil
end

function M.reverse(cid)
  storage.orbit_sense = storage.orbit_sense or {}
  storage.orbit_sense[cid] = -(storage.orbit_sense[cid] or 1)
end

function M.turn_alike(members)
  storage.orbit_sense = storage.orbit_sense or {}
  local sense = storage.orbit_sense[members[1].cid] or 1
  for _, m in ipairs(members) do
    storage.orbit_sense[m.cid] = sense
  end
end

function M.turn_together(centre, one, other)
  local ax, ay = one.e.position.x - centre.x, one.e.position.y - centre.y
  local bx, by = other.e.position.x - centre.x, other.e.position.y - centre.y
  local sense = ax * by - ay * bx >= 0 and 1 or -1
  storage.orbit_sense = storage.orbit_sense or {}
  storage.orbit_sense[one.cid], storage.orbit_sense[other.cid] = sense, -sense
end

-- Her orbit's sense of turning: 1 or -1.
local function sense_of(cid)
  storage.orbit_sense = storage.orbit_sense or {}
  storage.orbit_sense[cid] = storage.orbit_sense[cid] or 1
  return storage.orbit_sense[cid]
end

function M.spiral(cid, e, centre)
  local dx, dy = geometry.heading(centre, e.position)
  local vx, vy = u.turned(dx, dy, sense_of(cid) * math.rad(45))
  local ahead = 2 * threat.look_run(e)
  return M.circle(cid, e, { x = e.position.x + ahead * vx, y = e.position.y + ahead * vy })
end

function M.orbit_goal(cid, e, centre, radius)
  local dx, dy = geometry.heading(centre, e.position)
  local turn = threat.look_run(e) / math.max(radius, 1)
  local puddles = acid.near(e, { x = 2 * centre.x - e.position.x, y = 2 * centre.y - e.position.y })
  local first
  for look = 1, math.ceil(2 * math.pi / turn) do
    local vx, vy = u.turned(dx, dy, sense_of(cid) * turn * look)
    local goal = { x = centre.x + radius * vx, y = centre.y + radius * vy }
    first = first or goal
    if not acid.covers(puddles, goal) then
      return goal
    end
  end
  return first
end

function M.orbit(cid, e, centre, radius, safe)
  return M.circle(cid, e, M.orbit_goal(cid, e, centre, radius), safe)
end

function M.arc(cid, e, centre, radius, safe)
  return { step = M.run(e, M.orbit_goal(cid, e, centre, radius), safe) }
end

function M.round_refuge(cid, e, place)
  return M.orbit(cid, e, place, spots.SPOT_GAP).step
end

function M.unsafe(e, skip)
  local danger = flight_way.in_danger(e, e.position, nil, skip)
  if danger then
    return danger, danger.wave and "wave" or "nest"
  end
  local puddle = M.acid_at(e)
  return puddle and puddle.position, "acid"
end

return M

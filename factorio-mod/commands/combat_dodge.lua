-- What a companion keeps off in a worm's reach (factorio-ai docs/combat.md 3.5; P28, his answer to
-- question 5: a worm hits only a target that moves in a constant direction -- she moves in turns --
-- and the acid puddles its spit leaves are kept off).
--
-- Why: a worm's stream leaves a puddle (a "fire" entity of the enemy force, the stream's
-- splash_fire_name: acid-splash-fire-worm-*, data/base/prototypes/entity/enemy-projectiles.lua)
-- that damages a ground unit standing in it for up to its lifetime (1800 ticks); standing still
-- in it to heal killed her (run 1220zj).
--   acid_at(e)            -- the nearest enemy puddle within ACID_KEEP of her, or nil
--   circle(cid, e, goal, safe) -- her step towards `goal` in a worm's reach ({step = direction}):
--                            turned 45 degrees off the straight line, to the other side at every
--                            look (a worm's spit, led for a constant direction, misses), the
--                            first of those, straight, or 90 degrees off whose next look's point
--                            lies off every acid puddle (and `safe(q)` holds, when given: none
--                            then is {step = nil})
--   orbit(cid, e, centre, radius, safe) -- her step round `centre` at `radius` (the arcs and circles of
--                            every movement in an attack, P28): towards the point one look's run
--                            ahead on that circle, in her own sense of turning, by circle's turns
--   arc(cid, e, centre, radius) -- that step without circle's turns, at her full speed: the side changes
--                            make a spit miss and cost her half her run, which a biter gains on her
--   round_refuge(cid, e, place) -- her step round a refuge (a turret, a guard, her backline's home)
--                            at a turret spot's gap: the one circle she keeps to at any refuge
--   orbit_goal(cid, e, centre, radius) -- that point one look's run ahead on the circle
--   reverse(cid)          -- her orbit's sense of turning turned round (an arc's end)
--   hit_share(e, stream, distance, interval) -- the share of a worm's spits (`stream`:
--                            combat_tools.worm_stream; `interval`: ticks between its spits) that
--                            hit her at `distance` while she moves by circle's turns: each spit
--                            aimed where her heading at its shot would take her in the time its
--                            aim leads for, a hit when she stands within its splash radius of that
--                            point when the stream lands; every tick of one period of her turns is
--                            a shot, the worst of the stream's speeds (its deviation either way);
--                            a hit's sticker slows her (stream.slow for stream.slow_ticks), so a
--                            spit within that of a hit meets her slowed: the share settled from
--                            "every spit hit" (the worst steady share) until a live run measures
--                            it ([combat] hit lines)
--   unsafe(e, skip)       -- where she must not stand still to heal, and why: a seen nest's reach
--                            (a clearing's own worms too -- a heal is no errand: "nest"; the
--                            structures of `skip`, her order's spawners, not), a wave's area
--                            ("wave"), an acid puddle ("acid"); nil when none
--   ACID_KEEP             -- tiles off a puddle's centre: the largest stream splash radius of the
--                            game's worms (behemoth 2, enemy-constants.lua) -- the run-time API
--                            gives no fire's extent
local u = require("commands.init")
local geometry = require("commands.geometry")
local nearest = require("commands.nearest")
local flight_way = require("commands.combat_flight")
local threat = require("commands.combat_threat")
local spots = require("commands.nest_turret_spots")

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
  return nearest.closest_in(found, p)
end

function M.acid_at(e)
  return acid_near(e.surface, e.position)
end

-- The direction (dx, dy) as her walk takes it: the nearest of the eight a walk has (a step's
-- direction, init.get_direction) -- the point it reaches is the one judged safe, never the
-- unrounded one up to 22.5 degrees off it.
local function walked(dx, dy)
  local a = math.rad(math.floor(math.deg(math.atan2(dy, dx)) / 45 + 0.5) * 45) -- (Lua 5.2: atan2)
  return math.cos(a), math.sin(a)
end

function M.circle(cid, e, goal, safe)
  storage.dodge = storage.dodge or {}
  local side = -(storage.dodge[cid] or 1)
  storage.dodge[cid] = side
  local p = e.position
  local dx, dy = geometry.heading(p, goal)
  local ahead = threat.look_run(e)
  local first
  for _, degrees in ipairs({ 45 * side, -45 * side, 0, 90 * side, -90 * side }) do
    local vx, vy = walked(u.turned(dx, dy, math.rad(degrees)))
    local q = { x = p.x + vx * ahead, y = p.y + vy * ahead } -- (where her step really takes her)
    first = first or q
    if not acid_near(e.surface, q) and (not safe or safe(q)) then
      return { step = u.get_direction(p, q, 0) } -- (slowed, a look's run is less than the walk's dead zone)
    end
  end
  return { step = not safe and u.get_direction(p, first, 0) or nil }
end

function M.reverse(cid)
  storage.orbit_sense = storage.orbit_sense or {}
  storage.orbit_sense[cid] = -(storage.orbit_sense[cid] or 1)
end

function M.orbit_goal(cid, e, centre, radius)
  storage.orbit_sense = storage.orbit_sense or {}
  local sense = storage.orbit_sense[cid] or 1
  storage.orbit_sense[cid] = sense
  local dx, dy = geometry.heading(centre, e.position)
  local vx, vy = u.turned(dx, dy, sense * threat.look_run(e) / math.max(radius, 1))
  return { x = centre.x + radius * vx, y = centre.y + radius * vy }
end

function M.orbit(cid, e, centre, radius, safe)
  return M.circle(cid, e, M.orbit_goal(cid, e, centre, radius), safe)
end

function M.arc(cid, e, centre, radius)
  local goal = M.orbit_goal(cid, e, centre, radius)
  if acid_near(e.surface, goal) then
    return M.circle(cid, e, goal)
  end
  return { step = u.get_direction(e.position, goal, 0) }
end

function M.round_refuge(cid, e, place)
  return M.orbit(cid, e, place, spots.SPOT_GAP).step
end

-- Her place `t` ticks into her turns at `speed` tiles a tick (her line along x, each look's
-- leg 45 degrees to the other side of it, the first to the left) and her velocity then.
local function zigzag(t, speed, look)
  local along, across = speed * math.cos(math.rad(45)), speed * math.sin(math.rad(45))
  local leg = math.floor(t / look)
  local into = t - leg * look
  local side = leg % 2 == 0 and into or look - into
  return { x = along * t, y = across * side }, { x = along, y = leg % 2 == 0 and across or -across }
end

-- The share of spits flying `flight` tiles a tick that hit her moving by circle's turns at
-- `speed` tiles a tick (module header): every tick of one period of her turns is a shot.
local function turns_share(stream, distance, speed, flight)
  local look = threat.LOOK_TICKS
  local led = stream.lead > 0 and distance / stream.lead or 0
  local ticks = distance / flight
  local hits = 0
  for shot = 0, 2 * look - 1 do
    local at, velocity = zigzag(shot, speed, look)
    local aim = { x = at.x + velocity.x * led, y = at.y + velocity.y * led }
    if u.distance(zigzag(shot + ticks, speed, look), aim) <= stream.radius then
      hits = hits + 1
    end
  end
  return hits / (2 * look)
end

-- The worst share at `speed` over the stream's speeds (its speed less and plus its deviation).
local function worst_share(stream, distance, speed)
  local deviation = stream.deviation or 0
  local worst = 0
  for _, flight in ipairs({ stream.speed - deviation, stream.speed, stream.speed + deviation }) do
    worst = math.max(worst, turns_share(stream, distance, speed, math.max(flight, 1e-6)))
  end
  return worst
end

-- fixed-point steps of hit_share's slowed share (it settles in a few)
local SETTLE_STEPS = 50

function M.hit_share(e, stream, distance, interval)
  local speed = threat.run_speed(e)
  local free = worst_share(stream, distance, speed)
  local slowed = worst_share(stream, distance, speed * (stream.slow or 1))
  local covered = math.ceil((stream.slow_ticks or 0) / (interval or math.huge))
  local share = 1
  for _ = 1, SETTLE_STEPS do
    local slowed_share = 1 - (1 - share) ^ covered
    share = free * (1 - slowed_share) + slowed * slowed_share
  end
  return share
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

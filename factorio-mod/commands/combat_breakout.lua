-- Her way out of a ring of units in a flight (factorio-ai docs/combat.md 3.7; P28, his word: she
-- keeps moving, never holds a position).
--
-- Why: units next to her hold her body with theirs -- her walk does not move her, re-asking its
-- path helps nothing while they bite (runs 1221-08, 1221-0a: walks stalled in place among units).
-- What:
-- - move(cid, e, rec, flight, group): with units adjacent (within their attack range plus RING
--   tiles) and her last look's walk under STILL_TILES, her flight's walk is dropped and her step
--   goes out of the ring at once (no path asked): towards the side with the fewest adjacent units
--   (of the eight directions, the units within SIDE_DEGREES of each counted; a tie: the one nearest
--   her flight's goal), turned on a short arc by combat_dodge.circle; a side whose step lands in a
--   worm's keep-off (combat_threat.off_worms: its range + margin) is never taken while another is
--   off every worm (the ring's open side often faces the nest); she shoots on (her aim is the
--   loop's). "break" when she steps out, else nil (the place she stood noted for the next look).
local u = require("commands.init")
local threat = require("commands.combat_threat")
local dodge = require("commands.combat_dodge")
local combat_log = require("commands.combat_log")

local M = {}

M.RING = u.ARRIVE -- tiles beyond a unit's attack range within which it holds her
M.STILL_TILES = 0.5 -- under this moved over one look: her walk did not move her
M.SIDE_DEGREES = 67.5 -- a unit within this of a direction stands on that side

local SIDES = {
  { 1, 0 }, { 1, 1 }, { 0, 1 }, { -1, 1 }, { -1, 0 }, { -1, -1 }, { 0, -1 }, { 1, -1 },
}

-- The units of `group` holding her (within their attack range plus RING).
local function adjacent(group)
  local out = {}
  for _, one in ipairs(group.units or {}) do
    if one.entity.valid and one.distance <= ((one.row and one.row.range) or 1) + M.RING then
      out[#out + 1] = one
    end
  end
  return out
end

-- The unit vector of side `side` and the count of `ring` units on it, seen from `p`.
local function on_side(side, ring, p)
  local length = math.sqrt(side[1] ^ 2 + side[2] ^ 2)
  local dx, dy = side[1] / length, side[2] / length
  local cosine, count = math.cos(math.rad(M.SIDE_DEGREES)), 0
  for _, one in ipairs(ring) do
    local q = one.entity.position
    local d = math.max(u.distance(p, q), 1e-6)
    if ((q.x - p.x) * dx + (q.y - p.y) * dy) / d > cosine then
      count = count + 1
    end
  end
  return dx, dy, count
end

-- The worm turrets whose keep-off a step of `run` tiles from her could reach.
local function worms_near(e, run)
  return e.surface.find_entities_filtered({
    position = e.position,
    radius = threat.widest_reach(e, { "turret" }) + run,
    force = "enemy",
    type = "turret",
  })
end

-- Whether key `a` sorts before key `b` (lexicographic, smaller first).
local function before(a, b)
  for i = 1, #a do
    if a[i] ~= b[i] then
      return a[i] < b[i]
    end
  end
  return false
end

-- The opening of `ring` round `p`: of the directions whose step of `run` tiles lands off every
-- worm's keep-off (all, when none does), the one with the fewest units on its side, a tie to the
-- one nearest `goal` (nil: the first).
local function opening(e, ring, p, goal, run)
  local worms = worms_near(e, run)
  local best, best_key = nil, nil
  for _, side in ipairs(SIDES) do
    local dx, dy, count = on_side(side, ring, p)
    local off = threat.off_worms(e, { x = p.x + dx * run, y = p.y + dy * run }, worms) and 0 or 1
    local lean = goal and ((goal.x - p.x) * dx + (goal.y - p.y) * dy) or 0
    local key = { off, count, -lean }
    if not best_key or before(key, best_key) then
      best, best_key = { dx, dy, worms = worms }, key
    end
  end
  return best
end

function M.move(cid, e, rec, flight, group)
  local p, last = e.position, flight.last_place
  flight.last_place = { x = p.x, y = p.y }
  local ring = adjacent(group)
  if #ring == 0 or not last or u.distance(p, last) >= M.STILL_TILES then
    flight.breaking = nil
    return nil
  end
  local goal = flight.queue and flight.queue.target or flight.refuge
  local run = threat.look_run(e)
  local way = opening(e, ring, p, goal, run)
  storage.walking_queues = storage.walking_queues or {}
  if flight.queue and storage.walking_queues[cid] == flight.queue then
    storage.walking_queues[cid] = nil
  end
  flight.queue, flight.check, flight.still = false, nil, nil -- (her leg asked again next look)
  local function safe(q)
    return threat.off_worms(e, q, way.worms)
  end
  local out = { x = p.x + way[1] * run, y = p.y + way[2] * run }
  -- (no turned step passes: the opening's own -- the fewest units, off a worm's reach when any
  -- side is -- never none: she does not stand inside the ring)
  rec.step = dodge.circle(cid, e, out, safe(out) and safe or nil).step or u.get_direction(p, out)
  if not flight.breaking then -- (one line a break-out, not one a look)
    combat_log.change(cid, e, "break-out", combat_log.about(group), string.format("%d units hold her", #ring))
  end
  flight.breaking = true
  return "break"
end

return M

-- Her way out of a ring of units in a flight, and the one choice of the side she steps out to
-- (factorio-ai docs/combat.md 3.7; P28, his word: she keeps moving, never holds a position).
--
-- Why: units next to her hold her body with theirs -- her walk does not move her, re-asking its
-- path helps nothing while they bite (runs 1221-08, 1221-0a: walks stalled in place among units).
-- What:
-- - sides(e, ring, goal): the eight sides of her as the points {x, y, danger} one look's run away,
--   best first: the least danger (none; a seen nest's; a worm's keep-off, combat_threat.off_worms --
--   the ring's open side often faces the nest), then the fewest units of `ring` (within
--   SIDE_DEGREES of the side), then the nearest `goal` -- a step out of a worm's reach that failed
--   takes the next of them (combat_still.break_out);
-- - adjacent(group): the units holding her (within their attack range plus RING tiles);
-- - move(cid, e, rec, flight, group): with units adjacent and her last look's walk under
--   STILL_TILES, her flight's walk is dropped and her step goes out of the ring at once (no path
--   asked) to the first of sides, turned on a short arc by combat_dodge.circle into no worse a
--   danger; she shoots on (her aim is the loop's). "break" when she steps out, else nil (the place
--   she stood noted for the next look).
local u = require("commands.init")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local dodge = require("commands.combat_dodge")
local combat_log = require("commands.combat_log")
local walks = require("commands.walk")

local M = {}

M.RING = u.ARRIVE -- tiles beyond a unit's attack range within which it holds her
M.STILL_TILES = 0.5 -- under this moved over one look: her walk did not move her
M.SIDE_DEGREES = 67.5 -- a unit within this of a direction stands on that side

function M.adjacent(group)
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

-- The worm turrets whose keep-off a step of `run` tiles from her could reach: of her watch's read,
-- or of a search of their own where they reach farther than it.
local function worms_near(e, run)
  local reach = threat.widest_reach(e, { "turret" }) + run
  if reach > threat.WATCH then
    local query = { position = e.position, radius = reach, force = "enemy", type = "turret" }
    return e.surface.find_entities_filtered(query)
  end
  local worms = {}
  for _, one in ipairs(threat.structures(e)) do
    if one.valid and one.type == "turret" then
      worms[#worms + 1] = one
    end
  end
  return worms
end

-- The danger point `q` lies in, off the worms `worms`: a worm's keep-off is worse than another
-- seen structure's danger, whose units only come.
local CLEAR, NEST, WORM = 0, 1, 2
local function danger_at(e, q, worms)
  if not threat.off_worms(e, q, worms) then
    return WORM
  end
  return flight_way.nest_danger(e, q) and NEST or CLEAR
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

function M.sides(e, ring, goal)
  local p, run = e.position, threat.look_run(e)
  local worms, out = worms_near(e, run), {}
  for i, side in ipairs(u.SIDES) do
    local dx, dy, count = on_side(side, ring, p)
    local q = { x = p.x + dx * run, y = p.y + dy * run }
    q.danger = danger_at(e, q, worms)
    local lean = goal and ((goal.x - p.x) * dx + (goal.y - p.y) * dy) or 0
    out[i] = { point = q, key = { q.danger, count, -lean, i } }
  end
  table.sort(out, function(a, b)
    return before(a.key, b.key)
  end)
  for i, side in ipairs(out) do
    out[i] = side.point
  end
  return out, worms
end

function M.move(cid, e, rec, flight, group)
  local p, last = e.position, flight.last_place
  flight.last_place = { x = p.x, y = p.y }
  local ring = M.adjacent(group)
  if #ring == 0 or not last or u.distance(p, last) >= M.STILL_TILES then
    flight.breaking = nil
    return nil
  end
  local goal = flight.queue and flight.queue.target or flight.refuge
  local sides, worms = M.sides(e, ring, goal)
  local out = sides[1]
  walks.drop(cid, flight.queue)
  flight.queue, flight.check, flight.still = false, nil, nil -- (her leg asked again next look)
  local function safe(q)
    return danger_at(e, q, worms) <= out.danger
  end
  -- (no turned step passes: the side's own, never none: she does not stand inside the ring)
  rec.step = dodge.circle(cid, e, out, safe).step or u.get_direction(p, out, 0)
  if not flight.breaking then -- (one line a break-out, not one a look)
    combat_log.change(cid, e, "break-out", combat_log.about(group), string.format("%d units hold her", #ring))
  end
  flight.breaking = true
  return "break"
end

return M

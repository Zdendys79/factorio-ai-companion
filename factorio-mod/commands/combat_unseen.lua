-- The threats round a companion her group read does not hold (factorio-ai docs/combat.md 3.4;
-- commands/combat_loop.lua): an enemy structure in her watch whose danger her walk enters, and a
-- hit with no threat seen. Both start a flight; neither waits for the nest book.
--   hit(cid, e, units)          -- whether her health fell since her last look while neither
--                                  look read a unit (`units`: this look's count; a fight's bites
--                                  are no unseen hit, nor a worm's spit booked since -- that one is
--                                  combat_worm_hit's, fled straight from the worm; every look
--                                  keeps both: storage.combat_health)
--   threat(cid, e, skip, hit, found) -- the flight's threat, or nil: the nearest enemy structure
--                                  of `found` (the look's live read of her watch: combat_threat.read
--                                  -- what she sees now, booked or not; but
--                                  those `skip` holds by unit number) whose keep-off
--                                  (combat_threat.structure_reach: the one keep-off, plus her
--                                  run till her next look) she stands in, else the structure
--                                  whose keep-off her walk's straight way enters within her sight
--                                  (combat_flight.nest_on_leg, the test her walk is planned by);
--                                  else, `hit` while she stands at an acid puddle or fire
--                                  (combat_dodge.acid_at), that puddle: a short step off it;
--                                  else, `hit` and none of `skip` in her watch, the place just
--                                  ahead of her on her way (her last trail point behind her: the
--                                  way back is her trail, a turned flight's first ways), fled
--                                  beyond any enemy turret's range; none while she walks her
--                                  least exposed way home (combat_stranded.walking: she walks
--                                  away, and the units she meets on it are her group's flight)
local u = require("commands.init")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local dodge = require("commands.combat_dodge")
local stranded = require("commands.combat_stranded")

local M = {}

M.AHEAD = 2 -- tiles ahead of her a hit with no threat seen is fled from (her way's direction)

function M.hit(cid, e, units)
  storage.combat_health = storage.combat_health or {}
  local last = storage.combat_health[cid]
  storage.combat_health[cid] = { health = e.health, units = units }
  local spat = storage.worm_hits ~= nil and storage.worm_hits[cid] ~= nil -- (combat_worm_hit's)
  return type(last) == "table" and last.units == 0 and units == 0 and e.health < last.health and not spat
end

-- Her walk's target cut at her sight (nil: she does not walk).
local function way_end(cid, p)
  local walk = storage.walking_queues and storage.walking_queues[cid]
  local target = type(walk) == "table" and walk.target
  if not (target and target.x and target.y) then
    return nil
  end
  local length = u.distance(p, target)
  local share = length > threat.SIGHT and threat.SIGHT / length or 1
  return { x = p.x + (target.x - p.x) * share, y = p.y + (target.y - p.y) * share }
end

-- A danger's centre as a flight's threat: fled at least `radius` from where she stands.
local function from_point(x, y, radius, why)
  return { x = x, y = y, pursue_distance = radius, pursue_ticks = 0, spread = 0, why = why }
end

local STRUCTURES = { turret = true, ["unit-spawner"] = true }

-- The structure of `found` she stands in the keep-off of, the nearest, else the one in her sight
-- whose keep-off her walk's way ahead enters (flight_way.nest_on_leg: the test her walk was
-- planned by, over the booked ones too -- a walk planned clear never makes her flee), as a
-- flight's threat; and whether a structure of `skip` is in her watch.
local function structure_ahead(cid, e, skip, found)
  local p = e.position
  local best, best_distance, owned = nil, math.huge, false
  for _, s in pairs(found) do
    -- (a structure killed this tick is read no further)
    local live = s.valid
    local skipped = live and skip ~= nil and skip[s.unit_number] ~= nil
    owned = owned or skipped
    if live and STRUCTURES[s.type] and not skipped then
      local radius, distance = threat.structure_reach(s.name, e), u.distance(p, s.position)
      if distance <= radius and distance < best_distance then
        best, best_distance = from_point(s.position.x, s.position.y, radius, "nest"), distance
      end
    end
  end
  local b = not best and way_end(cid, p)
  local ahead = b and flight_way.nest_on_leg(e, p, b, skip, true)
  if ahead then
    best = from_point(ahead.x, ahead.y, threat.structure_reach(ahead.name, e), "nest")
  end
  return best, owned
end

-- The place just ahead of her on her way: away from her last trail point, else towards her walk.
local function ahead(cid, e)
  local p = e.position
  local trail = storage.combat_trail and storage.combat_trail[cid]
  local back = trail and trail[#trail]
  local towards = back and { x = 2 * p.x - back.x, y = 2 * p.y - back.y } or way_end(cid, p) or p
  local length = u.distance(p, towards)
  local share = length > 0 and M.AHEAD / length or 0
  return { x = p.x + (towards.x - p.x) * share, y = p.y + (towards.y - p.y) * share }
end

function M.threat(cid, e, skip, hit, found)
  local seen, owned = structure_ahead(cid, e, skip, found)
  if stranded.walking(cid) then
    seen, owned = nil, true -- (her least exposed way home crosses a keep-off on purpose)
  end
  if seen or owned or not hit then
    return seen -- (a hit by her clearing's own nest in sight is its fight's: nest_clear.lua)
  end
  local acid = dodge.acid_at(e)
  if acid then
    return from_point(acid.position.x, acid.position.y, 2 * dodge.ACID_KEEP, "acid") -- (stepped off)
  end
  local q = ahead(cid, e)
  return from_point(q.x, q.y, flight_way.known_margin(e), "hit") -- (any turret's range left)
end

return M

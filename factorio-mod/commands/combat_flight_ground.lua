-- The ground a flight reads (factorio-ai docs/combat.md 3.7; P28: nothing unseen is safe; split out
-- of commands/combat_flight.lua, which re-exports its public reads): which enemy structure, camp
-- or wave keeps her off a point, whether a point is known ground, and the threat on a straight way.
--
-- Why: every flight goal, haven and way, the spiral's waypoints and a stranded member's way home
-- are judged by these same reads -- one place for them.
-- What (each documented in commands/combat_flight.lua's header where it is re-exported):
-- - nest_at(e, q): the enemy structure, booked or in her sight now, whose keep-off holds `q`;
-- - nest_danger(e, p, skip), camp_danger(e, q), keep_off(e, q, skip), in_danger(e, p, wave_extra,
--   skip): the seen nests', a camp's, either's, and a nest's or a wave's keep-off at a point;
-- - known_margin(e), known(e, q): known ground;
-- - samples(from, dx, dy, reach): the points of a straight way, SAMPLE_STEP apart at most;
-- - threat_to(e, q, units, waves, from): the threat on her straight way to `q` (way_threat);
-- - way_clear(e, q, from), exposure(e, q, from), way_enters(e, points): a way's safety;
-- - leg_enters(from, to, s, radius): whether a straight leg enters the circle round `s` (past its
--   start: leaving one she stands in is no entry);
-- - nest_on_leg(e, from, to, skip, sight_only): the structure whose keep-off a straight leg enters
--   -- the one test a walk is planned by (booked and in sight) and her flight looks ahead by (in
--   sight only: a walk planned clear of more never meets it) -- exact, no sampling.
local u = require("commands.init")
local threat = require("commands.combat_threat")
local nest_book = require("commands.nest_book")
local attack_book = require("commands.attack_book")
local roam_book = require("commands.roam_book")
local seen_map = require("commands.seen_map")

local M = {}

M.SAMPLE_STEP = 16 -- tiles between two points of a way checked against the seen nests (under
-- the smallest reach: a small worm's 25 + 2)

-- The enemy structures she sees now (a live read within her watch, booked or not), read once a
-- tick: a flight's goals and ways keep off them as off the booked ones.
local sighted = { tick = -1 }
local function in_sight(e)
  local key = e.unit_number or 0
  if sighted.tick ~= game.tick then
    sighted = { tick = game.tick }
  end
  sighted[key] = sighted[key]
    or e.surface.find_entities_filtered({
      position = e.position,
      radius = threat.WATCH, -- (what the game shows round her: past the largest worm reach)
      force = "enemy",
      type = { "turret", "unit-spawner" },
    })
  return sighted[key]
end

-- The enemy structure -- booked on her surface, or in her sight now -- whose keep-off for her body
-- `e` (combat_threat.structure_reach) point `q` lies within, or nil.
function M.nest_at(e, q)
  local booked = nest_book.within(e.surface.index, q, function(rec)
    return threat.structure_reach(rec.name, e)
  end, threat.widest_reach(e))
  if booked then
    return booked
  end
  for _, s in pairs(in_sight(e)) do
    if s.valid and u.distance(s.position, q) <= threat.structure_reach(s.name, e) then
      return { x = s.position.x, y = s.position.y, name = s.name }
    end
  end
  return nil
end

function M.nest_danger(e, p, skip)
  return nest_book.within(e.surface.index, p, function(rec)
    return skip and skip[rec.unit] and -1 or threat.structure_reach(rec.name, e)
  end, threat.widest_reach(e))
end

-- The camp (roam_book) whose danger holds `q`, as a keep-off record {name, x, y}, or nil.
function M.camp_danger(e, q)
  local camp = roam_book.camp_at(e.surface.index, q)
  if not camp then
    return nil
  end
  return { name = string.format("a camp of %d units", camp.units or 0), x = camp.x, y = camp.y }
end

-- What keeps her off point `q`: a seen structure's keep-off (nest_danger, `skip` aside) or a
-- camp's danger (roam_book) -- the one keep-off read of her ways -- or nil.
function M.keep_off(e, q, skip)
  return M.nest_danger(e, q, skip) or M.camp_danger(e, q)
end

function M.in_danger(e, p, wave_extra, skip)
  return M.nest_danger(e, p, skip)
    or attack_book.wave_at(e.surface.index, p, threat.WATCH + (wave_extra or 0))
end

-- Tiles round a point that must have been seen for it to be known ground to her body `e`: the
-- largest keep-off of a worm the game has (combat_threat.widest_reach).
function M.known_margin(e)
  return threat.widest_reach(e, { "turret" })
end

-- Whether point `q` on surface `si` is known ground (P28: what was never seen may hold a nest):
-- every chunk within known_margin of it (for her body `e`) was seen.
function M.known(e, q)
  local si, r = e.surface.index, M.known_margin(e)
  for cx = math.floor((q.x - r) / 32), math.floor((q.x + r) / 32) do
    for cy = math.floor((q.y - r) / 32), math.floor((q.y + r) / 32) do
      if not seen_map.is_seen(si, cx * 32, cy * 32) then
        return false
      end
    end
  end
  return true
end

-- The points of the straight way from `from` by (dx, dy) x `reach`, every SAMPLE_STEP at most, its
-- end the last.
function M.samples(from, dx, dy, reach)
  local count = math.max(1, math.ceil(reach / M.SAMPLE_STEP))
  local out = {}
  for k = 1, count do
    local t = reach * k / count
    out[k] = { x = from.x + dx * t, y = from.y + dy * t }
  end
  return out
end

-- The threat on the straight way from `from` by (dx, dy) x `reach`: at each of its points one for
-- ground never seen (M.known), two for a seen nest's reach or -- `waves` -- nearer a group fled
-- from (roam_book) or in a wave's area, and one for each unit of `units` within her watch of it
-- that the way brings her nearer to; 0: a safe way.
-- Whether point `q` of a way from `from` lies nearer a group fled from, inside its danger.
local function towards_roam(si, from, q)
  local roam = roam_book.at(si, q)
  return roam ~= nil and u.distance(q, roam) < u.distance(from, roam)
end

local function way_threat(e, from, dx, dy, reach, units, waves)
  local si, total = e.surface.index, 0
  for _, q in ipairs(M.samples(from, dx, dy, reach)) do
    total = total + (M.known(e, q) and 0 or 1)
    -- (a turret -- no `waves` -- is a refuge from such a group)
    local moving = waves and (towards_roam(si, from, q) or attack_book.wave_at(si, q, threat.WATCH))
    if M.nest_at(e, q) or moving or M.camp_danger(e, q) then
      total = total + 2
    end
    for _, one in ipairs(units or {}) do
      local at = one.entity.valid and one.entity.position
      if at and u.distance(at, q) <= threat.WATCH and u.distance(at, q) < u.distance(at, from) then
        total = total + 1
      end
    end
  end
  return total
end

-- The threat on her straight way from where she stands -- or `from` -- to `q` (way_threat's
-- `units`, `waves`).
function M.threat_to(e, q, units, waves, from)
  local p = from or e.position
  local length = u.distance(p, q)
  if length == 0 then
    return 0
  end
  return way_threat(e, p, (q.x - p.x) / length, (q.y - p.y) / length, length, units, waves)
end

-- Whether the straight way from where she stands -- or `from` -- to `q` is safe ground off every
-- seen nest (a wave's area aside: a guard walks to it -- commands/combat_errand.lua's defence).
function M.way_clear(e, q, from)
  return M.exposure(e, q, from) == 0
end

-- The exposure of that way: its points on unseen ground or in a seen nest's or camp's danger
-- (way_threat; a stranded member's least exposed way home, commands/combat_stranded.lua).
function M.exposure(e, q, from)
  return M.threat_to(e, q, nil, false, from)
end

-- Where the straight leg `from` -> `to` comes nearest to point `s`: its share t of the leg (0 at
-- `from`) and that distance.
local function closest(from, to, s)
  local dx, dy = to.x - from.x, to.y - from.y
  local length2 = dx * dx + dy * dy
  local along = (s.x - from.x) * dx + (s.y - from.y) * dy
  local t = length2 > 0 and math.max(0, math.min(1, along / length2)) or 0
  return t, u.distance(s, { x = from.x + dx * t, y = from.y + dy * t })
end

-- Whether the leg `from` -> `to` enters the circle of `radius` round `s`: it comes within it past
-- its start (leaving one she stands in is no entry), at share t of the leg.
local function enters(from, to, s, radius)
  local t, nearest = closest(from, to, s)
  return t > 0 and nearest <= radius, t
end
M.leg_enters = enters

function M.nest_on_leg(e, from, to, skip, sight_only)
  local best, first = nil, math.huge
  local function weigh(x, y, name, unit)
    if skip and unit and skip[unit] then
      return
    end
    local s = { x = x, y = y }
    local hit, t = enters(from, to, s, threat.structure_reach(name, e))
    if hit and t < first then
      best, first = { x = x, y = y, name = name, unit = unit }, t
    end
  end
  if not sight_only then
    local mid = { x = (from.x + to.x) / 2, y = (from.y + to.y) / 2 }
    local span = u.distance(from, to) / 2 + threat.widest_reach(e)
    nest_book.each_near(e.surface.index, mid.x, mid.y, span, function(rec)
      weigh(rec.x, rec.y, rec.name, rec.unit)
    end)
  end
  for _, s in pairs(in_sight(e)) do
    if s.valid then
      weigh(s.position.x, s.position.y, s.name, s.unit_number)
    end
  end
  return best
end

-- The seen structure or camp the way through `points` comes nearer to within its keep-off for
-- her body `e` (leaving one she stands in is no approach), or nil -- a structure by nest_on_leg,
-- a camp's danger (roam_book) looked at every SAMPLE_STEP tiles of each leg.
function M.way_enters(e, points)
  local prev = points[1]
  for i = 2, #points do
    local from, to = points[i - 1], points[i]
    local nest = M.nest_on_leg(e, from, to)
    if nest then
      return nest
    end
    local count = math.max(1, math.ceil(u.distance(from, to) / M.SAMPLE_STEP))
    for k = 1, count do
      local q = { x = from.x + (to.x - from.x) * k / count, y = from.y + (to.y - from.y) * k / count }
      local rec = M.camp_danger(e, q)
      if rec and u.distance(q, rec) < u.distance(prev, rec) then
        return rec
      end
      prev = q
    end
  end
  return nil
end

return M

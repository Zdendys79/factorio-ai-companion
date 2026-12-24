-- A companion standing still in an enemy's reach: made visible and ended (factorio-ai
-- docs/combat.md 3.7; P28: never standing still in a fight).
--
-- Why: a stand in a worm's range or in units' sight kills her; the mechanism that held her is named
-- by one line (combat_still_line) and she is sent off -- a flight from a worm goes on as the same
-- flight, so its deadline, its first health (the doomed measure) and its stuck turns go on counting.
-- What:
-- - seen_by(e, units): the units of a read that see her (combat_threat.sees): they come for her.
-- - check(cid, e, rec, units, way) every look (`units`: her watch's) -> kind, hers, from, out: `hers`
--   the units that see her and are hers to answer -- any but a booked still camp's (roam_book:
--   avoided, her steps kept out of its sight by wave_guard) unless it comes closer. In reach of a
--   seen enemy (every seen structure whose keep-off holds her, a worm before a spawner, or units
--   that see her) and moved no more than MOVED tiles for STILL_TICKS: one line per stand place
--   (within one look's run of a told one) while she stays in reach. `kind` "worm" in a worm's
--   keep-off, with, when she has no flight, the flight's `from` (the worm) and kept goal `out`
--   straight out of it (as from its spit: combat_worm_hit.way_out) -- in a flight its goal set
--   there, her leg asked anew; on her stranded way home (`way`, its waypoint:
--   combat_stranded.way_point) no flight, her steps led to that waypoint; "units" when a unit of
--   hers comes closer (by more than MOVED since the last look) while she stands with no fight of
--   hers; else nil. Out of reach: forgotten.
-- - threat(cid, e, group): why the group of her wide read is a threat to her now -- "it sees her"
--   (seen_by) or "it comes at her" (a knot of it, roam_knots, judged by its own centre and course:
--   threat_course.comes -- one unit of a crowd running her way, or a wave passing farther, does not)
--   -- or nil: no threat, then booked (roam_book.note_seen), her ways and steps planned round its
--   sight (a way that enters it: no flight); of the units that see her only those that did not
--   come on are booked, as camps (roam_book.note_standing). Her look's units are noted for that
--   test here (roam_motion.watch): asked once a look, in every state
--   (commands/combat_look_read.lua); every flight from units goes by its answer
--   (commands/combat_loop.lua's decide).
-- - sees_her(group): whether a unit of the look's `group` sees her (its `threat`, that answer).
-- - read_of(kind, rec, group, hers, at_refuge): the read her look decides on -- `hers` alone (a
--   read of its own: combat_threat.group_of) on "units", or when she heals in their sight off a
--   refuge (at_refuge(): her turrets, an armed guard, her backline; a heal is out of every enemy's
--   sight, else it is a flight); else `group`.
-- - break_out(cid, e, rec, group) after the look of a flight or of that way: a step that did not
--   move her is counted; from FAILED_STEPS on, her step (rec.step) goes to another side each look,
--   in the order of combat_breakout.sides (`group`'s units next to her counted); the way out
--   itself (to the waypoint, on that way) was tried.
-- storage.combat_still[cid] = {x, y, since, worm, goal, stepped, failed, told = {{x, y}},
--   near = {[unit_number] = distance at the last look}}
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")
local breakout = require("commands.combat_breakout")
local worm_hit = require("commands.combat_worm_hit")
local roam_book = require("commands.roam_book")
local motion = require("commands.roam_motion")
local line = require("commands.combat_still_line")
local course = require("commands.threat_course")
local knots = require("commands.roam_knots")
local walks = require("commands.walk")

local M = {}

local SEES = "it sees her" -- (threat's answer when a unit of the group sees her)
M.MOVED = motion.MOVED -- tiles: a smaller change of her place is standing
M.STILL_TICKS = 60 -- ticks standing in reach before the line and the step out
M.FAILED_STEPS = 2 -- steps out that left her standing before another side is tried

-- The seen structure whose keep-off holds her: a worm (the nearest) before any other structure.
local function danger_of(e)
  return nest_book.within(e.surface.index, e.position, function(rec)
    return threat.structure_reach(rec.name, e)
  end, threat.widest_reach(e), function(rec, distance)
    return (rec.type == "turret" and 0 or 1e9) + distance
  end)
end

-- Her stand's record now (a new one where she moved), or nil out of every reach.
local function stand_of(cid, p, inside)
  local st = storage.combat_still[cid]
  if not inside then
    storage.combat_still[cid] = nil
    return nil
  end
  local shaped = st and type(st.told) == "table" and type(st.near) == "table"
  if not shaped then
    st = { told = {}, near = {} } -- (a record of an older shape is started afresh)
    storage.combat_still[cid] = st
  end
  if walks.moved_since(st, p, M.MOVED) then
    st.stepped, st.failed = nil, 0
  end
  return st
end

-- Whether her stand at `p` was told already (one line a stand place while she stays in reach).
local function told(st, p, run)
  for _, place in ipairs(st.told) do
    if u.distance(place, p) <= run then
      return true
    end
  end
  st.told[#st.told + 1] = { x = p.x, y = p.y }
  return false
end

function M.seen_by(e, units)
  local out = {}
  for _, one in ipairs(units) do
    if threat.sees(e, one) then
      out[#out + 1] = one
    end
  end
  return out
end

-- The units of `seen` hers to answer (any but a booked still camp's that keeps its distance) and
-- whether one of them comes closer; each one's distance noted for the next look.
local function hers_of(st, si, seen)
  local hers, near, coming = {}, {}, false
  for _, one in ipairs(seen) do
    local unit = one.entity.unit_number
    local closer = st.near[unit] ~= nil and one.distance < st.near[unit] - M.MOVED
    near[unit] = one.distance
    if closer or not roam_book.camp_at(si, one.entity.position) then
      hers[#hers + 1] = one
      coming = coming or closer
    end
  end
  st.near = near
  return hers, coming
end

-- Her step out of the worm `danger`'s keep-off, or on along her stranded way `way`: check's "worm"
-- answer.
local function worm_step(st, e, rec, danger, hers, way)
  st.failed = st.stepped and (st.failed or 0) + 1 or 0
  st.stepped = true
  if way then
    st.worm, st.goal = danger, way
    return "worm", hers
  end
  local from, goal = worm_hit.way_out(e, danger)
  st.worm, st.goal = danger, goal
  local flight = rec and rec.state == "flee" and rec.flight
  if not flight then
    return "worm", hers, from, { goal = goal, cost = math.huge }
  end
  if not (flight.goal and u.distance(flight.goal, goal) <= u.ARRIVE) then
    flight.goal, flight.goal_cost, flight.refuge = goal, math.huge, nil -- (the same flight, out)
    flight.queue = false -- (her leg asked anew by the flight's look)
  end
  return "worm", hers
end

function M.check(cid, e, rec, units, way)
  storage.combat_still = storage.combat_still or {}
  local danger, p, seen = danger_of(e), e.position, M.seen_by(e, units)
  local st = stand_of(cid, p, danger ~= nil or #seen > 0)
  if not st then
    return nil, {}
  end
  local hers, coming = hers_of(st, e.surface.index, seen)
  if game.tick - st.since < M.STILL_TICKS then
    return nil, hers
  end
  if not told(st, p, threat.look_run(e)) then
    line.tell(cid, e, rec, st.since, danger, seen)
  end
  if not (danger and danger.type == "turret") then
    st.worm = nil
    local fighting = rec and rec.state ~= "heal" -- (a flight or an engagement: its own rules)
    return coming and not fighting and "units" or nil, hers
  end
  return worm_step(st, e, rec, danger, hers, way)
end

function M.threat(cid, e, group)
  local si = e.surface.index
  motion.watch(cid, group.units)
  course.note(cid, group.units)
  local seen = M.seen_by(e, group.units)
  if #seen > 0 then
    roam_book.note_standing(cid, si, threat.group_of(seen, 0))
    return SEES
  end
  for _, part in ipairs(knots.knots(group)) do
    if course.comes(cid, e, part) then
      return "it comes at her"
    end
  end
  roam_book.note_seen(cid, si, group, e.position)
  return nil
end

function M.sees_her(group)
  return group.threat == SEES
end

function M.read_of(kind, rec, group, hers, at_refuge)
  local in_sight = rec and rec.state == "heal" and #hers > 0
  if kind ~= "units" and not (in_sight and not at_refuge()) then
    return group
  end
  return threat.group_of(hers, group.spawners)
end

function M.break_out(cid, e, rec, group)
  local st = storage.combat_still and storage.combat_still[cid]
  local moving = rec and (rec.state == "flee" or rec.state == "defend")
  if not (st and st.worm and moving) or st.failed < M.FAILED_STEPS then
    return
  end
  local out, others = u.get_direction(e.position, st.goal), {}
  for _, side in ipairs(breakout.sides(e, breakout.adjacent(group), st.goal)) do
    local step = u.get_direction(e.position, side)
    if step ~= out then -- (the way out itself failed)
      others[#others + 1] = step
    end
  end
  rec.step = others[1 + (st.failed - M.FAILED_STEPS) % #others]
end

return M

-- A companion standing still in an enemy's reach: made visible and ended (factorio-ai
-- docs/combat.md 3.7; P28: never standing still in a fight).
--
-- Why: a stand in a worm's range or in units' sight kills her; the mechanism that held her is named
-- by one line (combat_still_line) and she is sent off -- a flight from a worm goes on as the same
-- flight, so its deadline, its first health (the doomed measure) and its stuck turns go on counting.
-- What:
-- - seen_by(e, units): the units of a read that see her (within their prototype's vision_distance
--   plus her run until her next look): they come for her.
-- - check(cid, e, rec, units) every look (`units`: her watch's) -> kind, hers, from, out: `hers`
--   the units that see her and are hers to answer -- any but a booked still camp's (roam_book:
--   avoided, her steps kept out of its sight by wave_guard) unless it comes closer. In reach of a
--   seen enemy (every seen structure whose keep-off holds her, a worm before a spawner, or units
--   that see her) and moved no more than MOVED tiles for STILL_TICKS: one line per stand place
--   (within one look's run of a told one) while she stays in reach. `kind` "worm" in a worm's
--   keep-off, with, when she has no flight, the flight's `from` (the worm) and kept goal `out`
--   straight out of it (as from its spit: combat_worm_hit.way_out) -- in a flight its goal set
--   there, her leg asked anew; "units" when a unit of hers comes closer (by more than MOVED since
--   the last look) while she stands with no fight of hers; else nil. Units that see her and keep
--   their place for their pursuit time, booked nowhere yet, are booked a still camp (roam_book).
--   Out of reach: forgotten.
-- - threat(cid, e, group): why the group of her wide read is a threat to her now -- "it sees her"
--   (seen_by) or "it comes at her" (a unit's run since her last look, more than MOVED, carried on
--   as far as she stands, brings it within its sight of her -- a wave passing farther does not)
--   -- or nil: no threat, then each knot of it booked by itself (roam_knots, roam_book.note) -- a
--   camp only once every unit of the knot kept its place (within MOVED) for its pursuit time
--   (min_pursue_time: a wave that pauses is none), else a group on its way with its heading, never
--   a camp's record --, her ways and steps planned round its sight (a way that enters it: no
--   flight). Asked once a look, in every state (commands/combat_look_read.lua); every flight from
--   units goes by it (commands/combat_loop.lua's decide). storage.threat_near[cid] = {tick, at =
--   {[unit_number] = {x, y, since}}}: where each unit has kept its place since tick `since`.
-- - read_of(kind, rec, group, hers, at_refuge): the read her look decides on -- `hers` alone (a
--   read of its own: combat_threat.group_of) on "units", or when she heals in their sight off a
--   refuge (at_refuge(): her turrets, an armed guard, her backline; a heal is out of every enemy's
--   sight, else it is a flight); else `group`.
-- - break_out(cid, e, rec) after the flight's look: a step that did not move her is counted; from
--   FAILED_STEPS on, her step (rec.step) goes to another side each look -- the eight sides ranked
--   off every keep-off first, then nearest the way out; the way out itself was tried.
-- storage.combat_still[cid] = {x, y, since, worm, goal, stepped, failed, told = {{x, y}},
--   near = {[unit_number] = distance at the last look}, calm = {[unit_number] = {x, y, since}}}
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local worm_hit = require("commands.combat_worm_hit")
local roam_book = require("commands.roam_book")
local line = require("commands.combat_still_line")
local ground = require("commands.combat_flight_ground")

local M = {}

M.MOVED = 0.5 -- tiles: a smaller change of her place is standing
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
  local shaped = st and type(st.told) == "table" and type(st.near) == "table" and type(st.calm) == "table"
  if not shaped then
    st = { told = {}, near = {}, calm = {} } -- (a record of an older shape is started afresh)
    storage.combat_still[cid] = st
  end
  if not st.since or u.distance(st, p) > M.MOVED then
    st.x, st.y, st.since, st.stepped, st.failed = p.x, p.y, game.tick, nil, 0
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

-- How far the unit `entity` sees her before her next look (its vision_distance plus her `run`),
-- or nil for a unit with no prototype.
local function sight_of(entity, run)
  local proto = entity.valid and prototypes.entity[entity.name]
  return proto and (proto.vision_distance or 0) + run or nil
end

function M.seen_by(e, units)
  local run, out = threat.look_run(e), {}
  for _, one in ipairs(units) do
    local sight = sight_of(one.entity, run)
    if sight and one.distance <= sight then
      out[#out + 1] = one
    end
  end
  return out
end

-- The units of `seen` that kept their place (within MOVED tiles) for their pursuit time (prototype
-- min_pursue_time) and are not booked yet, booked a still camp (roam_book.note, still: it did not
-- come on): her later steps kept out of its sight (wave_guard). `st.calm[unit]`: {x, y, since}.
local function book_still(st, si, seen)
  local calm, still = {}, {}
  for _, one in ipairs(seen) do
    local unit, at = one.entity.unit_number, one.entity.position
    local was = st.calm[unit]
    if not roam_book.at(si, at) then
      local kept = was and u.distance(was, at) <= M.MOVED
      calm[unit] = kept and was or { x = at.x, y = at.y, since = game.tick }
      if game.tick - calm[unit].since >= (prototypes.entity[one.entity.name].min_pursue_time or 0) then
        still[#still + 1] = one
      end
    end
  end
  st.calm = calm
  if #still > 0 then
    roam_book.note(si, threat.group_of(still, 0), true)
  end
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
  book_still(st, si, seen)
  return hers, coming
end

-- Her step out of the worm `danger`'s keep-off: check's "worm" answer.
local function worm_step(st, e, rec, danger, hers)
  st.failed = st.stepped and (st.failed or 0) + 1 or 0
  st.stepped = true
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

function M.check(cid, e, rec, units)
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
  return worm_step(st, e, rec, danger, hers)
end

-- The places of `group`'s units: `at` now and `was` at her last look, by unit number -- each
-- {x, y, since}: where it has kept its place (within MOVED) since tick `since` (a unit that moved:
-- where it stands, since now) --, and the ticks since that look; `at` kept for the next look.
local function places(cid, group)
  storage.threat_near = storage.threat_near or {}
  local last = storage.threat_near[cid]
  local was = last and game.tick - last.tick <= 2 * threat.LOOK_TICKS and last.at or {}
  local at = {}
  for _, one in ipairs(group.units) do
    local id, p = one.entity.unit_number, one.entity.position
    if id then
      local old = was[id]
      at[id] = old and u.distance(old, p) <= M.MOVED and old or { x = p.x, y = p.y, since = game.tick }
    end
  end
  storage.threat_near[cid] = { tick = game.tick, at = at }
  return at, was, last and game.tick - last.tick or 0
end

-- Whether the unit `one`'s run since her last look (from `was`), carried on as far as she stands,
-- brings it within its sight of her (sight_of): it comes at her -- a unit on its way past her, or
-- away from her, does not.
local function heads_at(e, one, was, run)
  local p = one.entity.position
  local dx, dy = p.x - was.x, p.y - was.y
  local moved, sight = math.sqrt(dx * dx + dy * dy), sight_of(one.entity, run)
  if moved <= M.MOVED or not sight then
    return false
  end
  local k = (u.distance(p, e.position) + sight) / moved
  return ground.leg_enters(p, { x = p.x + dx * k, y = p.y + dy * k }, e.position, sight)
end

-- Whether every unit of the knot `part` (threat entries) has kept its place (`at`) for its
-- pursuit time (the prototype's min_pursue_time): it does not come on -- a camp; and, for a knot
-- on its way (most of its units ran more than MOVED since her last look, `was`, `ticks` ago, the
-- way the knot ran: a single runner is not the group), its mean run per tick {x, y} (nil when it
-- stands).
-- How many of the runs `runs` ({x, y} each) exceed MOVED the way of their sum (dx, dy).
local function runners(runs, dx, dy)
  local along = 0
  for _, run in ipairs(runs) do
    local ran = u.distance(run, { x = 0, y = 0 }) > M.MOVED and run.x * dx + run.y * dy > 0
    along = along + (ran and 1 or 0)
  end
  return along
end

local function knot_motion(part, at, was, ticks)
  local still, dx, dy, runs = true, 0, 0, {}
  for _, one in ipairs(part) do
    local id = one.entity.unit_number or 0
    local proto = prototypes.entity[one.entity.name]
    still = still and at[id] ~= nil and game.tick - at[id].since >= (proto and proto.min_pursue_time or 0)
    if was[id] then
      local p = one.entity.position
      runs[#runs + 1] = { x = p.x - was[id].x, y = p.y - was[id].y }
      dx, dy = dx + runs[#runs].x, dy + runs[#runs].y
    end
  end
  local on_way = not still and ticks > 0 and runners(runs, dx, dy) * 2 > #part
  return still, on_way and { x = dx / #runs / ticks, y = dy / #runs / ticks } or nil
end

function M.threat(cid, e, group)
  local at, was, ticks = places(cid, group)
  local run = threat.look_run(e)
  if #M.seen_by(e, group.units) > 0 then
    return "it sees her"
  end
  for _, one in ipairs(group.units) do
    local old = was[one.entity.unit_number or 0]
    if old and heads_at(e, one, old, run) then
      return "it comes at her"
    end
  end
  -- (no threat: each knot booked by itself -- a camp once it kept its place for its pursuit time,
  -- else a group on its way with its heading --, her ways and steps planned round its sight:
  -- nest_gather.move, wave_guard)
  roam_book.note(e.surface.index, group, function(part)
    return knot_motion(part, at, was, ticks)
  end, e.position)
  return nil
end

function M.read_of(kind, rec, group, hers, at_refuge)
  local in_sight = rec and rec.state == "heal" and #hers > 0
  if kind ~= "units" and not (in_sight and not at_refuge()) then
    return group
  end
  return threat.group_of(hers, group.spawners)
end

-- The side of the `rank`th place: off every keep-off first, then nearest the way out `goal`.
local function side(e, p, goal, rank)
  local run, sides = threat.look_run(e), {}
  for _, s in ipairs(u.SIDES) do
    local q = { x = p.x + s[1] * run, y = p.y + s[2] * run }
    local lean = ((goal.x - p.x) * s[1] + (goal.y - p.y) * s[2]) / math.sqrt(s[1] * s[1] + s[2] * s[2])
    sides[#sides + 1] = { q = q, off = flight_way.nest_danger(e, q) and 1 or 0, lean = lean }
  end
  table.sort(sides, function(a, b)
    if a.off ~= b.off then
      return a.off < b.off
    end
    return a.lean > b.lean
  end)
  return sides[rank].q
end

function M.break_out(cid, e, rec)
  local st = storage.combat_still and storage.combat_still[cid]
  if not (st and st.worm and rec and rec.state == "flee") or st.failed < M.FAILED_STEPS then
    return
  end
  local rank = 2 + (st.failed - M.FAILED_STEPS) % (#u.SIDES - 1) -- (the first, the way out, failed)
  rec.step = u.get_direction(e.position, side(e, e.position, st.goal, rank))
end

return M

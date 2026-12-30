-- A member stranded out of the base (factorio-ai docs/combat.md 3.6; P28: the helpers come home
-- to guard the base; B2: every hold is bounded, past its bound a fault).
--
-- Why: called home (combat_defend's home goal: a home call, or the mod's own recall of a member
-- left out of the base, commands/home_recall.lua) with every way home crossing a seen nest's reach,
-- she stood where she was with no bound -- a member lost to the work and left for the next attack
-- to find. A stranding is a hold: it is told once, bounded by the clearing's wait for a safe
-- member (nest_gather.BUSY_BOUND_TICKS: the run's no-progress window), and past its bound she
-- takes the way home least exposed to the danger, running and armed (her combat loop still reads
-- every look: units met on it are its rules'). That walk is the hold's own bounded answer, not a
-- fault: the hold ends with it (the controller's stranded.py reads "walking" and clears it).
-- What:
-- - move(cid, e, goal, why): her move home while no safe way exists (`why`: the way's refusal) --
--   nil while the hold runs (told once: "[WHY] stranded: ..."), past its bound {walk = point} along
--   the least exposed way (cheapest: straight, or round the danger it enters -- the group in
--   whose sight she stands, too -- by the points nest_gather.detours tries; combat_flight.exposure
--   summed over the legs; before them a safe one of any number of turns, safe_way; none whose worms she
--   would not survive, worm_toll.survives), told once ("[WHY] stranded: ... past its bound: ...": the hold
--   over, she walks) --
--   from an outlying building of the base too (home is the one home test, combat_defend.at_home);
--   a waypoint counts as reached at the spot the walker moved it to (nest_arrival.reached); a walk
--   given up drops its way (its waypoint, its last one too, kept as a place, below: the next least
--   exposed way, or none); the way walked to its end ends the stranding -- her call only the home
--   test ends (combat_defend.at_home);
--   A way met by units she flees from is no way on: at the flight (fled) the units' place is kept
--   (their centre, their spread plus their sight: roam_members.names_of) and her way dropped,
--   planned again from where she stands once the flight is over (their place booked meanwhile,
--   roam_book: its exposure counted) -- never a way whose leg enters a kept place; units fled
--   from again within a kept place are told once as a [HOLD FAULT] (the same units again:
--   another way taken); with no way left she stands off their sight, told once as a [HOLD FAULT]
--   (no way on, worms she would not survive among the bars), the blocking camp or nest the
--   controller's clearing target -- never the same walk into them again; a place is kept
--   BOUND_TICKS (then the units' camp record, if any, is their
--   danger), and with no way on her way is looked for again once she stands elsewhere, is healed or that
--   bound has passed -- the pool's steps with a clear way go on meanwhile;
-- - turns_back(cid, e, nums): asked at every look, before any other answer to a worm: on that way, in a
--   worm's range, she gives it up when she no longer survives the rest of it from where she stands
--   (worm_toll.survives), or when something bars her there (STOOD_TICKS in place: the way was reckoned as a
--   run) and she is below the health at which one leaves that range (worm_toll.hold); the range is kept as a
--   place, she goes out of it as from any worm, and heals before the next way;
-- - way_point(cid): the waypoint of that way she walks to now, nil in any fight of hers (its rules
--   answer a worm as ever); walking(cid): whether there is one: no flight from a structure ahead
--   on it (combat_unseen.threat), and neither a worm's spit nor a stop in its reach turns her
--   round (combat_loop's look);
-- - resumes(cid, e, rec, group): whether her fight `rec` on that way is won (no unit in `group`)
--   inside a keep-off the way crosses: she walks on, no flight back out of it;
-- - off_way(cid): she answers something else (an attack on the base): her way dropped, planned
--   again from where she then stands -- the stranding and its bound stay, and past the bound the
--   hold is over: what she answers moves her, not the stranding;
-- - stands(cid): whether she is stranded (held or walking): her flights lead towards home
--   (commands/combat_flight.lua's homeward flight);
-- - fled(cid, e, group): a flight of hers from `group` begins (above);
-- - clear(cid): the stranding over (a safe way found, home reached, the home call ended, or a
--   clearing owns her).
-- storage.combat_stranded[cid] = {cid, since, bound (tick), x, y, name (the structure her straight
-- way home enters first, when one does), ways = {points}, fled = {{x, y, radius, until_tick}},
-- none_at = {x, y, tick, health}, told = {[kind] = true}, over = whether the hold ended at its bound (false
-- again with no way on)} -- read by /fac_nests (nests_told.lua) for the controller (`over`: "walking"):
-- the hold on its [WHY] path until she walks, the blocking nest a clearing target (P28).
local u = require("commands.init")
local arms = require("commands.combat_arms")
local flight_way = require("commands.combat_flight")
local gathering = require("commands.nest_gather")
local arrival = require("commands.nest_arrival")
local ground = require("commands.combat_flight_ground")
local numbers = require("commands.combat_numbers")
local roam_members = require("commands.roam_members")
local recall = require("commands.home_recall")
local safe_way = require("commands.safe_way")
local toll = require("commands.worm_toll")
local threat = require("commands.combat_threat")
local walks = require("commands.walk")

local M = {}

-- the hold's bound: the run's no-progress window (five game minutes, the controller's
-- RUN_STALL_TICKS; the clearing waits as long for a busy member, nest_gather.BUSY_BOUND_TICKS) --
-- held longer, the member stalls the work she is for; within it the controller orders the barring
-- nest at its next poll
M.BOUND_TICKS = gathering.BUSY_BOUND_TICKS
M.STOOD_TICKS = 60 -- ticks in place in a worm's range on her way: it is no run any more

local function records()
  storage.combat_stranded = storage.combat_stranded or {}
  return storage.combat_stranded
end

-- Whether a leg of `way` (from `p`) enters a place of `fled` kept now (past its BOUND_TICKS a
-- place is the units' no more: they moved on, or the camp book holds them and their exposure).
local function meets_fled(p, way, fled)
  local from = p
  for _, to in ipairs(way) do
    for _, at in ipairs(fled) do
      if game.tick < (at.until_tick or 0) and ground.leg_enters(from, to, at, at.radius) then
        return true
      end
    end
    from = to
  end
  return false
end

-- The waypoints of her least exposed way from where she stands to `goal`, `goal` last -- off
-- every place of `fled` and one she survives (module header) -- or nil with none, nil and true
-- while the safe way is not looked for yet (safe_way: another's search in this tick).
local function cheapest(cid, e, goal, fled)
  local p = e.position
  local safe, later = safe_way.points(cid, e, p, goal, { purpose = "home", goal = goal })
  if safe and not meets_fled(p, safe, fled) then
    return safe
  elseif later then
    return nil, true
  end
  local _, nums = arms.armed(e)
  local best, least = nil, math.huge
  local function weigh(way, cost)
    local free = cost < least and not meets_fled(p, way, fled)
    if free and toll.survives(e, nums, { p, table.unpack(way) }) then
      best, least = way, cost
    end
  end
  weigh({ goal }, flight_way.exposure(e, goal, p))
  local rec = flight_way.way_enters(e, { p, goal }) or ground.group_at(e, p) or fled[#fled]
  for _, w in ipairs(rec and gathering.detours(e, p, goal, rec) or {}) do
    weigh({ w, goal }, flight_way.exposure(e, w, p) + flight_way.exposure(e, goal, w))
  end
  return best
end

-- One stranding line: what holds her, where, and until when.
local tell

-- A [HOLD FAULT] of the stranding `rec` of kind `kind`, told once.
local function fault(rec, e, kind, text)
  rec.told = rec.told or {}
  if not rec.told[kind] then
    rec.told[kind] = true
    tell(rec.cid, e, "HOLD FAULT", text)
  end
end

tell = function(cid, e, kind, text, why)
  log(
    string.format(
      "[ai-companion] [%s] stranded: #%d at (%.0f,%.0f) %s (%s)",
      kind,
      cid,
      e.position.x,
      e.position.y,
      text,
      why or "no safe way home"
    )
  )
end

-- The places of `rec` past their bound dropped.
local function drop_past(rec)
  local kept = {}
  for _, at in ipairs(rec.fled or {}) do
    if game.tick < (at.until_tick or 0) then
      kept[#kept + 1] = at
    end
  end
  rec.fled = kept
end

-- The place `at` (radius `radius`) kept for BOUND_TICKS, off every way of hers; her way dropped
-- (planned again from where she stands).
local function keep(rec, at, radius)
  drop_past(rec)
  rec.fled[#rec.fled + 1] = { x = at.x, y = at.y, radius = radius, until_tick = game.tick + M.BOUND_TICKS }
  rec.ways = nil
end

-- Her next waypoint on the way `rec.ways` (module header: reached, given up, walked to its end).
local function follow(cid, e, rec)
  local function reached(point)
    return arrival.reached(cid, e, point)
  end
  local at = walks.next_point(rec.ways, reached)
  if reached(at) then
    M.clear(cid) -- (walked to its end: the home test ends her call)
    return nil
  elseif arrival.ended_at(cid, at) then -- (given up: a kept place, the next way at her next look)
    keep(rec, at, u.ARRIVE)
    return nil
  end
  return { walk = at }
end

-- Whether the last search from here that found no way (`none`) still answers: no way is looked for again
-- until she stands elsewhere, is healed or a bound has passed.
local function looked_here(none, e)
  if not none or u.distance(none, e.position) > u.ARRIVE or game.tick >= none.tick + M.BOUND_TICKS then
    return false
  end
  local whole = threat.HEAL_SHARE * e.max_health
  return e.health < whole or (none.health or whole) >= whole
end

function M.move(cid, e, goal, why)
  local rec = records()[cid]
  if not rec then
    local blocker = flight_way.way_enters(e, { e.position, goal })
    local since = recall.since(cid) or game.tick -- (a recall's one bound: from its first tick)
    rec = { cid = cid, since = since, bound = since + M.BOUND_TICKS }
    if blocker then
      rec.x, rec.y, rec.name = blocker.x, blocker.y, blocker.name
    end
    records()[cid] = rec
    tell(cid, e, "WHY", string.format("waits for a safe way home until tick %d", rec.bound), why)
  end
  if game.tick < rec.bound then
    return nil
  end
  if not rec.ways then
    rec.over = false -- (she stands until a way is found)
    if looked_here(rec.none_at, e) then
      return nil -- (no way from here: looked for again once she stands elsewhere or a bound on)
    end
    local later
    rec.ways, later = cheapest(cid, e, goal, rec.fled or {})
    if later then
      return nil
    elseif not rec.ways then
      rec.none_at = { x = e.position.x, y = e.position.y, tick = game.tick, health = e.health }
      fault(rec, e, "none", "no way on: every way home meets units she fled or worms that would kill her")
      return nil
    end
    rec.over = true
    if not rec.walked then
      rec.walked = true
      tell(cid, e, "WHY", "past its bound: the least exposed way home taken, armed", why)
    end
  end
  return follow(cid, e, rec)
end

-- Whether her recall is past its one bound (home_recall.since): her way home is then this
-- module's least exposed one, its flights' places kept, whatever safe way there is.
function M.overdue(cid)
  local since = recall.since(cid)
  return since ~= nil and game.tick >= since + M.BOUND_TICKS
end

-- The first waypoint of her least exposed way home, nil with no such way planned.
local function waypoint(cid)
  local rec = storage.combat_stranded and storage.combat_stranded[cid]
  return rec and rec.ways and rec.ways[1]
end

function M.way_point(cid)
  local fight = storage.combat_loop and storage.combat_loop[cid]
  local on_way = not fight or fight.state == "defend" -- (the walk home is the errand's)
  return on_way and waypoint(cid) or nil
end

-- The worm of `worms` whose place is `at` as a place to keep: its range.
local function range_at(worms, at)
  for _, worm in ipairs(worms) do
    if worm.position == at then
      return numbers.reach(worm.name)
    end
  end
  return 0
end

function M.turns_back(cid, e, nums)
  local rec, worms = records()[cid], M.way_point(cid) and toll.booked(e)
  if not worms then
    if rec then
      rec.stood = nil -- (in a fight she stands for other reasons)
    end
    return
  end
  local at, leaves_at = toll.hold(e, nums, worms)
  if not at then
    rec.stood = nil
    return
  end
  rec.stood = rec.stood or {}
  walks.moved_since(rec.stood, e.position, u.ARRIVE)
  local barred = game.tick - rec.stood.since >= M.STOOD_TICKS and e.health < leaves_at
  if not barred and toll.survives(e, nums, { e.position, table.unpack(rec.ways) }) then
    return
  end
  rec.stood = nil
  keep(rec, at, range_at(worms, at))
  local why = string.format("the worm at (%.0f,%.0f) on her way home", at.x, at.y)
  local text = barred and "stands barred in a worm's range" or "would not survive the rest of her way"
  tell(cid, e, "WHY", string.format("turns back at %.0f health: %s", e.health, text), why)
end

function M.walking(cid)
  return M.way_point(cid) ~= nil
end

function M.resumes(cid, e, rec, group)
  local won = rec ~= nil and rec.state == "engage" and #group.units == 0
  return won and waypoint(cid) ~= nil and flight_way.nest_danger(e, e.position) ~= nil
end

function M.off_way(cid)
  local rec = storage.combat_stranded and storage.combat_stranded[cid]
  if rec then
    rec.ways = nil
    rec.over = game.tick >= rec.bound
  end
end

function M.stands(cid)
  return storage.combat_stranded ~= nil and storage.combat_stranded[cid] ~= nil
end

function M.fled(cid, e, group)
  local rec = records()[cid]
  if not (rec and rec.ways and group.x and group.units and #group.units > 0) then
    return
  end
  drop_past(rec)
  for _, at in ipairs(rec.fled) do
    if u.distance(at, group) <= at.radius then
      fault(rec, e, "again", "fled again from the same units on her way home: another way taken")
    end
  end
  local _, sight = roam_members.names_of(group)
  keep(rec, group, (group.spread or 0) + sight)
end

function M.clear(cid)
  if storage.combat_stranded then
    storage.combat_stranded[cid] = nil
  end
end

return M

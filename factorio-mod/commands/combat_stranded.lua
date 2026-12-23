-- A member stranded out of the base (factorio-ai docs/combat.md 3.6; P28: the helpers come home
-- to guard the base; B2: every hold is bounded, past its bound a fault).
--
-- Why: called home (combat_defend's home goal) with every way home crossing a seen nest's reach,
-- she stood where she was with no bound -- a member lost to the work and left for the next attack
-- to find. A stranding is a hold: it is told once, bounded by the clearing's wait for a safe
-- member (nest_gather.BUSY_BOUND_TICKS: the run's no-progress window), and past its bound she
-- takes the way home least exposed to the danger, running and armed (her combat loop still reads
-- every look: units met on it are its rules'). That walk is the hold's own bounded answer, not a
-- fault: the hold ends with it (the controller's stranded.py reads "walking" and clears it).
-- What:
-- - move(cid, e, goal, why): her move home while no safe way exists (`why`: the way's refusal) --
--   nil while the hold runs (told once: "[WHY] stranded: ..."), past its bound {walk = point} along
--   the least exposed way (cheapest: straight, or round the danger it enters by up to
--   nest_gather.DETOUR_STEPS widths of her watch either side; combat_flight.exposure summed over
--   the legs), told once ("[WHY] stranded: ... past its bound: ...": the hold over, she walks);
--   A way met by units she flees from is no way on: at the flight (fled) the units' place is kept
--   (their centre, their spread plus their sight: roam_book.names_of) and her way dropped,
--   planned again from where she stands once the flight is over (their place booked meanwhile,
--   roam_book: its exposure counted) -- never a way whose leg enters a kept place; units fled
--   from again within a kept place are told once as a [HOLD FAULT] (the same units again:
--   another way taken); with no way left she stands off their sight, told once as a [HOLD FAULT]
--   (no way on), the blocking camp or nest the controller's clearing target -- never the same walk
--   into them again;
-- - walking(cid): whether she walks that way now (no flight from a structure ahead on it);
-- - fled(cid, e, group): a flight of hers from `group` begins (above);
-- - clear(cid): the stranding over (a safe way found, home reached, the home call ended, or a
--   clearing owns her).
-- storage.combat_stranded[cid] = {cid, since, bound (tick), x, y, name (the structure her straight
-- way home enters first, when one does), ways = {points}, fled = {points}, told = {[kind] = true}}
-- -- read by /fac_nests (nest_book.lua) for the controller ("walking" once her ways are taken):
-- the hold on its [WHY] path until she walks, the blocking nest a clearing target (P28).
local u = require("commands.init")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local gathering = require("commands.nest_gather")
local ground = require("commands.combat_flight_ground")
local roam_book = require("commands.roam_book")

local M = {}

-- the hold's bound: the run's no-progress window (five game minutes, the controller's
-- RUN_STALL_TICKS; the clearing waits as long for a busy member, nest_gather.BUSY_BOUND_TICKS) --
-- held longer, the member stalls the work she is for; within it the controller orders the barring
-- nest at its next poll
M.BOUND_TICKS = gathering.BUSY_BOUND_TICKS

local function records()
  storage.combat_stranded = storage.combat_stranded or {}
  return storage.combat_stranded
end

-- Whether a leg of `way` (from `p`) enters a place of `fled`.
local function meets_fled(p, way, fled)
  local from = p
  for _, to in ipairs(way) do
    for _, at in ipairs(fled) do
      if ground.leg_enters(from, to, at, at.radius) then
        return true
      end
    end
    from = to
  end
  return false
end

-- The waypoints of her least exposed way from where she stands to `goal`, `goal` last -- off
-- every place of `fled` (module header) -- or nil with none.
local function cheapest(e, goal, fled)
  local p = e.position
  local best, least = nil, math.huge
  local function weigh(way, cost)
    if cost < least and not meets_fled(p, way, fled) then
      best, least = way, cost
    end
  end
  weigh({ goal }, flight_way.exposure(e, goal, p))
  local length = u.distance(p, goal)
  local rec = flight_way.way_enters(e, { p, goal }) or (#fled > 0 and fled[#fled])
  if not rec or length == 0 then
    return best
  end
  local nx, ny = -(goal.y - p.y) / length, (goal.x - p.x) / length
  for k = 1, gathering.DETOUR_STEPS do
    for _, side in ipairs({ 1, -1 }) do
      local off = side * k * threat.WATCH
      local w = { x = rec.x + nx * off, y = rec.y + ny * off }
      weigh({ w, goal }, flight_way.exposure(e, w, p) + flight_way.exposure(e, goal, w))
    end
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
    tell(rec.cid, e, "HOLD FAULT", text, "units she fled from on her way home")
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

function M.move(cid, e, goal, why)
  local rec = records()[cid]
  if not rec then
    local blocker = flight_way.way_enters(e, { e.position, goal })
    rec = { cid = cid, since = game.tick, bound = game.tick + M.BOUND_TICKS }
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
    if rec.none_at and u.distance(rec.none_at, e.position) <= u.ARRIVE then
      return nil -- (no way from here: looked for again once she stands elsewhere)
    end
    rec.ways = cheapest(e, goal, rec.fled or {})
    if not rec.ways then
      rec.none_at = { x = e.position.x, y = e.position.y }
      fault(rec, e, "none", "no way on: every way home meets units she fled from; she stands off their sight")
      return nil
    end
    if not rec.walked then
      rec.walked = true
      tell(cid, e, "WHY", "past its bound: the least exposed way home taken, armed", why)
    end
  end
  while #rec.ways > 1 and u.distance(e.position, rec.ways[1]) <= u.ARRIVE do
    table.remove(rec.ways, 1)
  end
  return { walk = rec.ways[1] }
end

-- Whether she walks her least exposed way home now (past the bound): a structure's keep-off on
-- it is crossed on purpose -- no flight from it (combat_unseen.threat); units met stay her loop's.
function M.walking(cid)
  local rec = storage.combat_stranded and storage.combat_stranded[cid]
  return rec ~= nil and rec.ways ~= nil
end

function M.fled(cid, e, group)
  local rec = records()[cid]
  if not (rec and rec.ways and group.x and group.units and #group.units > 0) then
    return
  end
  rec.fled = rec.fled or {}
  for _, at in ipairs(rec.fled) do
    if u.distance(at, group) <= at.radius then
      fault(rec, e, "again", "fled again from the same units on her way home: another way taken")
    end
  end
  local _, sight = roam_book.names_of(group)
  rec.fled[#rec.fled + 1] = { x = group.x, y = group.y, radius = (group.spread or 0) + sight }
  rec.ways = nil
end

function M.clear(cid)
  if storage.combat_stranded then
    storage.combat_stranded[cid] = nil
  end
end

return M

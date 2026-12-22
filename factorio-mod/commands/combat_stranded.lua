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
-- - walking(cid): whether she walks that way now (no flight from a structure ahead on it);
-- - clear(cid): the stranding over (a safe way found, home reached, the home call ended, or a
--   clearing owns her).
-- storage.combat_stranded[cid] = {cid, since, bound (tick), x, y, name (the structure her straight
-- way home enters first, when one does), ways = {points}} -- read by /fac_nests (nest_book.lua) for
-- the controller ("walking" once her ways are taken): the hold on its [WHY] path until she walks,
-- the blocking nest a clearing target (P28).
local u = require("commands.init")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local gathering = require("commands.nest_gather")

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

-- The waypoints of her least exposed way from where she stands to `goal`, `goal` last.
local function cheapest(e, goal)
  local p = e.position
  local best, least = { goal }, flight_way.exposure(e, goal, p)
  local rec = flight_way.way_enters(e, { p, goal })
  local length = u.distance(p, goal)
  if not rec or length == 0 then
    return best
  end
  local nx, ny = -(goal.y - p.y) / length, (goal.x - p.x) / length
  for k = 1, gathering.DETOUR_STEPS do
    for _, side in ipairs({ 1, -1 }) do
      local off = side * k * threat.WATCH
      local w = { x = rec.x + nx * off, y = rec.y + ny * off }
      local cost = flight_way.exposure(e, w, p) + flight_way.exposure(e, goal, w)
      if cost < least then
        best, least = { w, goal }, cost
      end
    end
  end
  return best
end

-- One stranding line: what holds her, where, and until when.
local function tell(cid, e, kind, text, why)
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
    rec.ways = cheapest(e, goal)
    tell(cid, e, "WHY", "past its bound: the least exposed way home taken, armed", why)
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

function M.clear(cid)
  if storage.combat_stranded then
    storage.combat_stranded[cid] = nil
  end
end

return M

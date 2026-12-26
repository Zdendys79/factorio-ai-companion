-- Whether the companions are safe to take a clearing's order now (factorio-ai docs/combat.md 3.5; P28) -- for
-- commands/nest_order.lua, by commands/nest_gather.lua, which re-exports it.
--
-- Why: an order takes every member from what she does; from a fight, a flight or her packs' way into a lab it
-- would cost what it is given for.
-- What:
-- - unsafe(group, target) -- why a member is not safe to take an order now ("busy: #cid flees" -- units or
--   a wave, not a structure (combat_threat.FLIGHT_FROM) nor the target's own units -- or fights, "busy:
--   #cid has N units in her watch" beyond the target's own), or her research packs go into a lab first
--   ("busy: #cid fills a lab": her lab fill her active step, within its walk's bound -- a clearing never
--   holds the base's research), or nil: it waits;
-- - busy(group, target) -- unsafe bounded: "busy" for BUSY_BOUND_TICKS, past it "unsafe: ..." with a [HOLD
--   FAULT] line once.
local u = require("commands.init")
local threat = require("commands.combat_threat")
local bounded_hold = require("commands.bounded_hold")

local M = {}

-- the longest a clearing order waits for its members to be safe ("busy") before each refusal is
-- a failed order ("unsafe"): five game minutes, the run's no-progress window
M.BUSY_BOUND_TICKS = 18000

-- The states of her combat loop an order never takes her out of (commands/combat_loop.lua).
local FIGHTING = { flee = true, engage = true }

-- Whether her loop's record `rec` holds her in a fight the order waits for: a flight or an
-- engagement -- but a step aside off a structure (combat_threat.FLIGHT_FROM: the order's ways
-- keep off them) or a flight from the target's own units (the group she fled from stood within `own` of
-- the target: the units the order's judge counts -- a camp on the base is fled from at every step
-- near it, and its clearing never waits for that).
local function fights(rec, target, own)
  if not (rec and FIGHTING[rec.state]) then
    return false
  end
  local flight = rec.state == "flee" and rec.flight
  if flight and threat.FLIGHT_FROM[flight.why] == "structure" then
    return false
  end
  local from = flight and flight.threat
  return not (from and u.distance(from, target) <= own)
end

-- The units in member `m`'s watch beyond `own` of the target (the target's own: the judge's).
local function outside_units(m, target, own)
  local count = 0
  local near = { position = m.e.position, radius = threat.WATCH, type = "unit", force = "enemy" }
  for _, unit in pairs(m.e.surface.find_entities_filtered(near)) do
    if u.distance(unit.position, target) > own then
      count = count + 1
    end
  end
  return count
end

-- Whether the step at the cursor of `task` puts something into a lab.
local function into_lab(task)
  local step = task.steps and task.steps[task.cursor]
  local prototype = step and step.type == "insert" and prototypes.entity[step.entity]
  return prototype and prototype.type == "lab"
end

-- Whether member `cid` is filling a lab now: an insert of research packs into one is her active step, not
-- held by a fight, within its walk's own bound (its approach deadline; an insert acts at once) -- the packs
-- go in before she leaves on a clearing; a fill not running now holds no clearing.
local function fills_lab(cid)
  local step = storage.active_step and storage.active_step[cid]
  if not step or (storage.held_step and storage.held_step[cid] == step.task_id) then
    return false
  end
  local task = storage.tasks and storage.tasks[step.task_id]
  return task ~= nil and task.status == "active" and into_lab(task)
    and not (step.state == "walking" and game.tick > step.approach_deadline + u.walk_grace(cid))
end

function M.unsafe(group, target)
  local own = math.max(threat.WATCH, target.radius or 0)
  for _, m in ipairs(group) do
    if fills_lab(m.cid) then
      return string.format("busy: #%d fills a lab with her research packs first", m.cid)
    end
    local rec = storage.combat_loop and storage.combat_loop[m.cid]
    if fights(rec, target, own) then
      return string.format("busy: #%d %s", m.cid, rec.state == "flee" and "flees" or "fights")
    end
    local count = outside_units(m, target, own)
    if count > 0 then
      return string.format("busy: #%d has %d units in her watch", m.cid, count)
    end
  end
  return nil
end

-- Why the group is not safe to take an order of `target` now (unsafe), bounded: refused "busy"
-- since its first refusal for that target (storage.clear_busy, keyed by the target: a camp's id,
-- a nest's place) for BUSY_BOUND_TICKS, past it "unsafe: ..." -- a failed order the controller
-- counts and Python books, so no row of the watch -- with a [HOLD FAULT] line once; a target's
-- entry drops once every member is safe for it, and any entry past four bounds.
function M.busy(group, target)
  local why = M.unsafe(group, target)
  storage.clear_busy = storage.clear_busy or {}
  local books = storage.clear_busy
  for k, entry in pairs(books) do
    if game.tick - entry.since > 4 * M.BUSY_BOUND_TICKS then
      books[k] = nil
    end
  end
  local key = target.id and ("camp#" .. target.id) or string.format("%.0f,%.0f", target.x, target.y)
  if not why then
    books[key] = nil
    return nil
  end
  books[key] = books[key] or { since = game.tick, told = false }
  local book = books[key]
  local held = game.tick - book.since
  if held < M.BUSY_BOUND_TICKS then
    return why
  end
  bounded_hold.fault_once(book, "clearing", why .. " held the order", held, M.BUSY_BOUND_TICKS,
    "each refusal is a failed order now")
  return string.format("unsafe: %s past its bound (%d ticks)", why, held)
end

return M

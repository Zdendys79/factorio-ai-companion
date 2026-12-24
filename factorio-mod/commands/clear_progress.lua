-- The progress of a clearing order's fight (factorio-ai docs/combat.md 3.5; P28: a begun destruction
-- is finished -- a fight that kills goes on, one that kills nothing is a stalemate; B2: no bound is
-- renewed by anything but real progress at a rate that wins) -- for commands/nest_clear.lua.
--
-- Why: an order holds both members away from the base; its deadline moves on only while its steps
-- come at the pace the judge counted (with its slack), so a fight that heals, retreats or acts
-- without winning ends; the controller resets its wait between orders only for an order that
-- killed; a count of what stands in a place would take a unit that ran out of it, or a stale
-- booked count, for a kill.
-- What:
-- - camp(order): a camp's fight read now -- the units standing in its danger at the fight's first
--   look tracked by their unit numbers (a unit passing through later is none of the camp's), each
--   with where it was last seen; a tracked one no longer valid whose last place lay in the fight's
--   area (the camp's danger plus her watch: where she fights it) a kill, one that died elsewhere
--   none: the units alive of them and the kills;
-- - renewed(order, left, killed): whether the fight made a step since the last look -- a kill, or
--   a technique's act up to the acts its plan counts (order.acts: nest_worm_fight) -- the deadline
--   then at least each step left's share of the order's span (order.span: ENGAGE_SLACK x the
--   judge's seconds) from now, the step under way counted; order.left, order.killed and order.done
--   set to the look's;
-- - rests(order, heals): the time a member of it heals (`heals`) is no time of the fight, whose attack waits
--   for her: the order's deadline and its fight's start move on by it (away bounds it: nothing falls then);
-- - away(order, members): one member at a time is enough for the base's upkeep and research --
--   an order holding every companion (`members`: its bodies) past one no-progress window
--   (nest_gather.BUSY_BOUND_TICKS) from its start (order.started) holds them: a [HOLD FAULT] once
--   (order.told; Python books the order itself as a hold, so no row of the watch); a window of
--   it in which nothing fell -- no structure, no unit (on_died), no act of its technique -- ends
--   the order as a stalemate (its why returned, "stalemate: ...": booked for the next judge,
--   nest_safety.note_stalemate, which asks for more rounds, other arms or research) -- a camp's,
--   or one whose fight had not begun, books nothing: its plain why, a cause with nothing to
--   remedy (the controller sets the target aside); never the same order again (B2: only real
--   progress keeps a hold);
-- - too_strong(order, cid, why): the lure asks each member to flee the nest's units to the backline
--   (nest_fight), and the units that follow her fall to its turrets: every member fled them as
--   "outnumbered" and `cid` does so again with nothing fallen since -- they do not follow, and the
--   group alone does not win them: the order's end, without waiting for its deadline (booked as a
--   stalemate where `away` books one, as one no more rounds win: refused until the arms, their
--   research or the technique change); its why ("stalemate: too strong: ..."; the plain words with
--   nothing booked), or nil (order.flights: {fallen, by});
-- - on_died(ev): a unit the players' force killed near a member of an open order counted
--   (order.unit_kills; events.lua's died hooks);
-- - base_hit(order): an attack on the base proper (a building of ours that is no turret, wall,
--   gate or chest within her watch of its first hit: arms_ready.at_base -- her backline's turrets are no
--   base) hit after the order began: the order ends at once, its members called home (P28: the
--   defence of the base first, always); its why, or nil -- but the order's own fight is the defence: for
--   a camp's order only the hits of a real wave count (attack_book.raided), for a nest's none whose attack
--   began in the danger of one of its structures (combat_numbers.danger).
local u = require("commands.init")
local roam_book = require("commands.roam_book")
local threat = require("commands.combat_threat")
local gathering = require("commands.nest_gather")
local bounded_hold = require("commands.bounded_hold")
local attack_book = require("commands.attack_book")
local arms_ready = require("commands.arms_ready")
local numbers = require("commands.combat_numbers")
local safety = require("commands.nest_safety")

local M = {}

M.OUTNUMBERED = "fled: outnumbered" -- (the loop's word for a flight from units she does not win)

function M.camp(order)
  if not order.tracked then
    order.tracked = {}
    for _, unit in ipairs(roam_book.units(game.surfaces[order.si], order.camp)) do
      if unit.unit_number then
        order.tracked[unit.unit_number] = { unit = unit, at = unit.position }
      end
    end
  end
  local area = order.camp.radius + threat.WATCH
  local alive, killed = 0, 0
  for _, rec in pairs(order.tracked) do
    if rec.unit.valid then
      alive, rec.at = alive + 1, rec.unit.position
    elseif u.distance(rec.at, order.camp) <= area then
      killed = killed + 1
    end
  end
  return alive, killed
end

function M.renewed(order, left, killed)
  local planned = order.technique and order.technique.acts or 0 -- (a camp, a nest with no worm: none)
  local done = killed + math.min(order.acts or 0, planned)
  local steps = left + killed + planned
  local moved = done > (order.done or 0)
  order.left, order.killed, order.done = left, killed, done
  if moved then
    local share = math.ceil(order.span * (steps - done + 1) / steps)
    order.deadline = math.max(order.deadline, game.tick + share)
  end
  return moved
end

function M.rests(order, heals)
  if heals and order.rested then
    local passed = game.tick - order.rested
    order.deadline, order.fought = order.deadline + passed, order.fought + passed
  end
  order.rested = heals and game.tick or nil
end

-- What fell for `order` so far: its structures, its technique's acts, the units its members killed.
local function fallen(order)
  return (order.done or 0) + (order.unit_kills or 0)
end

function M.away(order, members)
  for cid, c in pairs(storage.companions or {}) do
    if c.entity and c.entity.valid and not order.members[cid] then
      return nil
    end
  end
  local mark = order.away_mark or { tick = order.started, fallen = 0 }
  order.away_mark = mark
  local held = game.tick - mark.tick
  if held <= gathering.BUSY_BOUND_TICKS then
    return nil
  end
  local text =
    string.format("every companion (%d) away on the order at (%.0f,%.0f)", #members, order.x, order.y)
  if fallen(order) <= mark.fallen then
    -- (a fight booked for its next judge is a stalemate; a camp's, or one not begun, books
    -- nothing to change: an end with nothing to remedy -- set aside, never the same order again)
    local booked = safety.note_stalemate(order, order.left)
    local head = booked and "stalemate: " or ""
    return string.format("%s%s for %d ticks and nothing fell meanwhile", head, text, held)
  end
  bounded_hold.fault_once(order, "clearing", text, game.tick - order.started, gathering.BUSY_BOUND_TICKS,
    "the base's research and upkeep held")
  order.away_mark = { tick = game.tick, fallen = fallen(order) }
  return nil
end

function M.too_strong(order, cid, why)
  if order.phase ~= "fight" or why ~= M.OUTNUMBERED then
    return nil
  end
  local fell, flights = fallen(order), order.flights
  if not flights or flights.fallen ~= fell then
    flights = { fallen = fell, by = {} }
    order.flights = flights
  end
  local again = flights.by[cid]
  flights.by[cid] = true
  for member in pairs(order.members) do
    if not flights.by[member] then
      return nil
    end
  end
  if not again then
    return nil
  end
  local head = safety.note_stalemate(order, order.left, true) and "stalemate: " or "" -- (as M.away's)
  return string.format("%stoo strong: every companion fled the units at (%.0f,%.0f) outnumbered, "
    .. "#%d again with nothing fallen since", head, order.x, order.y, cid)
end

-- Whether point `p` lies within her watch of a member of `order`.
local function near_member(order, p)
  for cid in pairs(order.members) do
    local c = storage.companions and storage.companions[cid]
    if c and c.entity and c.entity.valid and u.distance(c.entity.position, p) <= threat.WATCH then
      return true
    end
  end
  return false
end

function M.on_died(ev)
  local e = ev.entity
  if not (e and e.valid and e.type == "unit" and ev.force and ev.force.name == "player") then
    return
  end
  local seen = {}
  for _, order in pairs(storage.nest_clear or {}) do
    if not seen[order] and near_member(order, e.position) then
      order.unit_kills = (order.unit_kills or 0) + 1
    end
    seen[order] = true
  end
end

-- The last tick the attack `rec`, begun at the place `first`, was no part of the order's own fight
-- (base_hit), or nil.
local function foreign_hit(order, rec, first)
  if order.camp then
    return attack_book.raided(rec)
  end
  for _, part in ipairs(order.parts or {}) do
    if u.distance(first, part) <= numbers.danger(part.name) then
      return nil
    end
  end
  return rec.last
end

function M.base_hit(order)
  local surface = game.surfaces[order.si]
  local hit = surface and attack_book.hot(order.si, function(rec)
    local first = { surface = surface, position = { x = rec.hx, y = rec.hy } }
    local tick = foreign_hit(order, rec, first.position)
    return tick ~= nil and tick > order.started and game.tick - tick <= attack_book.HOT_TICKS
      and arms_ready.at_base(first)
  end)
  local text = "the base is attacked at (%.0f,%.0f): its defence first (P28)"
  return hit and string.format(text, hit.hx, hit.hy) or nil
end

return M

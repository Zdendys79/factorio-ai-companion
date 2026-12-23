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
-- - away(order, members): one member at a time is enough for the base's upkeep and research --
--   an order holding every companion (`members`: its bodies) past one no-progress window
--   (nest_gather.BUSY_BOUND_TICKS) from its start (order.started) holds them: a [HOLD FAULT] once
--   (order.told; Python books the order itself as a hold, so no row of the watch).
local u = require("commands.init")
local roam_book = require("commands.roam_book")
local threat = require("commands.combat_threat")
local gathering = require("commands.nest_gather")
local bounded_hold = require("commands.bounded_hold")

local M = {}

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

function M.away(order, members)
  local held = game.tick - order.started
  if order.told or held <= gathering.BUSY_BOUND_TICKS then
    return
  end
  for cid, c in pairs(storage.companions or {}) do
    if c.entity and c.entity.valid and not order.members[cid] then
      return
    end
  end
  local text = "every companion (%d) away on the order at (%.0f,%.0f)"
  bounded_hold.fault_once(order, "clearing", string.format(text, #members, order.x, order.y), held,
    gathering.BUSY_BOUND_TICKS, "the base's research and upkeep held")
end

return M

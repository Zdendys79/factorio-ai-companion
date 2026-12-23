-- A task's walk planned off the seen nests' keep-off and the camps' sight together (factorio-ai
-- docs/combat.md 3.7; P28: a route into a danger on the walk walked round; B2: a cause that comes
-- back is no reason to try the same again).
--
-- Why: the game's pathfinder knows no enemy; her flight looks along her walk and flees a structure
-- whose keep-off the way ahead enters. A walk planned by the pathfinder alone made her flee, rest
-- and walk the same way into the same flight, again and again. The walk is planned by the very test
-- the flight looks ahead by (combat_flight.nest_on_leg: the one keep-off,
-- combat_threat.structure_reach), so a walk planned clear never makes her flee, and a resumed step
-- is planned anew from where her flight left her. A way round a nest that walks into a camp's
-- sight, or a way round a camp that walks into a nest's keep-off, is no way round.
-- What:
-- - plan(e, pos, via): the waypoints of her way from where she stands to `pos` by `via` (a camp's
--   way round, camp_hold.round, or nil) -- `via` kept, and on each leg that enters a structure's
--   keep-off one waypoint off that structure from which both legs are clear of every keep-off and
--   of every camp's sight but the one she stands in sight of (nest_gather.detour_off) -- or nil
--   and why, in the words of a step a fight held (Python's build_queue_retry.FIGHT_HELD: no
--   strike, a burner held off by the upkeep, freed when the nest named last dies: ground_freed);
-- - routed(points, q): the walk `q` led by those waypoints (then_walk: walk_end.arrive hands over);
-- - length(from, points, pos): the planned walk's length (its deadline: u.approach_deadline).
local u = require("commands.init")
local flight_way = require("commands.combat_flight")
local gathering = require("commands.nest_gather")
local roam_book = require("commands.roam_book")
local camp_hold = require("commands.camp_hold")

local M = {}

-- Whether the leg `from` -> `to` enters no structure's keep-off nor any camp's sight but
-- `seen_by`'s.
local function clear(e, seen_by)
  local si = e.surface.index
  return function(from, to)
    return flight_way.nest_on_leg(e, from, to) == nil
      and roam_book.in_sight_along(si, camp_hold.way_of(from, to), 0, seen_by) == nil
  end
end

-- The refusal of a walk to `pos` from `from` that the structure `rec` bars.
local function refusal(pos, from, rec)
  return string.format(
    "a fight holds the step: its place (%.0f,%.0f): every way there from (%.0f,%.0f) enters the "
      .. "keep-off of the seen %s at (%.0f,%.0f), with no way round it",
    pos.x, pos.y, from.x, from.y, rec.name, rec.x, rec.y
  )
end

function M.plan(e, pos, via)
  local here = { x = e.position.x, y = e.position.y }
  local seen_by = roam_book.in_sight_along(e.surface.index, camp_hold.way_of(here), 0)
  local points = via and { here, via, pos } or { here, pos }
  local out = {}
  for i = 2, #points do
    local a, b = points[i - 1], points[i]
    local rec = flight_way.nest_on_leg(e, a, b)
    if rec then
      local w = gathering.detour_off(e, a, b, rec, clear(e, seen_by))
      if not w then
        return nil, refusal(pos, a, rec)
      end
      out[#out + 1] = w
    end
    if i < #points then
      out[#out + 1] = { x = b.x, y = b.y }
    end
  end
  return out
end

function M.routed(points, q)
  for i = #points, 1, -1 do
    q = { target = { x = points[i].x, y = points[i].y }, then_walk = q }
  end
  return q
end

function M.length(from, points, pos)
  local total, prev = 0, from
  for _, w in ipairs(points) do
    total, prev = total + u.distance(prev, w), w
  end
  return total + u.distance(prev, pos)
end

return M

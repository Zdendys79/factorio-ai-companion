-- Her walk to a place -- a task's step, a fetch, a gather, a lay, the clearing's chest, the
-- controller's move -- planned off the seen nests' keep-off and the camps' sight together (factorio-ai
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
--   of every booked group's sight but one a leg leads her out of (combat_flight.way_enters,
--   nest_gather.detour_off) -- or nil
--   and why, in the words of a step a fight held (Python's build_queue_retry.FIGHT_HELD: no
--   strike, a burner held off by the upkeep, freed when the nest named last dies: ground_freed);
-- - clear_way(e, pos) -> ways, goal, moved | nil, why: plan's waypoints of a walk that no hold
--   guards (the controller's: move.lua) to `goal`: `pos`, or -- when it lies in a seen structure's
--   keep-off, where her flight flees whatever stands there (combat_unseen.threat), base ground too
--   -- the nearest point off it on the line from the structure (`moved`: why); its way led round
--   the sight of a booked group it enters (camp_hold.beside; but the groups she stands in sight of:
--   her way out of them) -- or nil and why: a walk into a seen danger ends in her flight, and the
--   same walk given again walks her into it again;
-- - routed(points, q): the walk `q` led by those waypoints (then_walk: walk_end.arrive hands over),
--   each leg as much the controller's own and as quickly given up as `q` itself (walk.lua's
--   `controller`, `giveup_enabled`);
-- - length(from, points, pos): the planned walk's length (its deadline: u.approach_deadline).
local u = require("commands.init")
local threat = require("commands.combat_threat")
local ground = require("commands.combat_flight_ground")
local flight_way = require("commands.combat_flight")
local gathering = require("commands.nest_gather")
local roam_book = require("commands.roam_book")
local camp_hold = require("commands.camp_hold")

local M = {}

-- keep-offs of seen structures side by side a goal is moved off in turn before none is found
local GOAL_TRIES = 4

-- The test of a booked group whether she stands in its sight at `here` (each one of them her way
-- out passes), for roam_book.in_sight_along's `except`.
local function stood_in(si, here)
  local seen, way = {}, roam_book.way({ here })
  local function known(rec)
    return seen[rec] == true
  end
  local rec = roam_book.in_sight_along(si, way, 0, known)
  while rec do
    seen[rec] = true
    rec = roam_book.in_sight_along(si, way, 0, known)
  end
  return known
end

-- Whether a leg of her body `e` enters no structure's keep-off nor any booked group's sight
-- (one it leads her out of aside: way_enters).
local function clear(e)
  return function(from, to)
    return flight_way.way_enters(e, { from, to }) == nil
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
  local points = via and { here, via, pos } or { here, pos }
  local out = {}
  for i = 2, #points do
    local a, b = points[i - 1], points[i]
    local rec = flight_way.nest_on_leg(e, a, b)
    if rec then
      local w = gathering.detour_off(e, a, b, rec, clear(e))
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

-- `pos`, or the nearest point off the keep-off of the seen structure that holds it, on the line from
-- the structure through it (off each in turn), and why it moved; nil and why when no point is off
-- them all.
local function goal_off(e, pos)
  local moved
  for _ = 1, GOAL_TRIES do
    local rec = ground.nest_at(e, pos)
    if not rec then
      return pos, moved
    end
    moved = string.format("(%.0f,%.0f) lies in the keep-off of the seen %s at (%.0f,%.0f)", pos.x, pos.y,
      rec.name, rec.x, rec.y)
    local from = u.distance(rec, pos) > 0 and pos or e.position
    pos = u.toward(rec, from, threat.structure_reach(rec.name, e) + u.ARRIVE)
  end
  return nil, "its place " .. moved .. ", with no ground off every keep-off near it"
end

function M.clear_way(e, pos)
  local goal, moved = goal_off(e, pos)
  if not goal then
    return nil, moved
  end
  pos = goal
  local si, here = e.surface.index, e.position
  local stands_in = stood_in(si, here)
  local group = roam_book.in_sight_along(si, roam_book.way({ here, pos }), 0, stands_in)
  local via, why
  if group then
    via, why = camp_hold.beside(e, pos, 0, group, stands_in)
    if not via then
      local at = roam_book.centre(group)
      return nil, string.format("its place (%.0f,%.0f): her way there from (%.0f,%.0f) enters the "
        .. "sight of the units at (%.0f,%.0f): %s", pos.x, pos.y, here.x, here.y, at.x, at.y, why)
    end
  end
  local ways, refused = M.plan(e, pos, via)
  if not ways then
    return nil, refused
  end
  return ways, pos, moved
end

function M.routed(points, q)
  for i = #points, 1, -1 do
    q = {
      target = { x = points[i].x, y = points[i].y },
      then_walk = q,
      controller = q.controller,
      giveup_enabled = q.giveup_enabled,
    }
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

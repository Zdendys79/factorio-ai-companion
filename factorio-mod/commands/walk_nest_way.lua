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
--   of every booked group's sight but one a leg leads her out of (nest_gather.round_nests, the
--   test a camp's way round is chosen by too: camp_hold.beside) -- or nil
--   and why, in words and as the cause's record (step_cause.lua: a danger on the way, freed when the
--   nest it names dies -- the one whose keep-off holds `pos` before any on the way: no way leads there
--   while it stands);
-- - clear_way(e, pos) -> ways, goal, moved | nil, why: plan's waypoints of a walk that no hold
--   guards (the controller's: move.lua) to `goal`: `pos`, or -- when it lies in a seen structure's
--   keep-off, where her flight flees whatever stands there (combat_unseen.threat), base ground too
--   -- the nearest point off it on the line from the structure (`moved`: why); its way led round
--   the sight of a booked group it enters (combat_flight_ground.group_on_way, camp_hold.beside) --
--   or nil and why: a walk into a seen danger ends in her flight, and the
--   same walk given again walks her into it again;
-- - routed(points, q): the walk `q` led by those waypoints (then_walk: walk_end.arrive hands over),
--   each leg as much the controller's own and as quickly given up as `q` itself (walk.lua's
--   `controller`, `giveup_enabled`).
local u = require("commands.init")
local threat = require("commands.combat_threat")
local ground = require("commands.combat_flight_ground")
local gathering = require("commands.nest_gather")
local roam_book = require("commands.roam_book")
local camp_hold = require("commands.camp_hold")
local step_cause = require("commands.step_cause")

local M = {}

-- keep-offs of seen structures side by side a goal is moved off in turn before none is found
local GOAL_TRIES = 4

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
  local ways, rec, from = gathering.round_nests(e, via and { here, via, pos } or { here, pos })
  if not ways then
    rec = ground.nest_at(e, pos) or rec
    return nil, refusal(pos, from, rec),
      step_cause.danger(step_cause.ON_WAY, pos, step_cause.source(rec, step_cause.NEST))
  end
  ways[#ways] = nil -- (the goal: the walk's own end)
  return ways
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
  local group = ground.group_on_way(si, roam_book.way({ here, pos }))
  local via, why
  if group then
    via, why = camp_hold.beside(e, pos, 0, group)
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

return M

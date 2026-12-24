-- Following the pathfinder's route (control.lua's walking queues): which waypoint of
-- q.path she heads for (a shifted start walked onto, a tight waypoint reached only close
-- by), her direction toward it, and what blocks her near a point (blockers).
local u = require("commands.init")
local walk_clearing = require("commands.walk_clearing")

local M = {}

-- a TIGHT path waypoint -- a cliff within WAYPOINT_CLIFF_R, or anything that blocks her
-- within WAYPOINT_TIGHT_R tiles of it (a gap between machines, a lake's shore) -- counts as
-- reached only within WAYPOINT_TIGHT_REACH (the others within 2), and she is steered onto it with
-- WAYPOINT_TIGHT_LATERAL slack across her way: no corner cut into a cliff's end, a machine's
-- corner or a lake's. The reach covers get_direction's 0.5 dead zone on both axes (0.71),
-- so she never stands within the dead zone of a waypoint not yet reached.
local WAYPOINT_CLIFF_R = 2.5
local WAYPOINT_TIGHT_R = 1
local WAYPOINT_TIGHT_REACH = 0.75
local WAYPOINT_TIGHT_LATERAL = 0.3

-- Whether the collision mask of `other` meets her own (belts, ghosts and items on the ground do not).
local function blocks(e, other)
  local mine = e.prototype.collision_mask.layers
  for layer in pairs(other.prototype.collision_mask.layers) do
    if mine[layer] then
      return true
    end
  end
  return false
end

-- The entities that block her within `r` tiles of `at`, another's body among them.
function M.blockers(e, at, r)
  local out = {}
  local area = { { at.x - r, at.y - r }, { at.x + r, at.y + r } }
  for _, other in pairs(e.surface.find_entities_filtered({ area = area })) do
    if other ~= e and blocks(e, other) then
      out[#out + 1] = other
    end
  end
  return out
end

-- Whether a path waypoint is tight: a cliff within WAYPOINT_CLIFF_R, a tile that blocks her or what
-- else blocks her within WAYPOINT_TIGHT_R tiles of it (no character: it moves on).
local function waypoint_tight(e, wp)
  local cliffs = { type = "cliff", position = wp, radius = WAYPOINT_CLIFF_R }
  if e.surface.count_entities_filtered(cliffs) > 0 then
    return true
  end
  if u.char_spot_blocked(e.surface, wp, WAYPOINT_TIGHT_R) then
    return true
  end
  for _, other in ipairs(M.blockers(e, wp, WAYPOINT_TIGHT_R)) do
    if other.type ~= "character" then
      return true
    end
  end
  return false
end

-- Whether she is done with the shifted start `wp` (path index 1): on it, out of what shifted
-- it (a wet box; a taken tile centre -- walk_path.walk_start), or no nearer within one step
-- (for a taken centre at any distance: the free centre may lie past the entity)
local function start_done(q, e, wp)
  local sd = u.distance(e.position, wp)
  local taken = q.start_shifted == "taken"
  local stalled = q.start_prev_dist and sd >= q.start_prev_dist and (sd < 1 or taken)
  q.start_prev_dist = sd
  local still
  if taken then
    still = u.own_tile_taken(e)
  else
    still = u.char_spot_blocked(e.surface, e.position, 0.2)
  end
  return not (sd >= 0.3 and not stalled and still)
end

-- Whether she reached the current waypoint `wp`.
local function waypoint_reached(q, e, wp)
  -- a tight waypoint (beside a cliff or a machine) is reached only close by:
  -- from 2 tiles off she cut its corner into the obstacle (a cliff's end; a
  -- drill's corner over a belt, which then carried her back). Computed once each.
  local wpe = q.path[q.path_idx]
  if wpe.tight == nil then
    wpe.tight = waypoint_tight(e, wp)
  end
  return u.distance(e.position, wp) < (wpe.tight and WAYPOINT_TIGHT_REACH or 2)
end

-- q.path_idx moved past every waypoint she reached.
local function advance(q, e)
  -- a shifted start (walk_start: she overlaps a blocking tile or stands on a taken
  -- tile centre) is walked ONTO
  -- first, not skipped as "near": it is the free spot that leads her out. It is
  -- done once her box is dry (or she stands on it): live 2026-11-06 (factorio-ai
  -- live_verify_lab_pole_route) the start lay 0.47/0.48 from her, inside
  -- get_direction's 0.5 dead zone -- no direction, no walking, no bypass, and
  -- "within 0.3" never came; every walk from that shore spot stalled for good.
  -- Also done when she no longer gets nearer within one step of it: a dry tile
  -- between two wet ones is 0.6 wide for her box, one 5-tick update moves her
  -- ~0.75, so she could bounce across it for good (independent review).
  while q.path[q.path_idx] do
    local wp = q.path[q.path_idx].position
    if q.start_shifted and q.path_idx == 1 then
      if not start_done(q, e, wp) then
        break
      end
    elseif not waypoint_reached(q, e, wp) then
      break
    end
    q.path_idx = q.path_idx + 1
  end
end

-- The point she heads for now: the walk's next waypoint (its flagged obstacle cleared
-- first), else the target -- a path with every waypoint passed is dropped.
function M.goal(cid, q, e)
  local goal = q.target
  if q.path and q.path_idx then
    advance(q, e)
    if q.path[q.path_idx] then
      goal = q.path[q.path_idx].position
      walk_clearing.flagged_waypoint(cid, q, e, goal)
    else
      q.path = nil -- consumed all waypoints; head straight to final target
    end
  end
  return goal
end

-- Her direction toward `goal` (nil inside get_direction's dead zone).
function M.direction(q, e, goal)
  -- onto the shifted start: no 0.5 dead zone (it can lie closer than that)
  local onto_start = q.start_shifted and q.path and q.path_idx == 1
  -- onto a tight waypoint: squared up across her way (no 22.5-degree snap past it)
  local tight = q.path and q.path_idx and q.path[q.path_idx] and q.path[q.path_idx].tight
  local lateral = tight and WAYPOINT_TIGHT_LATERAL or nil
  return u.get_direction(e.position, goal, onto_start and 0.05 or nil, lateral)
end

return M

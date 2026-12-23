-- The walker: every companion's walk (commands/walk.lua) one step on, each update of the queues
-- (control.lua's on_nth_tick(5)).
--
-- Why: whoever set a walk, she goes the same way -- a target she can stand on, a route round
-- obstacles, a way out when stuck -- and it ends the same way.
-- What: M.tick() -- each walk checked (its companion and target), then ended (walk_end.lua) or
-- steered (walk_path.lua's route, walk_waypoints.lua's next point, walk_steer.lua's direction),
-- the trees and rocks in her way felled (walk_clearing.lua).
local u = require("commands.init")
local walks = require("commands.walk")
local walk_path = require("commands.walk_path")
local walk_clearing = require("commands.walk_clearing")
local walk_end = require("commands.walk_end")
local walk_waypoints = require("commands.walk_waypoints")
local walk_steer = require("commands.walk_steer")
local stand_spot = require("commands.stand_spot")
local ground_pick = require("commands.ground_pick")
local inv_watch = require("commands.inventory_watch")

local M = {}

-- How far a target on water or under a building may be moved to ground she can stand on: a tile
-- or two into an obstacle is rescued, a badly chosen target is not sent somewhere else.
local WALK_TARGET_WALKABLE_RADIUS = 3

-- The walk's target made one she can stand on, once per walk (q.target_checked) and for every
-- setter alike: the pathfinder answers a target on water or inside a building with no path at
-- all. With no such ground near it stays, and the pathfinder gives its verdict. A follow walk's
-- target is a player's own position, set anew each update.
local function check_target(cid, q, e)
  if q.follow_player or q.target_checked then
    return
  end
  q.target_checked = true
  local ok, corrected = u.guarded("walk_target", function()
    return e.surface.find_non_colliding_position("character", q.target, WALK_TARGET_WALKABLE_RADIUS, 0.5)
  end)
  if ok and corrected and u.distance(corrected, q.target) > 0.1 then
    u.log_error(
      string.format(
        "walk target (%.1f,%.1f) for companion %d was not walkable -- retargeting to "
          .. "nearest walkable position (%.1f,%.1f)",
        q.target.x,
        q.target.y,
        cid,
        corrected.x,
        corrected.y
      ),
      "walk_target_retargeted"
    )
    q.target = { x = corrected.x, y = corrected.y }
  end
  -- (never a goal on a belt or a rail: commands/stand_spot.lua)
  stand_spot.fix_goal(cid, q, e, WALK_TARGET_WALKABLE_RADIUS)
end

-- The walk's target this update (a follow_player walk's: the player's position); false
-- when the walk ends here (its queue removed).
local function walk_target(cid, q)
  if q.follow_player then
    local p = game.players[q.follow_player]
    if p and p.valid then
      q.target = { x = p.position.x, y = p.position.y }
    else
      walks.stop(cid)
      return false
    end
  end
  if not q.target then
    walks.stop(cid)
    return false
  end
  return true
end

-- A walk not yet at its target: given up, waiting for its first route, or steered toward
-- its next waypoint (commands/walk_*.lua).
local function walk_on(cid, q, e, dist)
  if walk_end.gave_up(cid, q, e, dist) then
    return
  end
  if walk_path.waits_for_route(cid, q, e) then
    return
  end
  local goal = walk_waypoints.goal(cid, q, e)
  walk_steer.track_waypoint_stall(q)
  local moved = walk_steer.moved(q, e)
  walk_clearing.stuck_scan(cid, q, e, moved)
  walk_steer.count_stuck(q, moved)
  walk_steer.steer(cid, q, e, walk_waypoints.direction(q, e, goal))
end

-- One companion's walk `q` updated.
local function walk_one(cid, q)
  local c = u.get_companion(cid)
  if not c then
    walks.stop(cid)
    return
  end
  if q.target and not u.finite_point(q.target) then
    -- (a walk set to no point -- an average over none, a direction of no length -- is a fault of
    -- its setter: named, the walk dropped, never handed to the game)
    local text = "walk target (%s,%s) of #%d is no finite point, set by %s -- the walk dropped"
    u.fault(string.format(text, tostring(q.target.x), tostring(q.target.y), cid, q.by or "an unnamed walk"),
      "walk_target")
    walks.stop(cid)
    return
  end
  walk_end.note_taken(cid, q)
  if not walk_target(cid, q) then
    return
  end
  local e = c.entity
  -- (items on the ground she passes are picked up, like the trees in her way --
  -- commands/ground_pick.lua)
  if ground_pick.pick_near(e) > 0 then
    inv_watch.gained(e)
  end
  check_target(cid, q, e)
  if q.no_stand then
    walk_end.no_stand(cid, q, e)
    return
  end
  if q.follow_player then
    -- (near the player, never on a belt or a rail)
    stand_spot.follow_goal(cid, q, e)
  end
  local dist = u.distance(e.position, q.target)
  -- (the trees and rocks in her way: commands/walk_clearing.lua)
  walk_clearing.tick(cid, q, e)
  if dist < u.ARRIVE and stand_spot.walk_on(q, e) then
    -- (arrived but on a belt or a rail: on toward the free goal itself)
    walk_on(cid, q, e, dist)
  elseif q.no_stand then
    -- (at its goal, out of the step's reach and no closer to come: stand_spot.walk_on)
    walk_end.no_stand(cid, q, e)
  elseif dist < u.ARRIVE then
    walk_end.arrive(cid, q, e)
  else
    walk_on(cid, q, e, dist)
  end
end

function M.tick()
  for cid, q in pairs(storage.walking_queues or {}) do
    walk_one(cid, q)
  end
end

return M

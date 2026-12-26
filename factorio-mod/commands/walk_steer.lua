-- How she steers on a walk not yet at its target (walk_tick.lua): the stall measures (no nearer to her
-- waypoint, hardly moved between two updates for the speed she has), then standing while she mines the
-- obstacle in her way, the answer to a stall on her route, the perpendicular bypass, or a plain step
-- toward her goal.
--
-- Why two bounds of a stall: an errand's bypass may find its way round a small thing before a new route
-- is worth its request; a walk that moves at once runs from units faster than her (a flight, a step
-- out of a group's way), and every tick on the spot brings them on. And her gun slows her while she
-- shoots: slow on free ground is no stall, a sidestep there only loses her what way she makes.
-- What: a walk's stall is that she has come no nearer to her route's waypoint for its bound. An
-- errand's: a fresh route. A walk's that moves at once: a fresh route from where she stands asked at
-- once -- she keeps to the old one until it is found (walk_path) --, what stands about her and the
-- waypoint told; stalled again on the same ground, one bypass round, to the other side each time, then
-- a fresh route again. On a route nothing else makes such a walk sidestep; with none (its request
-- missed or put off: walk_path asks again) it sidesteps where she is stuck, as an errand does.
local u = require("commands.init")
local body_speed = require("commands.body_speed")
local still_line = require("commands.combat_still_line")
local walk_clearing = require("commands.walk_clearing")
local walk_path = require("commands.walk_path")
local walk_waypoints = require("commands.walk_waypoints")
local walks = require("commands.walk")

local M = {}

local UPDATE_TICKS = 5 -- ticks between two updates of a walk (control.lua)
-- ticks no nearer to her waypoint that are a stall: an errand's (longer than a bypass round of 50, so
-- that it gets its chance first), and that of a walk that moves at once
local ERRAND_STALL_TICKS = 150
local FLIGHT_STALL_TICKS = 20
local NEARER_TILES = 0.5 -- come this much nearer she makes way: far under her run in either bound
local STUCK_SHARE = 0.4 -- of the run her speed gives her between two updates: under it she is stuck
local NEAR_TILES = 1.5 -- what stands this near her or her waypoint is told at a stall

-- her two sideways directions to each heading (the bypass tries one, then the other)
local PERP_DIRS = {
  [defines.direction.north] = { defines.direction.west, defines.direction.east },
  [defines.direction.south] = { defines.direction.east, defines.direction.west },
  [defines.direction.east] = { defines.direction.north, defines.direction.south },
  [defines.direction.west] = { defines.direction.south, defines.direction.north },
  [defines.direction.northeast] = { defines.direction.northwest, defines.direction.southeast },
  [defines.direction.southeast] = { defines.direction.northeast, defines.direction.southwest },
  [defines.direction.southwest] = { defines.direction.southeast, defines.direction.northwest },
  [defines.direction.northwest] = { defines.direction.southwest, defines.direction.northeast },
}

-- The ticks she has come no nearer to the waypoint she heads for (q.waypoint_stall_ticks): measured from
-- the nearest she was to it (q.waypoint_gap), so that neither a long leg is a stall nor a bypass's own
-- steps an advance; 0 with no route.
function M.track_waypoint_stall(q, e)
  local waypoint = q.path and q.path_idx and q.path[q.path_idx]
  if not waypoint then
    q.waypoint_stall_ticks, q.last_path_idx, q.waypoint_gap = 0, nil, nil
    return
  end
  local gap = u.distance(e.position, waypoint.position)
  local fresh = q.last_path_idx ~= q.path_idx or q.waypoint_gap == nil
  if fresh or gap <= q.waypoint_gap - NEARER_TILES then
    q.waypoint_stall_ticks, q.last_path_idx, q.waypoint_gap = 0, q.path_idx, gap
  else
    q.waypoint_stall_ticks = (q.waypoint_stall_ticks or 0) + UPDATE_TICKS
  end
end

-- How far she moved since the last update (1 at the walk's first); her position kept.
function M.moved(q, e)
  local prev = q.prev_pos
  local moved = prev and u.distance(prev, e.position) or 1
  q.prev_pos = { x = e.position.x, y = e.position.y }
  return moved
end

-- The stuck counter advanced, or reset once she moves again on her own (not a bypass).
function M.count_stuck(q, e, moved)
  if moved < STUCK_SHARE * body_speed.run_speed(e) * UPDATE_TICKS then
    q.stuck_ticks = (q.stuck_ticks or 0) + 1
  elseif (q.bypass_ticks or 0) == 0 and not q.bypass_just_ended then
    -- (a bypass's own steps, and the update right after them, are no proof that she is free: cleared by
    -- them, its sides would never alternate and its rounds never come to an end)
    q.stuck_ticks = 0
    q.bypass_side = nil
    q.bypass_attempts = nil
  end
  q.bypass_just_ended = false
end

-- An errand's old route dropped and a fresh one asked from where she stands (she stands until it
-- comes): the game's pathfinder plans against what stands there now, so it leads round whatever blocks
-- the old one.
local function repath(cid, q, e)
  q.path, q.path_idx, q.last_path_idx, q.waypoint_gap = nil, nil, nil, nil
  q.path_failed_tick = nil -- (a miss before the route she had: no reason to wait now)
  q.waypoint_stall_ticks, q.stuck_ticks, q.bypass_ticks = 0, 0, 0
  q.bypass_attempts, q.bypass_side = nil, nil
  walk_path.waits_for_route(cid, q, e)
end

-- Continue the bypass: walk perpendicular to unblock.
local function continue_bypass(q, e)
  if q.bypass_dir then
    walks.step(e, q.bypass_dir)
  end
  q.bypass_ticks = q.bypass_ticks - 1
  if q.bypass_ticks == 0 then
    -- (this last step is still the bypass's: count_stuck)
    q.bypass_just_ended = true
  end
end

-- A new bypass round sideways to `dir_to_target`, to the other side than the last one's.
local function start_bypass(q, e, dir_to_target)
  q.stuck_ticks = 0
  q.bypass_attempts = (q.bypass_attempts or 0) + 1
  q.bypass_side = ((q.bypass_side or 0) + 1) % 2
  local choices = dir_to_target and PERP_DIRS[dir_to_target]
  if choices then
    q.bypass_dir = choices[(q.bypass_side % 2) + 1]
    q.bypass_ticks = 10 -- bypass for 10 calls (~0.5s)
    walks.step(e, q.bypass_dir)
  end
end

-- What blocks her body near `at` -- entities, another's body too, and ground (water) --, as
-- "name@(x,y), ..., blocking ground", or "nothing".
local function near_text(e, at)
  local names = {}
  for i, one in ipairs(walk_waypoints.blockers(e, at, NEAR_TILES)) do
    names[i] = string.format("%s@(%.1f,%.1f)", one.name, one.position.x, one.position.y)
  end
  if u.char_spot_blocked(e.surface, at, NEAR_TILES) then
    names[#names + 1] = "blocking ground"
  end
  return #names > 0 and table.concat(names, ", ") or "nothing"
end

-- The stall of a walk that moves at once told: where, her walk's state and what may block her.
local function tell_stall(cid, q, e)
  local p = e.position
  local text = "[ai-companion] [walk] #%d stalled tick=%d at (%.1f,%.1f) %s near her: %s; near the wp: %s"
  log(string.format(text, cid, game.tick, p.x, p.y, still_line.walk_of(cid), near_text(e, p),
    near_text(e, q.path[q.path_idx].position)))
end

-- The answer to a stall of a walk that moves at once (module header); q.rerouted_at: where she stood
-- when the last fresh route was asked.
local function answer_at_once(cid, q, e, dir_to_target)
  local last = q.rerouted_at
  if last and u.distance(last, e.position) <= u.ARRIVE then
    q.rerouted_at, q.bypass_side = nil, q.last_side
    start_bypass(q, e, dir_to_target)
    q.last_side = q.bypass_side
    return
  end
  q.rerouted_at = { x = e.position.x, y = e.position.y }
  tell_stall(cid, q, e)
  walk_path.ask_fresh(cid, q, e)
  q.waypoint_stall_ticks, q.waypoint_gap = 0, nil -- (her way on is measured afresh meanwhile)
end

-- The answer to an errand's stall.
local function answer_errand(cid, q, e)
  local text = "walking path for companion %d: no nearer to its waypoint for %d ticks -- a fresh route asked"
  u.log_error(string.format(text, cid, q.waypoint_stall_ticks), "walk_path_repath_after_stuck")
  repath(cid, q, e)
end

-- Whether she stalls on her route by `bound`.
local function stalled(q, bound)
  return q.path ~= nil and (q.waypoint_stall_ticks or 0) >= bound
end

-- The normal movement toward her target: a step (none without a direction), counted when it is one of her
-- last onto the goal's centre (their bound: stand_spot.walk_on).
local function step_on(q, e, dir_to_target)
  if dir_to_target then
    walks.step(e, dir_to_target)
  end
  if q.onto_centre then
    q.last_steps = (q.last_steps or 0) + 1
  end
end

-- Her walking state this update, toward `dir_to_target` (nil: none).
function M.steer(cid, q, e, dir_to_target)
  if walk_clearing.mining_in_reach(q, e) then
    -- she mines the obstacle in her way, within her reach: she stands until it is down (walking cancels
    -- the mining; one out of reach she walks on toward); a mined obstacle is no stall
    walks.still(e)
    q.stuck_ticks = 0
    q.waypoint_stall_ticks = 0
    -- (the update after it falls is no stuck one: the stuck scan would take a tree beside her)
    q.prev_pos = nil
  elseif not q.moves_at_once and stalled(q, ERRAND_STALL_TICKS) then
    answer_errand(cid, q, e)
  elseif (q.bypass_ticks or 0) > 0 then
    continue_bypass(q, e)
  elseif q.moves_at_once and stalled(q, FLIGHT_STALL_TICKS) then
    answer_at_once(cid, q, e, dir_to_target)
  elseif not (q.moves_at_once and q.path) and (q.stuck_ticks or 0) >= 4 and (q.bypass_attempts or 0) < 4 then
    -- (each side twice, no more)
    start_bypass(q, e, dir_to_target)
  else
    step_on(q, e, dir_to_target)
  end
end

return M

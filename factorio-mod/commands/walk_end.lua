-- How a walk ends (the walker's, walk_tick.lua): arrived, given up (stalled, no spot to stop on), or
-- the controller's walk taken over by one of the mod's own.
--
-- Why: a job reads the end of its walk on the walk itself (q.ended); the controller is outside the
-- game and learns it from its position poll and from the job-end events (factorio-ai
-- docs/mod_events.md). What: every end is noted on the walk; only the end of the controller's own
-- walk (q.controller, set by move.lua alone) is stashed for the poll, emitted, and holds the task
-- pool off until it was read (storage.controller_walk_end) -- a flight's, a scout's or a step's end
-- read as the controller's would answer for a walk it never gave.
local u = require("commands.init")
local events = require("commands.events")
local walk_clearing = require("commands.walk_clearing")
local stand_spot = require("commands.stand_spot")
local walks = require("commands.walk")

local M = {}

-- a walk given up this near its target reads "approx_arrived": near enough for most work there
local APPROX_TILES = 4
-- the quick stall verdict: this many windows of WINDOW_TICKS active ticks in a row, each with less
-- than WINDOW_MOVE tiles of ground covered (600 ticks: Zdendys's number, above a whole round of the
-- walker's bypasses, so a target she can reach is not given up)
local STALL_WINDOWS = 10
local WINDOW_TICKS = 60
local WINDOW_MOVE = 0.3

-- How the controller's walk ended (`result`, `why`; `flees`: the place of the danger that took it), kept
-- for every reply naming her until its next walk is asked for.
function M.book_outcome(cid, result, why, flees)
  storage.walk_last_outcome[cid] = { result = result, tick = game.tick, why = why, flees = flees }
end

-- The end of the controller's last walk forgotten: read as its next one's, that walk would look over.
function M.forget_outcome(cid)
  for _, book in ipairs({ storage.walk_last_outcome or {}, storage.walk_last_arrived or {} }) do
    book[cid] = nil
  end
end

-- the controller's walk replaced by one of the mod's own (a task-pool step, a flight, a build's
-- approach): its end as a job-end event, status "taken", and as the walk_result of the replies naming
-- her, with the walk that took it and the danger that one flees -- a waiter that reads no events (the
-- scout's look) would wait on a walk that no longer runs
function M.note_taken(cid, q)
  if storage.controller_walk_open and storage.controller_walk_open[cid] and not q.controller then
    storage.controller_walk_open[cid] = nil
    M.book_outcome(cid, "taken", q.by, q.flees)
    events.emit({ kind = "walk", id = cid, cid = cid, status = "taken" })
  end
end

-- The end `status` of the controller's own walk told: the job-end event, the walk no longer open,
-- the task pool held off until its waiter has read it.
local function tell_controller(cid, status)
  events.emit({ kind = "walk", id = cid, cid = cid, status = status })
  if storage.controller_walk_open then
    storage.controller_walk_open[cid] = nil
  end
  storage.controller_walk_end[cid] = game.tick
end

-- The walk `q` leads to (a way round: walk_nest_way.routed) is hers now, with the grace of the whole
-- way so far: one deadline bounds all its legs (init.lua walk_grace), so a leg that starts at
-- nothing would end at once. The felling handed over is no felling of the new leg
-- (unclearable_clear_seen: task_pool_walk_step).
local function hand_over(cid, q)
  local leg = q.then_walk
  leg.clearing_ticks, leg.route_ticks = q.clearing_ticks, q.route_ticks
  leg.unclearable_clear_seen = q.clearing_ticks
  walks.set(cid, q.then_walk)
end

-- She is within 2 tiles of the target: she stops, and the walk ends (a follow_player
-- walk goes on; a walk that leads another hands over to it).
function M.arrive(cid, q, e)
  if q.then_walk then
    hand_over(cid, q)
    return
  end
  walks.still(e)
  if not q.follow_player then
    q.ended = "arrived"
    if q.controller then
      -- (the target she really went to, corrected by the walker: the poll after this pass finds no
      -- walk any more)
      storage.walk_last_arrived[cid] = { x = q.target.x, y = q.target.y, tick = game.tick }
      tell_controller(cid, "arrived")
    end
    walks.stop(cid)
  end
  q.stuck_ticks = 0
  q.bypass_ticks = 0
end

-- The controller's walk given up as `result`: stashed for its poll with `why` (when known) and told.
local function tell_given_up(cid, result, why)
  M.book_outcome(cid, result, why)
  tell_controller(cid, result)
end

-- The walk given up: `result` noted on it for its owner -- for the controller's, told --, the walk
-- ended.
local function give_up(cid, q, e, result, why)
  q.ended = result
  if q.controller then
    tell_given_up(cid, result, why)
  end
  walks.stop(cid, e)
end

-- One window of active ticks closed: whether it ended the last stalled window in a row. The ground
-- covered counts, not the distance to the target: a way round may lead away from the target first.
local function window_stalled(q, e)
  local net_moved = u.distance(q.checkpoint_pos, e.position)
  if net_moved < WINDOW_MOVE then
    q.stall_windows = (q.stall_windows or 0) + 1
  else
    q.stall_windows = 0
  end
  q.checkpoint_active_ticks = q.active_ticks
  q.checkpoint_pos = { x = e.position.x, y = e.position.y }
  return q.stall_windows >= STALL_WINDOWS
end

-- The quick stall verdict of a walk that asked for it (q.giveup_enabled: the controller's, a
-- fight's, the scout's spiral; whoever set any other walk bounds it itself): she covered no ground
-- through the stall windows, so the target is out of her reach (a way round's point near enough
-- is passed: on to the walk it leads). Why here: the walker alone sees a
-- walk that steps left and right for ever, and game ticks judge it the same at every game speed.
-- Waiting for a route and mining an obstacle are no stall.
-- Returns true when the walk was given up (it ended).
function M.gave_up(cid, q, e, dist)
  if not q.giveup_enabled then
    return false
  end
  if not q.path_pending and not walk_clearing.mining_in_reach(q, e) then
    q.active_ticks = (q.active_ticks or 0) + 5
  end
  if not q.checkpoint_active_ticks then
    q.checkpoint_active_ticks = q.active_ticks or 0
    q.checkpoint_pos = { x = e.position.x, y = e.position.y }
    return false
  end
  if (q.active_ticks or 0) - q.checkpoint_active_ticks < WINDOW_TICKS or not window_stalled(q, e) then
    return false
  end
  local near = dist < APPROX_TILES
  if near and q.then_walk then
    M.arrive(cid, q, e) -- (a way round's point near enough: on to the walk it leads)
  else
    local text = "no ground covered in %d ticks, %.0f tiles from its goal"
    local why = string.format(text, STALL_WINDOWS * WINDOW_TICKS, dist)
    give_up(cid, q, e, near and "approx_arrived" or "unreachable", why)
  end
  return true
end

-- The controller's queued walk that could not start (`why`: no safe way) told as given up: nobody
-- reads the start's reply any more, and its waiter would wait for a walk that never ran.
function M.refuse_controller(cid, why)
  tell_given_up(cid, "unreachable", why)
end

-- A walk with no spot to stop on near its goal (q.no_stand, stand_spot.fix_goal) ends at once as
-- "unreachable", its reason kept for its owner (stand_spot.no_stand_of) and told to the controller
-- when it is its walk -- she never walks on to a goal on a belt or a rail.
function M.no_stand(cid, q, e)
  stand_spot.note_no_stand(cid, q.no_stand)
  give_up(cid, q, e, "unreachable", q.no_stand)
end

return M

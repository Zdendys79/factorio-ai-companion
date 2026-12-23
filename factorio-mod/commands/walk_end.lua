-- How a walk ends (control.lua's walking queues): arrived, given up as stalled (the
-- controller's fast give-up), or the controller's walk taken over by one of the mod's
-- own -- each stashed for the controller's position poll and emitted as a job-end event.
local u = require("commands.init")
local events = require("commands.events")
local walk_clearing = require("commands.walk_clearing")
local stand_spot = require("commands.stand_spot")

local M = {}

-- the controller's walk replaced by one of the mod's own (a task-pool step, upkeep,
-- a build's approach): its end as a job-end event, status "taken" -- its waiter
-- otherwise saw it only by its next position poll (factorio-ai docs/mod_events.md)
function M.note_taken(cid, q)
  if storage.controller_walk_open and storage.controller_walk_open[cid] and not q.giveup_enabled then
    storage.controller_walk_open[cid] = nil
    events.emit({ kind = "walk", id = cid, cid = cid, status = "taken" })
  end
end

-- She is within 2 tiles of the target: she stops, and the walk ends (a follow_player
-- walk goes on; a walk that leads another -- q.then_walk, a way round a camp's sight or a
-- nest's keep-off: walk_nest_way.routed -- hands it over).
function M.arrive(cid, q, e)
  if q.then_walk then
    storage.walking_queues[cid] = q.then_walk -- (a way round: on to the walk it led)
    return
  end
  e.walking_state = { walking = false }
  if not q.follow_player then
    -- Stash BEFORE nilling (2026-07-26, see init_storage's own comment on
    -- storage.walk_last_arrived for the full race this closes) -- q.target
    -- here is already the walkability-CORRECTED point (target_checked ran
    -- earlier this same tick pass, at the top of this function), exactly
    -- what a caller polling immediately after this clears needs to recover.
    if q.giveup_enabled then
      -- (the controller's own walk only: a pool step's arrival read as the
      -- controller's let its wait accept "arrived" 50 tiles off -- factorio-ai
      -- probe_service_walk_6)
      storage.walk_last_arrived[cid] = { x = q.target.x, y = q.target.y, tick = game.tick }
      -- (the controller walk's end as a job-end event: kind "walk", her id)
      events.emit({ kind = "walk", id = cid, cid = cid, status = "arrived" })
      if storage.controller_walk_open then
        storage.controller_walk_open[cid] = nil
      end
      -- (made here too: a save loaded without a version change never ran init)
      storage.controller_walk_end = storage.controller_walk_end or {}
      storage.controller_walk_end[cid] = game.tick
    end
    storage.walking_queues[cid] = nil
  end
  q.stuck_ticks = 0
  q.bypass_ticks = 0
end

-- The controller's walk given up: its outcome (`result`; `why` when known) stashed and
-- emitted, the walk ended.
local function give_up(cid, e, result, why)
  storage.walk_last_outcome[cid] = { result = result, tick = game.tick, why = why }
  events.emit({
    kind = "walk",
    id = cid,
    cid = cid,
    status = storage.walk_last_outcome[cid].result,
  })
  if storage.controller_walk_open then
    storage.controller_walk_open[cid] = nil
  end
  storage.controller_walk_end = storage.controller_walk_end or {}
  storage.controller_walk_end[cid] = game.tick
  storage.walking_queues[cid] = nil
  e.walking_state = { walking = false }
end

-- One window of 60 active ticks closed: whether it ended the 10th stalled window in a row.
local function window_stalled(q, e)
  -- NET WORLD-SPACE displacement since the last checkpoint (2026-07-16,
  -- Zdendys's own correction: comparing DISTANCE-TO-TARGET here instead, as
  -- an earlier draft of this did, would misfire on a legitimate pathfinder
  -- detour that goes AWAY from the target first -- "sometimes it's necessary
  -- to go back (by 180 degrees) and try a different direction at a greater
  -- distance" --
  -- that raises distance-to-target even while making completely genuine
  -- progress along a real route. Net position change is immune to this: a
  -- companion actually walking a detour (even backward) covers REAL ground
  -- every window; only genuine in-place stalling/oscillating (e.g. repeated
  -- bypass attempts that cancel out) shows near-zero net displacement.
  local net_moved = u.distance(q.checkpoint_pos, e.position)
  if net_moved < 0.3 then
    q.stall_windows = (q.stall_windows or 0) + 1
  else
    q.stall_windows = 0
  end
  q.checkpoint_active_ticks = q.active_ticks
  q.checkpoint_pos = { x = e.position.x, y = e.position.y }
  return q.stall_windows >= 10
end

-- Fast giveup (2026-07-16, Zdendys's directive): ONLY for fac_move_to()-driven
-- walks (q.giveup_enabled, set in commands/move.lua -- every OTHER caller of
-- this same walking-queue mechanism, e.g. queues.start_build's own approach
-- walk or task_pool.lua's step-driven movement, is completely untouched by
-- this block, byte-identical to before). Tracks NET WORLD-SPACE displacement
-- over rolling ~60-ACTIVE-tick windows (ACTIVE = excludes ticks spent waiting
-- on a pending pathfind request, per Zdendys's own explicit "nepocitat dobu
-- vypoctu trasy" requirement) rather than the EXISTING per-sample q.stuck_ticks
-- check just below (which resets on ANY physical movement, including a
-- perpendicular bypass step that doesn't actually unstick her at all -- an
-- oscillating companion that bypasses left-right-left forever would never trip
-- q.stuck_ticks, since each individual bypass tick genuinely moves her).
-- Deliberately NET POSITION, not distance-to-target (Zdendys's own correction):
-- distance-to-target would misfire on a legitimate pathfinder detour that goes
-- AWAY from the target first ("sometimes it's necessary to go back by 180
-- degrees"); net position change is immune to that -- see the check itself, below.
--
-- Threshold: 600 active ticks (Zdendys's own explicit number, 2026-07-16: "I'd
-- give it 600! In real speed that's 10s, that should get the companion closer
-- to the target on the starting map" -- 10 real seconds at game.speed=1, comfortably
-- above a single bypass cycle (50 ticks) and the now-capped 4 bypass attempts
-- (see q.bypass_attempts just below, also 2026-07-16) -- this must NOT
-- reintroduce the 2026-07-06 regression (an earlier, too-aggressive stuck
-- check gave up on a target that WAS reachable, confirmed live). Still a
-- MASSIVE improvement over companion.py's own current real-wall-clock-based
-- give-up (observed live: ~8640 ticks, i.e. up to 36 real seconds at typical
-- FACTORIO_GAME_SPEED), and measured in game ticks so it behaves identically
-- regardless of game.speed, unlike that Python-side mechanism. 10 windows of
-- 60 active ticks each = 600.
--
-- Outcome (Zdendys: "the mod tells Py that the target is unreachable", not a raw counter
-- -- and if <4 tiles from target, report 'approx_arrived' instead of a hard
-- failure, since that's "plenty sufficient" for most construction): stashed
-- in storage.walk_last_outcome[cid], consumed once by fac_companion_position's
-- handler (commands/companion.lua) the next time companion.py polls position
-- -- no new RCON round-trip needed on either side.
-- Returns true when the walk was given up (it ended).
function M.gave_up(cid, q, e, dist)
  if not q.giveup_enabled then
    return false
  end
  -- (no stall while she stands mining the obstacle in her way)
  if not q.path_pending and not walk_clearing.mining_in_reach(q, e) then
    q.active_ticks = (q.active_ticks or 0) + 5
  end
  if not q.checkpoint_active_ticks then
    q.checkpoint_active_ticks = q.active_ticks or 0
    q.checkpoint_pos = { x = e.position.x, y = e.position.y }
  elseif (q.active_ticks or 0) - q.checkpoint_active_ticks >= 60 then
    if window_stalled(q, e) then
      give_up(cid, e, (dist < 4) and "approx_arrived" or "unreachable")
      return true
    end
  end
  return false
end

-- A walk with no spot to stop on near its goal (q.no_stand, stand_spot.fix_goal) ends at once:
-- its reason kept for its owner (stand_spot.no_stand_of) and, for the controller's walk, its
-- outcome "unreachable" with that reason -- she never walks on to a goal on a belt or a rail.
function M.no_stand(cid, q, e)
  stand_spot.note_no_stand(cid, q.no_stand)
  if q.giveup_enabled then
    give_up(cid, e, "unreachable", q.no_stand)
    return
  end
  storage.walking_queues[cid] = nil
  e.walking_state = { walking = false }
end

return M

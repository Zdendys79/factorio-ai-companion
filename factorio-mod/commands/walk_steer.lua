-- How she steers on a walk not yet at its target (control.lua's walking queues): the
-- stall measures (on one waypoint, between two updates), then standing while she mines
-- the obstacle in her way, a fresh route after a long stall on one waypoint, the
-- perpendicular bypass, or a plain step toward her goal.
local u = require("commands.init")
local walk_clearing = require("commands.walk_clearing")

local M = {}

-- WAYPOINT_STALL_REPATH_TICKS (2026-07-25, Zdendys: 2nd of 3 confirmed walking-
-- obstacle gaps -- see process_walking_queues' own "RE-PATH AFTER PROLONGED
-- WAYPOINT STALL" comment below for the full fix/derivation). 150 ticks (~2.5
-- real seconds at normal game speed) is comfortably longer than a single
-- bypass round (10 bypass_ticks x 5-tick sample interval = 50 ticks) -- long
-- enough that the perpendicular bypass genuinely gets a real chance to work
-- first, short enough that a persistently-blocked companion escalates to a
-- full re-path within a few real seconds, not tens of seconds.
local WAYPOINT_STALL_REPATH_TICKS = 150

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

-- Ticks since q.path_idx last advanced (q.waypoint_stall_ticks).
function M.track_waypoint_stall(q)
  -- WAYPOINT-STALL TRACKING (2026-07-25, robust re-path trigger -- see the
  -- if/elseif chain below's own comment for why this replaced an earlier
  -- attempt keyed off q.bypass_attempts): ticks since q.path_idx last
  -- genuinely ADVANCED to a new waypoint. A direct, tamper-proof measure of
  -- "how long stuck on THIS SPECIFIC waypoint", independent of the bypass
  -- sub-mechanism's own internal bookkeeping.
  if q.path and q.path_idx then
    if q.last_path_idx ~= q.path_idx then
      q.last_path_idx = q.path_idx
      q.waypoint_stall_ticks = 0
    else
      q.waypoint_stall_ticks = (q.waypoint_stall_ticks or 0) + 5
    end
  else
    q.waypoint_stall_ticks = 0
    q.last_path_idx = nil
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
function M.count_stuck(q, moved)
  if moved < 0.3 then
    q.stuck_ticks = (q.stuck_ticks or 0) + 1
  elseif (q.bypass_ticks or 0) == 0 and not q.bypass_just_ended then
    -- Only clear stuck/bypass state on CONFIRMED genuine resumed movement --
    -- NOT merely "moved at all this tick" (2026-07-17 live-caught: "Zaseknuti o
    -- trubku, meni smer, leva prava asi 1000x, bez uspechu" -- a companion
    -- trapped between two symmetric dead ends, e.g. a just-placed pipe row on
    -- one side and water on the other). Root cause: this branch used to fire
    -- UNCONDITIONALLY whenever moved>=0.3, including on every tick the bypass
    -- ITSELF was actively walking her perpendicular (genuine displacement, but
    -- not evidence she's actually unstuck) -- wiping bypass_ticks/bypass_side/
    -- bypass_attempts before the bypass's own intended 10-tick duration ever
    -- completed, AND before bypass_attempts could ever accumulate past 1 toward
    -- its documented 4-attempt cap (see the elseif below: "2 rounds of
    -- left+right"). The result: every stuck cycle restarted from scratch
    -- (bypass_side always re-derives to the SAME first side from nil, never
    -- truly alternating; bypass_attempts never reaches the cap), so the 4-cap
    -- never engaged and she oscillated indefinitely within the outer
    -- approach_deadline window instead of giving up on both directions after 4
    -- tries. Two guards now gate the reset: (a) q.bypass_ticks==0 -- don't
    -- interrupt an in-progress bypass sequence just because ITS OWN motion
    -- counts as displacement; (b) q.bypass_just_ended (set for exactly one tick
    -- right after a bypass sequence's last tick, below) -- the tick immediately
    -- following bypass completion still reflects the bypass's OWN tail motion,
    -- not yet a confirmed return to genuine forward progress; only a LATER tick
    -- (a full cycle of the ordinary "walk toward target" branch actually
    -- producing displacement) can honestly confirm she's moving again.
    q.stuck_ticks = 0
    q.bypass_side = nil
    q.bypass_attempts = nil
  end
  q.bypass_just_ended = false
end

-- RE-PATH: the old route dropped, a fresh request comes next update.
local function repath(cid, q, e)
  -- RE-PATH AFTER PROLONGED WAYPOINT STALL (2026-07-25, Zdendys: 2nd of 3
  -- confirmed walking-obstacle gaps -- a NEW obstacle appearing mid-route,
  -- after a path was already computed, was never re-routed around; only
  -- the perpendicular bypass below ever reacted, and the OLD code had NO
  -- escalation once bypass alone couldn't solve it -- blind straight-line
  -- movement toward the SAME blocked waypoint, forever, repeating the
  -- identical failed step every cycle with no further recovery until the
  -- OUTER fast-giveup mechanism eventually gave up entirely (600 active
  -- ticks of near-zero net displacement, further below).
  --
  -- FIRST ATTEMPT at this fix (kept as a reminder, same "verify live, not
  -- statically" lesson as several other fixes this project has caught the
  -- same way) keyed the trigger off `q.bypass_attempts >= 4` (the bypass
  -- mechanism's own documented 4-attempt cap) -- live-caught via a
  -- dedicated debug command (fac_debug_walk_state) that bypass_attempts
  -- almost never actually reaches 4 against a wide, genuinely-blocking
  -- obstacle: q.stuck_ticks resets to 0 the MOMENT each bypass round
  -- starts (by that branch's own pre-existing design, so a fresh stuck
  -- period can be measured post-bypass), and the bypass's own tail-end
  -- residual motion can satisfy "moved>=0.3" for more than the single
  -- sample q.bypass_just_ended suppresses -- letting the stuck-detection
  -- block's own "assume genuinely unstuck" reset (above) wipe
  -- bypass_attempts back to nil before it ever re-accumulates to 4, even
  -- though no REAL progress (reaching a NEW waypoint) ever happened.
  -- Replaced with waypoint_stall_ticks (tracked just above this chain):
  -- directly measures the thing that actually matters -- how long has
  -- q.path_idx failed to advance -- and cannot be reset by the bypass
  -- sub-mechanism's own internal churn, regardless of how that behaves.
  --
  -- Clearing q.path/q.path_idx makes the request_walk_path gate above
  -- (`not q.path and not q.path_pending`) fire again next cycle --
  -- Factorio's own pathfinder always plans against CURRENT, live
  -- collision state, so it naturally routes around whatever NEW obstacle
  -- now blocks the old route; no explicit blacklist of the blocked
  -- waypoint is needed. All stuck/bypass/stall state is reset for a
  -- clean slate once the new route arrives. Deliberately no separate
  -- retry-count cap added here: the EXISTING outer fast-giveup mechanism
  -- already bounds the worst case if repeated stall/re-path cycles
  -- genuinely never make progress (a persistent, unroutable obstacle
  -- still correctly ends in "unreachable"/"approx_arrived" after 600
  -- active ticks, same as before this fix -- just via more attempts at
  -- ACTUALLY escaping first, not fewer).
  u.log_error(
    string.format(
      "walking path for companion %d stalled on the same waypoint for %d "
        .. "ticks -- requesting a fresh path around the current obstacle "
        .. "instead of repeating the same blocked step",
      cid,
      q.waypoint_stall_ticks
    ),
    "walk_path_repath_after_stuck"
  )
  q.path = nil
  q.path_idx = nil
  q.last_path_idx = nil
  q.waypoint_stall_ticks = 0
  q.stuck_ticks = 0
  q.bypass_attempts = nil
  q.bypass_side = nil
  q.bypass_ticks = 0
  e.walking_state = { walking = false }
end

-- Continue the bypass: walk perpendicular to unblock.
local function continue_bypass(q, e)
  -- Continue bypass: walk perpendicular to unblock
  if q.bypass_dir then
    e.walking_state = { walking = true, direction = q.bypass_dir }
  end
  q.bypass_ticks = q.bypass_ticks - 1
  if q.bypass_ticks == 0 then
    -- Flags the NEXT tick's stuck-check (above) to skip the reset once --
    -- see that check's own comment for why (this bypass's own last tick of
    -- perpendicular motion isn't yet confirmed genuine forward progress).
    q.bypass_just_ended = true
  end
end

-- A new bypass round sideways to `dir_to_target`.
local function start_bypass(q, e, dir_to_target)
  -- Stuck for ~0.3s: try perpendicular bypass, alternating left/right. Capped
  -- at 4 attempts total (2026-07-16, Zdendys: "it's enough to try each
  -- direction once, at most 2x, to find out it doesn't work" -- 2 rounds of left+right) -- once
  -- neither direction has unstuck her after 2 full rounds, repeating the SAME
  -- two directions indefinitely is pure wasted cycles; the pathfinder's own
  -- separate periodic retry (request_walk_path's 180-tick cooldown, below)
  -- is a genuinely DIFFERENT recovery strategy and keeps running regardless
  -- of this cap. Reset to 0 (not nil) the moment real movement resumes
  -- (the `else` branch just above), giving a fresh set of attempts for the
  -- NEXT time she gets stuck, rather than a one-shot lifetime budget.
  q.stuck_ticks = 0
  q.bypass_attempts = (q.bypass_attempts or 0) + 1
  q.bypass_side = ((q.bypass_side or 0) + 1) % 2
  local choices = dir_to_target and PERP_DIRS[dir_to_target]
  if choices then
    q.bypass_dir = choices[(q.bypass_side % 2) + 1]
    q.bypass_ticks = 10 -- bypass for 10 calls (~0.5s)
    e.walking_state = { walking = true, direction = q.bypass_dir }
  end
end

-- Her walking state this update, toward `dir_to_target` (nil: none).
function M.steer(cid, q, e, dir_to_target)
  if walk_clearing.mining_in_reach(q, e) then
    -- she mines the obstacle in her way, within her reach: she stands until it is
    -- down (one out of reach: she walks on toward it -- a first try stood 3400
    -- ticks by a tree she could not mine from there) (walking
    -- cancels the mining; the bypass walked her off sideways and the re-path led her
    -- along the forest's edge -- factorio-ai live_verify_forest_walk_2026_11_19:
    -- 37 trees cut, one tile gained in 3600 ticks); a mined obstacle is no stall
    e.walking_state = { walking = false }
    q.stuck_ticks = 0
    q.waypoint_stall_ticks = 0
    -- (the cycle after it falls is no stuck one: the stuck scan would take a tree
    -- beside her -- review: she cleared a ring round her at every stop)
    q.prev_pos = nil
  elseif (q.waypoint_stall_ticks or 0) >= WAYPOINT_STALL_REPATH_TICKS and q.path then
    repath(cid, q, e)
  elseif (q.bypass_ticks or 0) > 0 then
    continue_bypass(q, e)
  elseif (q.stuck_ticks or 0) >= 4 and (q.bypass_attempts or 0) < 4 then
    start_bypass(q, e, dir_to_target)
  else
    -- Normal movement toward target
    if dir_to_target then
      e.walking_state = { walking = true, direction = dir_to_target }
    end
  end
end

return M

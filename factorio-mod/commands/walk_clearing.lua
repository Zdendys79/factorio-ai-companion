-- Clearing the trees and rocks in her way while she walks (control.lua's walking
-- queues): which obstacle she mines (q.clearing_target), with the engine's own sustained
-- mining, how long before she leaves it, and the obstacles a path waypoint is flagged for.
-- A walk marked q.no_clearing (a combat flight: standing to mine among the units she flees kills
-- her) mines nothing: its stuck steps are the steering's bypass and re-path.
local u = require("commands.init")
local queues_core = require("commands.queues_core")
local inv_watch = require("commands.inventory_watch")
local obstacles = require("commands.walk_obstacles")

local M = {}

-- how far from the point a tile ahead of her an obstacle counts as in her way (a
-- big rock's centre lies ~1.5 tiles from where she stops at it)
local IN_WAY_R = 1.5
-- the longest she mines one obstacle on the way before she leaves it for this walk (a
-- tree takes ~66 ticks, a huge rock a few hundred; one that never comes down -- her
-- inventory full -- must not hold her: review)
local CLEAR_TARGET_MAX_TICKS = 900

-- Whether she stands mining the obstacle in her way, within her reach.
function M.mining_in_reach(q, e)
  return q.clearing_target
    and q.clearing_target.valid
    and e.mining_state.mining
    and e.selected == q.clearing_target
    and e.can_reach_entity(q.clearing_target)
end

-- The obstacle she mined is gone, or she walked away from it: the target is dropped.
local function drop_finished_target(q, e)
  if q.clearing_target and not q.clearing_target.valid then
    q.clearing_target = nil -- previous target is gone (fully mined, or otherwise removed)
    -- (the time spent on an obstacle that came down: the pool step's walk grace)
    q.clearing_ticks = (q.clearing_ticks or 0) + (q.clearing_pending or 0)
    q.clearing_pending = nil
    inv_watch.gained(e) -- (its wood or stone came into her inventory)
  end
  -- Stale-but-still-valid target guard (cubic-dev-ai bot, 2026-07-05): a target only
  -- ever got cleared above when the ENTITY itself became invalid -- not when the
  -- companion simply walked away from it (e.g. redirected to a new q.target, or
  -- follow_player moved elsewhere). Factorio's engine auto-cancels mining_state.mining
  -- once the selected entity is out of reach, but q.clearing_target itself stayed set
  -- (still a valid entity, just distant) -- and since ALL new-target acquisition below
  -- is gated by `if not q.clearing_target`, a stale distant target would silently block
  -- the reach=2 AND the radius=4 stuck-fallback scans from EVER picking a new, genuinely
  -- nearby obstacle again, for as long as this walking_queue entry lives (which can be
  -- indefinitely in follow_player mode). 6 tiles = a bit more than the widest radius
  -- (4) either scan below can acquire a target from, so this only fires once the
  -- companion has clearly moved on, not from ordinary approach jitter at the boundary.
  if q.clearing_target and u.distance(e.position, q.clearing_target.position) > 6 then
    q.clearing_target = nil
    q.clearing_pending = nil -- (left standing: no progress, no grace)
  end
end

-- The obstacle right in her way becomes her clearing target.
local function pick_target_ahead(q, e)
  if q.clearing_target then
    return
  end
  -- radius=2, not a literal 1 (2026-07-05, live-tested): collision keeps the
  -- companion's CENTER measurably farther than 1 tile from a big/huge-rock's
  -- CENTER (their collision box extends to ~1-1.5 tiles from center, confirmed via
  -- prototypes.entity[...].collision_box) -- the companion stably parks at ~1.6
  -- tiles away, which IS "right next to it" in any visual/practical sense, just not
  -- within a literal radius=1 sample from center-to-center. radius=2 matches the
  -- SAME threshold this function already uses elsewhere for "arrived" (dist<2), and
  -- still only ever catches things genuinely adjacent (trees have a much smaller
  -- ~0.4-tile collision box and stop even closer).
  -- (only one in her way: a tree beside the path is passed -- Zdendys: she clears
  -- what is in her way; stuck, the radius-4 scan below takes any near one)
  local ahead = obstacles.minable_ahead(
    e,
    q,
    obstacles.find_clearable_obstacles(e.surface, e.position, 2),
    e.position,
    obstacles.walk_heading(q),
    IN_WAY_R
  )
  if ahead then
    q.clearing_target = ahead
  end
end

-- The time she mines her target is counted; past CLEAR_TARGET_MAX_TICKS it is left.
local function time_target(q, e)
  if not q.clearing_target then
    return
  end
  -- (the time she mines an obstacle on the way is progress, not a stall: a pool
  -- step's walk deadline is moved on by it once the obstacle is down -- an
  -- obstacle that never comes down gives no grace; task_pool.lua; factorio-ai
  -- smoke_full_1119i: a 130-tile walk through forest took 2763 ticks, past its
  -- 25 ticks a tile)
  q.clearing_pending = (q.clearing_pending or 0) + 5
  if q.clearing_pending > CLEAR_TARGET_MAX_TICKS then
    -- it does not come down: left for this walk, no grace for it (logged)
    q.clear_skip = q.clear_skip or {}
    q.clear_skip[queues_core.tile_key(q.clearing_target.position)] = true
    u.log_error(
      string.format(
        "walk: %s at (%.1f,%.1f) not down after %d ticks of " .. "mining -- left, the walk goes on",
        q.clearing_target.name,
        q.clearing_target.position.x,
        q.clearing_target.position.y,
        q.clearing_pending
      ),
      "walk_clearing"
    )
    q.clearing_target, q.clearing_pending = nil, nil
    e.mining_state = { mining = false }
  end
end

-- She mines her target: selected, and the engine's mining set once.
local function mine_target(q, e)
  if not q.clearing_target then
    return
  end
  if e.selected ~= q.clearing_target then
    e.selected = q.clearing_target
  end
  if not e.mining_state.mining then
    e.mining_state = { mining = true, position = q.clearing_target.position }
  end
end

-- Proactive reach=1 clearing (2026-07-05, Zdendys): "whenever the companion
-- encounters a decorative rock (an entity, not an ore deposit), or any tree
-- (within reach 1 of the character), it mines it" -- ANY tree or decorative rock
-- within reach=1 gets mined on
-- sight, regardless of whether the companion is stuck, still approaching, or has
-- just arrived. MUST run unconditionally BEFORE the dist<2 arrival check below, not
-- inside the still-approaching `else` branch: live-testing found the two states race
-- -- a target whose collision box keeps the companion within [1, 2) tiles (e.g. a
-- big-rock placed as the destination itself) satisfies "arrived" (dist<2) on the very
-- tick it FIRST comes within reach=1, so a check placed only in the "still walking"
-- branch never runs at all for that tick (arrival short-circuits into the `if` branch
-- and removes the queue entry before the `else`'s clearing logic is ever reached).
--
-- NATIVE sustained mining (2026-07-05, Zdendys: "to je zakladni pozadavek jakehokoli
-- mininguu, to mod nevi?" -- correctly called out): a big-rock's mining_time is real
-- (tens of ticks or more, same as a player holding the mine button) -- a single
-- scripted `entity.mine{}` call does NOT model that gradual progress and simply fails
-- silently on anything with non-trivial mining_time. Reusing the EXACT pattern already
-- proven for ore/resource harvesting elsewhere in this mod (queues.lua's
-- start_mining_next/tick_harvest_queues): set `selected` + `mining_state={mining=true,
-- position=...}` and let the GAME ENGINE run the real mining cycle -- same speed,
-- animation, extraction as a real player. `q.clearing_target` tracks which entity is
-- currently being sustained-mined so mining_state is only ever ASSIGNED once per
-- target: re-assigning it every cycle (every 5 ticks here) would restart the engine's
-- mining_time countdown from zero every time and it would NEVER complete (the exact
-- "re-setting mining_state every tick" bug already caught and fixed in
-- tick_gather_queues, 2026-07-03).
function M.tick(q, e)
  if q.no_clearing then
    return -- (a walk that must not stop: a combat flight is never held by a tree)
  end
  drop_finished_target(q, e)
  pick_target_ahead(q, e)
  time_target(q, e)
  mine_target(q, e)
end

-- A flagged waypoint's blocker found: she mines it now (logged).
local function clear_blocker(cid, q, e, goal, blocker)
  q.clearing_target = blocker
  e.selected = blocker
  e.mining_state = { mining = true, position = blocker.position }
  -- Positive-path diagnostic (task #49, 2026-07-09): without this, a run
  -- where the flag fires AND gets successfully cleared looks IDENTICAL to a
  -- run where it never fired at all (both show 0 walk_path_* log entries) --
  -- logged so live verification can actually distinguish "never triggered"
  -- from "triggered and this fix handled it".
  u.log_error(
    string.format(
      "walking path for companion %d needs_destroy_to_reach at (%.1f,%.1f) -- found %s, clearing it now",
      cid,
      goal.x,
      goal.y,
      blocker.name
    ),
    "walk_path_clearing"
  )
end

-- A flagged waypoint with no mineable blocker: the spot is marked for this walk (logged).
local function mark_unclearable(cid, q, e, goal, spot)
  -- Flagged but no mineable tree/rock found there -- most likely a cliff,
  -- which needs cliff-explosives (a separate mechanic, not handled here).
  -- Logged distinctly so this stays a visible, trackable case instead of
  -- silently stalling with no diagnostic trail.
  q.unclearable = q.unclearable or {}
  q.unclearable[spot] = true
  -- when and where she stood at the first such spot: the task pool's walk
  -- fails after WALK_BLOCKED_TICKS with no progress (task_pool.lua walk_blocked)
  if not q.unclearable_since then
    q.unclearable_since = game.tick
    q.unclearable_pos = { x = e.position.x, y = e.position.y }
  end
  u.log_error(
    string.format(
      "walking path for companion %d needs_destroy_to_reach at (%.1f,%.1f) but "
        .. "no mineable tree/rock found there -- likely a cliff (needs explosives, "
        .. "not yet handled)",
      cid,
      goal.x,
      goal.y
    ),
    "walk_path_unclearable"
  )
end

-- Proactively clear a FLAGGED waypoint's obstacle (task #49, 2026-07-09):
-- needs_destroy_to_reach was stored on q.path entries since this was written
-- but never consulted anywhere -- confirmed live (test_walk_stuck_diag.py)
-- that the pathfinder DOES set this flag in real play. The generic reach=2/4
-- stuck-clearing above only searches near the CHARACTER's current position,
-- which may never trigger if the flagged waypoint is still several tiles
-- ahead and the character isn't yet "stuck" by the moved<0.3 measure -- search
-- right at the WAYPOINT instead, so a mineable tree/rock blocking it gets
-- targeted before the character ever walks into it.
-- a spot found without a mineable blocker (a cliff) is searched and logged once
-- a walk: this runs every update while she heads for the waypoint, and a re-path
-- flags the same spot again (nil-safe: q.unclearable is made on first use)
function M.flagged_waypoint(cid, q, e, goal)
  local spot = q.path[q.path_idx].needs_destroy_to_reach
    and string.format("%d,%d", math.floor(goal.x), math.floor(goal.y))
  if spot and not q.clearing_target and not (q.unclearable and q.unclearable[spot]) then
    local nearby = obstacles.find_clearable_obstacles(e.surface, goal, 2)
    local blocker = obstacles.minable_ahead(e, q, nearby, goal, nil, nil)
    if blocker then
      clear_blocker(cid, q, e, goal, blocker)
    else
      mark_unclearable(cid, q, e, goal, spot)
    end
  end
end

-- Stuck AND nothing within reach=1 to sustained-mine (the block above already
-- covers the common case): the actual blocker may be slightly farther away than
-- reach=1 (a wider obstacle's collision edge, or simply not centered under the
-- reach=1 sample point) -- widen the search to radius=4 and target it via the SAME
-- q.clearing_target + mining_state mechanism (not a separate one-shot entity.mine{}
-- -- same reasoning as above: mining_time is real, one-shot calls fail silently).
function M.stuck_scan(q, e, moved)
  if moved < 0.3 and not q.clearing_target and not q.no_clearing then
    local nearby = obstacles.find_clearable_obstacles(e.surface, e.position, 4)
    local near = obstacles.minable_ahead(e, q, nearby, e.position, obstacles.walk_heading(q), nil)
    if near then
      q.clearing_target = near
      e.selected = near
      e.mining_state = { mining = true, position = near.position }
    end
  end
end

return M

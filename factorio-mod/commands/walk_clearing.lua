-- Clearing the trees and rocks in her way while she walks (control.lua's walking
-- queues): which obstacle she mines (q.clearing_target) by the one mining act (felling.mine, its
-- clock in q.clearing_clock), which she leaves for this walk, and the obstacles a path waypoint is
-- flagged for.
-- A walk marked q.no_clearing (a combat flight: standing to mine among the units she flees kills
-- her) mines nothing: its stuck steps are the steering's bypass and re-path.
local u = require("commands.init")
local queues_core = require("commands.queues_core")
local felling = require("commands.felling")
local obstacles = require("commands.walk_obstacles")

local M = {}

-- how far from the point a tile ahead of her an obstacle counts as in her way (a
-- big rock's centre lies ~1.5 tiles from where she stops at it)
local IN_WAY_R = 1.5

-- Whether she stands mining the obstacle in her way, within her reach.
function M.mining_in_reach(q, e)
  return q.clearing_target
    and q.clearing_target.valid
    and e.mining_state.mining
    and e.selected == q.clearing_target
    and e.can_reach_entity(q.clearing_target)
end

-- She mines no obstacle any more: none is her target.
local function drop_target(q)
  q.clearing_target, q.clearing_clock = nil, nil
end

-- The obstacle she mined is gone, or she walked away from it: the target is dropped.
local function drop_finished_target(q, e)
  if q.clearing_target and not q.clearing_target.valid then
    -- (the time she mined an obstacle that came down is progress, not a stall: a pool step's walk
    -- deadline is moved on by it -- u.walk_grace; one left standing gives no grace)
    local since = q.clearing_clock and q.clearing_clock.since or game.tick
    q.clearing_ticks = (q.clearing_ticks or 0) + game.tick - since
    drop_target(q) -- (fully mined, or otherwise removed)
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
    drop_target(q)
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

-- `obstacle` is the one she mines on her way: one cycle of it (felling.mine). One that does not
-- come down is left for this walk (logged); one her inventory does not take is dropped, and
-- walk_obstacles.minable_ahead passes it with its reason and asks for the room.
local function mine(cid, q, e, obstacle)
  q.clearing_target, q.clearing_clock = obstacle, q.clearing_clock or {}
  local answer = felling.mine(cid, e, q.clearing_clock, obstacle)
  if answer == "mining" then
    return
  end
  if answer == "spent" then
    q.clear_skip = q.clear_skip or {}
    q.clear_skip[queues_core.tile_key(obstacle.position)] = true
    u.log_error(
      string.format(
        "walk: %s at (%.1f,%.1f) not down after %d ticks of mining -- left, the walk goes on",
        obstacle.name,
        obstacle.position.x,
        obstacle.position.y,
        game.tick - q.clearing_clock.since
      ),
      "walk_clearing"
    )
  end
  drop_target(q)
end

-- One update of a walk's clearing (Zdendys: any tree or rock she meets, within reach of her, she
-- mines): stuck, walking or just arrived alike -- so it runs before the walk's arrival is judged:
-- an obstacle on the goal itself keeps her at arrival's distance and would never come down.
function M.tick(cid, q, e)
  if q.no_clearing then
    return -- (a walk that must not stop: a combat flight is never held by a tree)
  end
  drop_finished_target(q, e)
  pick_target_ahead(q, e)
  if q.clearing_target then
    mine(cid, q, e, q.clearing_target)
  end
end

-- A flagged waypoint's blocker found: she mines it now (logged).
local function clear_blocker(cid, q, e, goal, blocker)
  mine(cid, q, e, blocker)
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

-- The names of `list`, each once.
local function names_of(list)
  local names, seen = {}, {}
  for _, e in ipairs(list) do
    if not seen[e.name] then
      seen[e.name] = true
      names[#names + 1] = e.name
    end
  end
  return table.concat(names, ", ")
end

-- A flagged waypoint with nothing to mine: the spot is marked for this walk and what blocks it (`standing`)
-- told by name; when it is free again -- mined, picked up or walked off since the route was planned -- her
-- walk goes on as usual.
local function mark_unclearable(cid, q, e, goal, spot, standing)
  q.unclearable = q.unclearable or {}
  q.unclearable[spot] = true
  -- when and where she stood at the first such spot: the task pool's walk
  -- fails after WALK_BLOCKED_TICKS with no progress (task_pool.lua walk_blocked)
  if not q.unclearable_since then
    q.unclearable_since = game.tick
    q.unclearable_pos = { x = e.position.x, y = e.position.y }
  end
  if #standing == 0 then
    u.log_error("nothing stands any more where her route was to be cut through", "walk_free_again")
    return
  end
  local text = "the route of companion %d leads through (%.1f,%.1f), where nothing she mines on her way "
    .. "stands but: %s"
  u.log_error(string.format(text, cid, goal.x, goal.y, names_of(standing)), "walk_path_unclearable")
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
-- (`blockers`: what blocks her round a point -- walk_waypoints.blockers)
function M.flagged_waypoint(cid, q, e, goal, blockers)
  if q.no_clearing then
    return
  end
  local spot = q.path[q.path_idx].needs_destroy_to_reach
    and string.format("%d,%d", math.floor(goal.x), math.floor(goal.y))
  if spot and not q.clearing_target and not (q.unclearable and q.unclearable[spot]) then
    local nearby = obstacles.find_clearable_obstacles(e.surface, goal, 2)
    local blocker = obstacles.minable_ahead(e, q, nearby, goal, nil, nil)
    if blocker then
      clear_blocker(cid, q, e, goal, blocker)
    else
      mark_unclearable(cid, q, e, goal, spot, blockers(e, goal, 1))
    end
  end
end

-- Stuck with no obstacle right in her way: what holds her may stand a little farther off (a wide
-- rock's edge), so the nearest one within 4 tiles becomes her target.
function M.stuck_scan(cid, q, e, moved)
  if moved < 0.3 and not q.clearing_target and not q.no_clearing then
    local nearby = obstacles.find_clearable_obstacles(e.surface, e.position, 4)
    local near = obstacles.minable_ahead(e, q, nearby, e.position, obstacles.walk_heading(q), nil)
    if near then
      mine(cid, q, e, near)
    end
  end
end

return M

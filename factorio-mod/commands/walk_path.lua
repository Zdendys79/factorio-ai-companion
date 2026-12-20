-- The game pathfinder's route for her walk (control.lua's walking queues): the request
-- (from a dry start), its result taken into the queue (q.path), and the wait for the
-- walk's first route.
local u = require("commands.init")

local M = {}

-- The pathfinder's goal tolerance for a walk whose first request found NO PATH: a target
-- boxed in by a machine cell (an enclosed grass tile) has no open tile within the usual 2,
-- the walk then fell back to a straight line with no route round water or cliffs. One
-- wider request (once per walk) ends the route at the cell's edge instead.
local PATH_WIDE_RADIUS = 6

-- The path's START: her own position, unless her collision box overlaps a tile that
-- blocks characters (the "player" collision layer: water, out-of-map, ...). Live
-- RARE-WALK-01 (factorio-ai data/smoke_fixes_20261106_1025.log): she ended on the power
-- plant's shore with her box 0.12 tiles into the water row; every request from there
-- returned NO PATH, and the bypass only shuffled her along the shore, for ~400k ticks.
-- Then the path starts at the nearest free position, at most 2 tiles away, and the
-- queue is marked (q.start_shifted) so the walker goes onto that start first instead of
-- skipping it as "near" (independent review).
-- The character's own collision is transition-aware (she can stand with her box a bit
-- into a shore tile), the pathfinder's is not, so the shifted start is a TILE CENTRE
-- (force_to_tile_center): her box then lies inside one land tile, checked dry before it
-- is used (independent review: a transition-aware free spot can still be "wet").
-- The same when the centre of her tile is taken by an entity (u.own_tile_taken): squeezed
-- into a gap between two entities her box fits, yet the pathfinder answered NO PATH from
-- there for every walk.
-- Returns: the start position, and why it was shifted ("wet" / "taken"), or nil.
local function walk_start(e)
  local p = e.position
  -- her own box exactly (half 0.2): a margin would shift starts that are merely near water
  local reason = u.char_spot_blocked(e.surface, p, 0.2) and "wet" or (u.own_tile_taken(e) and "taken")
  if not reason then
    return p, nil
  end
  local free = u.dry_char_spot(e.surface, p, 2, e)
  if not free then
    -- (a taken centre with no free one near: the pathfinder may still find her way -- only
    -- a wet start with no dry one is a fault)
    if reason == "wet" then
      u.log_error(
        string.format(
          "walk start (%.2f,%.2f) overlaps a blocking tile and no dry "
            .. "tile centre within 2 -- path from her position",
          p.x,
          p.y
        ),
        "walk_start_wet"
      )
    end
    return p, nil
  end
  u.log_error(
    string.format(
      "walk start (%.2f,%.2f) %s -- path from the free tile centre (%.1f,%.1f)",
      p.x,
      p.y,
      reason == "wet" and "overlaps a blocking tile" or "stands on a taken tile centre",
      free.x,
      free.y
    ),
    "walk_start_shifted"
  )
  return free, reason
end

-- Ask the game pathfinder for a route to q.target that goes AROUND large obstacles
-- (water, cliffs) -- the straight-line + perpendicular bypass only clears small
-- stuff (trees/rocks) and cannot navigate around a lake. Result arrives async via
-- on_script_path_request_finished and is stored as q.path (list of waypoints).
local function request_walk_path(cid, q, e)
  local proto = prototypes.entity["character"]
  local ok, id = pcall(function()
    local start, shifted = walk_start(e)
    q.start_shifted = shifted or nil
    q.start_prev_dist = nil
    return e.surface.request_path {
      bounding_box = proto.collision_box,
      collision_mask = proto.collision_mask,
      start = start,
      goal = q.target,
      force = e.force,
      radius = q.path_radius or 2,
      can_open_gates = true,
      -- CRITICAL: ignore the companion itself, otherwise its own collision box makes
      -- the START position collide -> pathfinder returns nil (no path) every time.
      entity_to_ignore = e,
      pathfind_flags = { cache = false, low_priority = false },
    }
  end)
  if ok and id then
    storage.path_requests[id] = cid
    q.path_req_id = id
    q.path_pending = true
    q.path_req_tick = game.tick
  else
    -- API/call failed -> fall back to straight-line; retry later. Logged: a broken
    -- argument would otherwise silently turn pathfinding off everywhere (review)
    if not ok then
      u.log_error(
        "walk path request for companion " .. cid .. " raised: " .. tostring(id),
        "walk_path_request_error"
      )
    end
    q.path_failed_tick = game.tick
  end
end

-- the task pool's walk to a step: its deadline was set from the straight distance;
-- a route round a lake is longer -- the deadline grows to the route's length (25
-- ticks a tile, as u.approach_deadline), never shrinks (factorio-ai: a smoke's
-- upkeep walks timed out 63 and 103 tiles from their targets). Only by the walk's
-- FIRST route (route_extend, set at the walk's start): a stuck walk re-paths every
-- ~150 ticks, and each later route would push the deadline out again -- a walk
-- that never ends (review)
local function extend_step_deadline(cid, path)
  local active = storage.active_step and storage.active_step[cid]
  if active and active.state == "walking" and active.approach_deadline and active.route_extend then
    active.route_extend = nil
    local len, prev = 0, path[1].position
    for i = 2, #path do
      local p = path[i].position
      len = len + u.distance(prev, p)
      prev = p
    end
    local by_route = game.tick + math.max(1800, math.floor(len * 25))
    if by_route > active.approach_deadline then
      active.approach_deadline = by_route
    end
  end
end

-- DIAGNOSTIC (task #49, 2026-07-09): needs_destroy_to_reach is stored above but was
-- NEVER consulted anywhere in process_walking_queues -- if the pathfinder's route
-- requires destroying something (a rock too big for the generic radius=2/4
-- tree/rock scan, or a cliff, which needs explosives rather than mining_state) at a
-- waypoint, the mod would just aim at that waypoint's position forever with no code
-- path to act on it. Logging (not yet fixing) to confirm/refute this live before
-- writing a fix, per this project's own mandatory live-verify-before-fixing rule.
local function log_needs_destroy(cid, path)
  for _, wp in ipairs(path) do
    if wp.needs_destroy_to_reach then
      u.log_error(
        string.format(
          "walking path for companion %d needs_destroy_to_reach near (%.1f,%.1f) -- "
            .. "NOT currently acted on, character will likely get stuck here",
          cid,
          wp.position.x,
          wp.position.y
        ),
        "walk_path_needs_destroy"
      )
      break
    end
  end
end

-- A route found: it becomes the walk's path.
local function take_route(cid, q, path)
  q.path = path -- array of {position=, needs_destroy_to_reach=}
  q.path_idx = 1
  extend_step_deadline(cid, path)
  log_needs_destroy(cid, path)
end

-- No route found: one wide retry first, then the walk falls back to a straight line.
local function no_route(cid, q, ev)
  q.path = nil -- no route found / try later -> straight-line fallback
  q.path_failed_tick = game.tick
  if not q.path_radius then
    -- boxed-in target: one request with a wide goal tolerance, at once (no cooldown),
    -- before the walk counts as having no path
    q.path_radius = PATH_WIDE_RADIUS
    q.path_failed_tick = nil
    return
  end
  -- the pathfinder's verdict, even with the wide goal tolerance: no route to the
  -- target (not a "try again later" of a busy pathfinder) -- a gather judges its tile
  -- unreachable by it (queues_gather)
  if not ev.try_again_later then
    q.no_path_tick = game.tick
  end
  -- DIAGNOSTIC (task #49, 2026-07-09): distinguishes "pathfinder genuinely found no
  -- route" (this branch) from "needs to destroy something" (above) and from "still
  -- pending" -- the three collapse into identical straight-line+bypass behavior today,
  -- but have very different real causes/fixes.
  u.log_error(
    string.format(
      "walking path request for companion %d returned NO PATH (target=(%.1f,%.1f))",
      cid,
      q.target and q.target.x or -1,
      q.target and q.target.y or -1
    ),
    "walk_path_no_path"
  )
end

-- The on_script_path_request_finished handler: the result of her walk's own latest
-- request taken into the walking queue.
function M.on_path_finished(ev)
  local cid = storage.path_requests and storage.path_requests[ev.id]
  if not cid then
    return
  end
  storage.path_requests[ev.id] = nil
  local q = storage.walking_queues and storage.walking_queues[cid]
  if not q then
    return
  end
  -- only the queue's own latest request (independent review): a result of a request
  -- made for a replaced queue, or one re-issued after the 600-tick timeout, would
  -- otherwise become this queue's path (an old target, a wrong shifted start) or end
  -- its wait for the first route. A queue without the id accepts a result only while it
  -- waits for one (a queue from an older mod version); a fresh queue that has not
  -- asked yet takes none (second review).
  if q.path_req_id ~= ev.id and (q.path_req_id or not q.path_pending) then
    return
  end
  q.path_pending = false
  if ev.path and #ev.path > 0 then
    take_route(cid, q, ev.path)
  else
    no_route(cid, q, ev)
  end
end

-- The route request of a walk not yet at its target; true while she waits (standing)
-- for the walk's first route -- never on a walk that moves at once (q.moves_at_once).
function M.waits_for_route(cid, q, e)
  -- Pathfind around big obstacles (water/cliffs): request a route once per
  -- target, then steer toward the current WAYPOINT instead of straight at the
  -- final goal. Falls back to straight-line below while no route is available.
  -- timeout a stuck pending request: if the finished-event never arrives (e.g. the
  -- request id was lost across save/load), reset so pathfinding isn't disabled forever.
  if q.path_pending and q.path_req_tick and (game.tick - q.path_req_tick) > 600 then
    q.path_pending = false
    q.path_failed_tick = game.tick
  end
  if not q.follow_player and not q.path and not q.path_pending then
    local cooling = q.path_failed_tick and (game.tick - q.path_failed_tick) < 180
    if not cooling then
      request_walk_path(cid, q, e)
    end
  end
  -- Wait for the FIRST pathfind result before moving at all (2026-07-16, Zdendys:
  -- "mel by pockat na dorazeni trasy od pathfinderu" -- a small-peninsula/dead-end
  -- scenario: straight-line steering toward q.target while the smarter route is
  -- STILL being computed could walk the companion onto a dead-end peninsula
  -- jutting into water BEFORE the real detour around it is even known, since
  -- q.path is nil the whole time a request is pending -- goal would otherwise
  -- fall through to the plain q.target below and steer straight at it). Only
  -- gates the FIRST-ever pathfind for this target (path_pending true AND no path
  -- decided EITHER way yet) -- once path_pending resolves (a real route, OR a
  -- confirmed "no path found" -- see on_script_path_request_finished), normal
  -- waypoint-following/straight-line-fallback logic below runs exactly as
  -- before, unchanged. Applies to EVERY walk (task-pool steps, start_build's own
  -- approach walk, follow_player is naturally excluded since it never sets
  -- path_pending at all), not just fac_move_to's giveup_enabled ones -- this is
  -- a general correctness fix, not scoped to the fast-giveup feature above.
  -- (Zdendys separately asked whether the NEXT target's path could be
  -- precomputed while still finishing the CURRENT one, hiding this wait
  -- entirely -- not implemented here: this project's Python side has no
  -- forward-looking queue of upcoming movement targets today, each go_to() is
  -- issued one at a time and Python doesn't know/decide its next destination
  -- until the current call returns, so there is no "next target" to precompute
  -- against yet. A real architectural change, not part of this fix.)
  -- (a flight's leg moves at once, straight on its checked way while its route is found: standing
  -- in the reach of what she flees from kills her -- combat_loop's leg)
  if q.path_pending and not q.path and not q.moves_at_once then
    e.walking_state = { walking = false }
    return true
  end
  return false
end

return M

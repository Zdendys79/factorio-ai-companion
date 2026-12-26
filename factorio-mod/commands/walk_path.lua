-- The game pathfinder's route for her walk (walk_tick.lua): the request
-- (from a dry start), its result taken into the queue (q.path), the wait for the
-- walk's first route, and the one answer whether there is no route at all (no_route: every job
-- that waits for a walk asks it -- a place no way leads to is given up with that cause, not
-- walked at in a straight line until its deadline) and what is at fault: the place, a waypoint of
-- her way round to it, or where she stands.
-- q.route_wait: the ticks from the walk's first request (q.route_asked) to the first answer, one lost
-- on the way counted in; q.route_answer: that answer -- "found", "none" (no route) or "later" (the
-- pathfinder was busy: try again) -- (a flight's are told: combat_flight_check.route_told).
-- q.fresh_route: another route is wanted while she still walks the old one (ask_fresh); q.put_off: the
-- last request was put off.
-- storage.no_route_since[cid] = {x, y, apart}: the first place she found no route to since her last
-- route, and whether a place apart from it had none either.
local u = require("commands.init")
local faults = require("commands.faults")
local walks = require("commands.walk")
local step_cause = require("commands.step_cause")

local M = {}

-- The pathfinder's goal tolerance for a walk whose first request found NO PATH: a target
-- boxed in by a machine cell (an enclosed grass tile) has no open tile within the usual 2,
-- the walk then fell back to a straight line with no route round water or cliffs. One
-- wider request (once per walk) ends the route at the cell's edge instead.
local PATH_WIDE_RADIUS = 6

-- ticks until another request: after the pathfinder found none; after it put the request off, which is
-- no verdict (far under a flight's stall: every tick without a route she runs blind)
local MISS_TICKS = 180
local ANSWER_TICKS = 600 -- a request with no answer so long is lost (a save loaded since): asked again
local PUT_OFF_TICKS = 15

-- the pathfinder's verdicts in a row (each after the wide request) that make a place one no route
-- leads to: one alone may be the fault of where she stood (a shore, a tight gap)
local NO_ROUTE_VERDICTS = 2
-- this many tiles nearer to the target than at the last verdict, she stands at a new start: its
-- verdict is a first one again (the straight way may still bring her within the work's reach)
local NEW_START_TILES = 5
-- two places farther apart than this are not one goal (each request ends within PATH_WIDE_RADIUS):
-- no route to either blames where she stands
local APART_TILES = 2 * PATH_WIDE_RADIUS
-- the start of a reason that is no fault of the place she was sent to
local STUCK_ON_WAY = "stuck on the way: "

-- Whether a route of the walk `q` led her back already from where she stands now (`p`), to a free tile
-- `free` farther from its goal than she is, and she came here again: no way on leads from there. The
-- pathfinder then judges the spot itself, and its verdict counts (no_route). q.back_from: the spot of a
-- request with such a start; q.led_back: that of the last one a route was found for (take_route).
local function led_back(q, p, free)
  if u.distance(free, q.target) <= u.distance(p, q.target) then
    return false
  end
  if q.led_back and u.distance(q.led_back, p) <= u.ARRIVE then
    return true
  end
  q.back_from = { x = p.x, y = p.y }
  return false
end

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
-- Not so a second time from the same spot when that free tile lies farther from the goal
-- (led_back): led back to it and out again to where she stood, she would go to and fro for ever.
-- Returns: the start position, and why it was shifted ("wet" / "taken"), or nil.
local function walk_start(q, e)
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
  if led_back(q, p, free) then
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
-- on_script_path_request_finished and is stored as q.path (list of waypoints). A request the engine
-- refuses is told: a broken argument would turn pathfinding off everywhere.
local function request_walk_path(cid, q, e)
  local proto = prototypes.entity["character"]
  local what = "walk path request for companion " .. cid
  local ok, id = faults.try("walk_path_request", what, function()
    q.back_from = nil
    local start, shifted = walk_start(q, e)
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
    q.route_asked = q.route_asked or game.tick
  else
    -- (straight on meanwhile, asked again after its pause)
    if ok then
      u.log_error(what .. ": the pathfinder took none", "walk_path_request")
    end
    q.path_failed_tick = game.tick
  end
end

-- The walk `q` leads `tiles` farther than its setter bounded it by: its grace (init.lua walk_grace)
-- grows by the ticks of that.
function M.lengthen(q, tiles)
  q.route_ticks = (q.route_ticks or 0) + math.floor(math.max(0, tiles) * u.APPROACH_TICKS_PER_TILE)
end

-- Why: whoever set the walk bounded it by the straight way; a route round a lake is longer, and
-- its walk would be called late. What: the ticks the leg's route takes beyond its straight way
-- added to the walk's grace (init.lua walk_grace), by the leg's FIRST route only -- a stuck walk
-- asks again and again, and each later route would push its deadline out for ever.
local function note_route_ticks(q, path)
  if q.route_counted then
    return
  end
  q.route_counted = true
  local length, prev = 0, path[1].position
  for i = 2, #path do
    length = length + u.distance(prev, path[i].position)
    prev = path[i].position
  end
  M.lengthen(q, length - u.distance(path[1].position, q.target))
end

-- How often a route leads through something to be mined first, counted: walk_clearing.lua mines it.
local function log_needs_destroy(cid, path)
  for _, wp in ipairs(path) do
    if wp.needs_destroy_to_reach then
      u.log_error(
        string.format(
          "the route of companion %d leads through something to mine near (%.1f,%.1f)",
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

-- Why: a walk that moves at once has left the place its route starts from by the time the route is
-- found; sent to that start she runs back, at whatever she flees from. What: the index of the route's
-- waypoint she goes on from: past the start only while the next one is no farther from her -- never the
-- nearest of the whole route, which may lie behind what the route leads round.
local function first_waypoint(cid, q, path)
  local c = q.moves_at_once and not q.start_shifted and u.get_companion(cid)
  if not c then
    return 1
  end
  local p = c.entity.position
  local index, gap = 1, u.distance(p, path[1].position)
  for i = 2, #path do
    local next_gap = u.distance(p, path[i].position)
    if next_gap > gap then
      break
    end
    index, gap = i, next_gap
  end
  return index
end

-- A route found: it becomes the walk's path, its first waypoint measured afresh; a sidestep of a walk
-- that moves at once ends, for the route leads round what it was begun at.
local function take_route(cid, q, path)
  q.path = path -- array of {position=, needs_destroy_to_reach=}
  q.path_idx = first_waypoint(cid, q, path)
  q.last_path_idx, q.waypoint_gap, q.fresh_route = nil, nil, nil
  q.led_back = q.back_from or q.led_back
  if q.moves_at_once then
    q.stuck_ticks, q.bypass_ticks = 0, 0
  end
  q.no_path_tick, q.no_path_run, q.no_path_left, q.no_path_felled, q.shut_in = nil, nil, nil, nil, nil
  if storage.no_route_since then
    storage.no_route_since[cid] = nil
  end
  note_route_ticks(q, path)
  log_needs_destroy(cid, path)
end

-- Why: one place with no route may be the place's fault, two apart from each other with no route
-- found between them are hers -- shut in, she would condemn every place she is sent to. What:
-- whether her walk `q` is the second such (no_route_since), its verdict noted.
local function shut_in(cid, q)
  storage.no_route_since = storage.no_route_since or {}
  local first = storage.no_route_since[cid]
  if not first then
    storage.no_route_since[cid] = { x = q.target.x, y = q.target.y, apart = false }
    return false
  end
  first.apart = first.apart or u.distance(first, q.target) > APART_TILES
  return first.apart
end

-- Whether an obstacle on the way of the walk `q` came down since its last verdict, or is being mined:
-- she cuts her way to the place, and the next verdict is asked from new ground.
local function cuts_through(q)
  local felled = q.clearing_ticks or 0
  local cut = q.clearing_target ~= nil or felled > (q.no_path_felled or 0)
  q.no_path_felled = felled
  return cut
end

-- The pathfinder's final verdict on the walk from where she stands now: one more in a row, or the
-- first from a new start (NEW_START_TILES nearer, or through what she felled: cuts_through).
local function note_verdict(cid, q)
  q.no_path_tick = game.tick
  q.shut_in = shut_in(cid, q)
  local c = u.get_companion(cid)
  local left = c and q.target and u.distance(c.entity.position, q.target) or nil
  local nearer = left and q.no_path_left and left <= q.no_path_left - NEW_START_TILES
  local new_start = cuts_through(q) or nearer
  q.no_path_run = new_start and 1 or (q.no_path_run or 0) + 1
  q.no_path_left = left
end

-- Why her walk `q` leads nowhere, or nil: the pathfinder found no route to its target, with the
-- wide goal tolerance too, `verdicts` times in a row (default NO_ROUTE_VERDICTS) and none since.
-- @return string|nil why, string|nil what is at fault (step_cause.lua): PLACE ("no route: ..."), or -- the
--   place itself never judged, STUCK_ON_WAY -- WAYPOINT (one of her way round to it) or START (shut_in)
function M.no_route(q, verdicts)
  if not q or (q.no_path_run or 0) < (verdicts or NO_ROUTE_VERDICTS) then
    return nil
  end
  local none = string.format(
    "no route: the pathfinder found none to (%.1f,%.1f), %d time(s) in a row",
    q.target.x,
    q.target.y,
    q.no_path_run
  )
  if q.then_walk then
    local goal = walks.last(q).target
    local text = "%s%s -- a waypoint of her way round to (%.1f,%.1f)"
    return string.format(text, STUCK_ON_WAY, none, goal.x, goal.y), step_cause.WAYPOINT
  elseif q.shut_in then
    return STUCK_ON_WAY .. none .. ", nor to a place apart from it since her last route", step_cause.START
  end
  return none, step_cause.PLACE
end

-- One line of a request that brought no route: `why`, and what is asked next.
local function tell_miss(cid, q, why)
  local text = "[ai-companion] [walk] #%d no route tick=%d to (%.1f,%.1f) by=%s: %s"
  log(string.format(text, cid, game.tick, q.target.x, q.target.y, tostring(q.by), why))
end

-- The request put off by a busy pathfinder: the same one again in PUT_OFF_TICKS (told once in a row).
local function put_off(cid, q)
  if not q.put_off then
    tell_miss(cid, q, "the pathfinder was busy, asked again until it answers")
  end
  q.put_off, q.path_failed_tick = true, game.tick
end

-- No route found: one wide retry first; a route she walks meanwhile (ask_fresh) is kept, without one
-- the walk falls back to a straight line.
local function route_missed(cid, q)
  if not q.path_radius then
    -- boxed-in target: one request with a wide goal tolerance, at once (no cooldown),
    -- before the walk counts as having no path
    q.path_radius = PATH_WIDE_RADIUS
    q.path_failed_tick = nil
    tell_miss(cid, q, "none found, a wide goal asked")
    return
  end
  q.path_failed_tick = game.tick
  -- the pathfinder's verdict, even with the wide goal tolerance: no route to the target
  note_verdict(cid, q)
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

-- The answer to the walk's own request taken in: its first told apart (module header), a route walked,
-- a request put off or missed asked again.
local function take_answer(cid, q, ev)
  local found = ev.path ~= nil and #ev.path > 0
  if q.route_asked and not q.route_wait then
    q.route_wait = game.tick - q.route_asked
    q.route_answer = found and "found" or (ev.try_again_later and "later" or "none")
  end
  if not found and ev.try_again_later then
    put_off(cid, q)
    return
  end
  q.put_off = nil
  if found then
    take_route(cid, q, ev.path)
  else
    route_missed(cid, q)
  end
end

-- The on_script_path_request_finished handler: the result of her walk's own latest
-- request taken into the walking queue.
function M.on_path_finished(ev)
  local cid = storage.path_requests and storage.path_requests[ev.id]
  if not cid then
    return
  end
  storage.path_requests[ev.id] = nil
  local q = walks.get(cid)
  if not q then
    return
  end
  -- only the queue's own latest request (independent review): a result of a request
  -- made for a replaced queue, or one re-issued after the 600-tick timeout, would
  -- otherwise become this queue's path (an old target, a wrong shifted start) or end
  -- its wait for the first route; a fresh queue that has not asked yet takes none.
  if q.path_req_id ~= ev.id then
    return
  end
  q.path_pending = false
  take_answer(cid, q, ev)
end

-- A fresh route asked from where she stands for a walk whose route leads her no farther: at once,
-- whatever an earlier miss, the old one walked on until it is found.
function M.ask_fresh(cid, q, e)
  q.fresh_route, q.path_failed_tick = true, nil
  M.waits_for_route(cid, q, e)
end

-- The route request of a walk not yet at its target; true while she waits (standing)
-- for the walk's first route -- never on a walk that moves at once (q.moves_at_once).
function M.waits_for_route(cid, q, e)
  -- Pathfind around big obstacles (water/cliffs): request a route once per
  -- target, then steer toward the current WAYPOINT instead of straight at the
  -- final goal. Falls back to straight-line below while no route is available.
  -- timeout a stuck pending request: if the finished-event never arrives (e.g. the
  -- request id was lost across save/load), reset so pathfinding isn't disabled forever.
  if q.path_pending and q.path_req_tick and (game.tick - q.path_req_tick) > ANSWER_TICKS then
    local text = "walk path request for companion %d unanswered for %d ticks, asked again"
    u.log_error(string.format(text, cid, ANSWER_TICKS), "walk_path_request")
    q.path_pending = false
    q.path_failed_tick = game.tick
  end
  if not q.follow_player and (not q.path or q.fresh_route) and not q.path_pending then
    local pause = q.put_off and PUT_OFF_TICKS or MISS_TICKS
    local cooling = q.path_failed_tick and (game.tick - q.path_failed_tick) < pause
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
    walks.still(e)
    return true
  end
  return false
end

return M

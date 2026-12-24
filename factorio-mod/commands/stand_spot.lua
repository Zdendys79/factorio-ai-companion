-- Where she may stop (Zdendys: "when Nyara steps onto a belt, it carries her away from the
-- spot"; "add functions to the mod that stop Nyara from stopping on a belt, or on rails"):
-- never on what conveys a character (a belt, an underground belt's entry or exit, a splitter, a
-- loader: on their whole tiles), nor on a rail or the track of a train stop or signal (a train would hit
-- her), nor on the rail corridor round the build bound once rails stand there (factorio-ai P30). The one
-- rule of every stop: a walk's goal, its arrival, a step's or a build's spot, her stand while she works.
-- What:
--   why_not(surface, p), may_stop(entity) -- whether she may stop at a point, where she stands
--   stands_free(surface, p, ignore)       -- ... and her body fits there: ground to stand on for work
--   free(surface, p, radius, ok, ignore)  -- the nearest such tile centre
--   free_widening(...)                    -- ... searched farther and farther out while there is none
--   walk(), walk_onto(), walk_step(),     -- her walk to where her work is done from: within its reach,
--   walk_in_passing()                        onto one tile itself, wherever a pool step may be done, for
--                                            an act done in passing (a tree felled, a piece picked up)
--   fix_goal(), walk_on(), follow_goal()  -- the walker's goal and last steps (walk_tick.lua)
--   no_stand_of(), note_no_stand()        -- why a walk of hers found no spot to stop on
--   step_off(), tick()                    -- her stand while she works
local u = require("commands.init")
local build_area = require("commands.build_area")
local targeting = require("commands.task_pool_targeting")
local body_speed = require("commands.body_speed")
local walks = require("commands.walk")
local back_off = require("commands.back_off")
local hand_mining = require("commands.hand_mining")

local M = {}

-- the entity types that carry a character standing on them (the game's own prototypes)
M.CONVEYING = {
  "transport-belt",
  "underground-belt",
  "splitter",
  "lane-splitter",
  "linked-belt",
  "loader",
  "loader-1x1",
}
-- the rail entity types, the elevated ones too: a train runs over their tiles
M.RAILS = {
  "straight-rail",
  "curved-rail-a",
  "curved-rail-b",
  "half-diagonal-rail",
  "legacy-straight-rail",
  "legacy-curved-rail",
  "rail-ramp",
  "rail-support",
  "elevated-straight-rail",
  "elevated-curved-rail-a",
  "elevated-curved-rail-b",
  "elevated-half-diagonal-rail",
  "rail-signal",
  "rail-chain-signal",
  "train-stop",
}
local NO_STOP, CONVEYS = {}, {}
for _, list in ipairs({ M.CONVEYING, M.RAILS }) do
  for _, kind in ipairs(list) do
    NO_STOP[#NO_STOP + 1] = kind
    CONVEYS[kind] = list == M.CONVEYING
  end
end
M.NO_STOP = NO_STOP
-- how far round a spot a free one is looked for first (tiles), and at most (free_widening): far enough
-- to cross the rail corridor round the bound (16 tiles: build_area.BOUND..RING) from anywhere on it
M.SEARCH_RADIUS = 6
M.SEARCH_CAP = 24
-- her stand is checked this often (ticks)
M.CHECK_TICKS = 30
-- a step off that found no spot (or did not end by its deadline) is tried again after this many
-- ticks, doubled with each try, at most HOLD_TRIES times while she stays on what she may not
-- stop on (storage.stand_holds; one fault, logged once)
M.HOLD_TICKS = 600
M.HOLD_TRIES = 3
local STEP_OFF = { base = M.HOLD_TICKS, doublings = M.HOLD_TRIES - 1, tries = M.HOLD_TRIES }
-- the gather's own reach of its ore tile (queues_core.MINE_ADJACENT_RANGE)
local GATHER_REACH = 2
-- what a belt's collision box leaves free of its tile on each side (0.1, and the game's rounding)
local BELT_RIM = 0.11
-- her own collision box's half side: a goal it fits at is left where it is
local HER_HALF = 0.2
-- how near a route ends to a tile she walks onto (the pathfinder's own default, over half a tile's
-- diagonal): the walker's usual two tiles may lie across the very gap she has to pass
local ONTO_ROUTE = 1

-- Whether (x, y) lies on the rail corridor round the build bound (P30: +-742..+-758).
local function in_corridor(p)
  local m = math.max(math.abs(p.x), math.abs(p.y))
  return m >= build_area.BOUND and m <= build_area.RING
end

-- Whether `p` lies within the collision box of `e` turned by its direction (a curved or diagonal
-- rail's box along its track, not the axis-aligned box round it); of what conveys within its whole tiles.
local function covers(e, p)
  local box = e.prototype.collision_box
  local rim = CONVEYS[e.type] and BELT_RIM or 0
  local turn = -(e.direction or 0) / 16 * 2 * math.pi
  local dx, dy = p.x - e.position.x, p.y - e.position.y
  local x = dx * math.cos(turn) - dy * math.sin(turn)
  local y = dx * math.sin(turn) + dy * math.cos(turn)
  return x >= box.left_top.x - rim and x <= box.right_bottom.x + rim
    and y >= box.left_top.y - rim and y <= box.right_bottom.y + rim
end

-- Why she may not stop at `p` on `surface` (a text naming what stands there), or nil: an
-- entity of NO_STOP that covers it (a search by the point alone misses a belt at its tile's rim).
-- Any one found blocks the spot -- which one only names it.
function M.why_not(surface, p)
  local body = { { p.x - HER_HALF, p.y - HER_HALF }, { p.x + HER_HALF, p.y + HER_HALF } }
  for _, found in ipairs(surface.find_entities_filtered({ area = body, type = NO_STOP })) do
    if covers(found, p) then
      return string.format("a %s at (%.1f,%.1f)", found.name, found.position.x, found.position.y)
    end
  end
  if in_corridor(p) then
    local band = {
      { p.x - build_area.RING + build_area.BOUND, p.y - build_area.RING + build_area.BOUND },
      { p.x + build_area.RING - build_area.BOUND, p.y + build_area.RING - build_area.BOUND },
    }
    if surface.count_entities_filtered({ area = band, type = M.RAILS, limit = 1 }) > 0 then
      return "the rail corridor round the bound, rails standing on it"
    end
  end
  return nil
end

-- Whether she may stop where `entity` (her character) stands.
function M.may_stop(entity)
  return M.why_not(entity.surface, entity.position) == nil
end

-- Whether her body fits at `p`: dry, and nothing she collides with there but `ignore` (her own
-- character); `half`, `for_good` as u.char_spot_taken's.
local function fits(surface, p, ignore, half, for_good)
  return not u.char_spot_blocked(surface, p, half)
    and not u.char_spot_taken(surface, p, ignore, half, for_good)
end

-- Whether she can stand at `p` and may stop there: the one test of a spot she works from.
function M.stands_free(surface, p, ignore)
  return fits(surface, p, ignore) and M.why_not(surface, p) == nil
end

-- The nearest tile centre within `radius` of `p` where she may stop -- dry, free for her body
-- (u.dry_char_spot; `ignore`: her own character) and on nothing of NO_STOP -- that `ok` accepts
-- (nil: any), or nil when there is none.
function M.free(surface, p, radius, ok, ignore)
  return u.dry_char_spot(surface, p, radius, ignore, function(c)
    return M.why_not(surface, c) == nil and (ok == nil or ok(c))
  end)
end

-- M.free searched from `radius`, the radius doubled while none is found, up to SEARCH_CAP; the
-- spot and the last radius searched.
function M.free_widening(surface, p, radius, ok, ignore)
  local r = radius
  while true do
    local spot = M.free(surface, p, r, ok, ignore)
    if spot or r >= M.SEARCH_CAP then
      return spot, r
    end
    r = math.min(r * 2, M.SEARCH_CAP)
  end
end

-- A walk to `target` whose goal stays within `within` tiles of `origin` (default `target`)
-- when it is moved off what she may not stop on: her work's reach of its spot (fix_goal).
function M.walk(target, within, origin)
  local at = origin or target
  return {
    target = { x = target.x, y = target.y },
    stand_origin = { x = at.x, y = at.y },
    stand_within = within,
  }
end

-- M.walk for an act done in passing: what stands in the middle of a belt field or of the rail corridor
-- is still felled and picked up, so with no spot to stop on within her reach of it the goal stays as it is
-- (fix_goal) and she acts from as near as she comes.
function M.walk_in_passing(target, within, origin)
  local walk = M.walk(target, within, origin)
  walk.in_passing = true
  return walk
end

-- A walk to `target` for the task pool's `step`: its goal, when moved off what she may not stop
-- on, any free spot the step may be done from (targeting.in_reach, fix_goal) -- a wire's
-- anywhere within her reach of all its ends, never only near one spot.
function M.walk_step(target, step)
  return {
    target = { x = target.x, y = target.y },
    stand_origin = { x = target.x, y = target.y },
    stand_step = step,
  }
end

-- The reason the last walk of hers ended with no spot to stop on, taken once (nil: none); a new
-- walk forgets it (fix_goal).
function M.no_stand_of(cid)
  local kept = storage.no_stand_why and storage.no_stand_why[cid]
  if kept then
    storage.no_stand_why[cid] = nil
    return kept.why
  end
  return nil
end

-- The reason a walk ends with (walk_end.no_stand), kept for its owner (no_stand_of).
function M.note_no_stand(cid, why)
  storage.no_stand_why = storage.no_stand_why or {}
  storage.no_stand_why[cid] = { why = why, tick = game.tick }
end

-- How far from its goal on each axis her walk may stop: the walker's dead zone (u.WALK_DEAD),
-- or half the way she runs between two steerings when that is more -- an update's step longer
-- than the dead zone can carry her over it and back, half a step either side (exoskeletons;
-- body_speed.run_speed).
local function stop_margin(e)
  return math.max(u.WALK_DEAD, u.WALK_UPDATE_TICKS * body_speed.run_speed(e) / 2)
end

-- Whether `step` (target `origin`) may be done from wherever within `margin` of `goal` on each
-- axis she stops: from every corner of that square (the step's reach is round, so its corners
-- stand for all of it).
local function serves(e, step, origin, goal, margin)
  for _, sign in ipairs({ { -1, -1 }, { -1, 1 }, { 1, -1 }, { 1, 1 } }) do
    local corner = { x = goal.x + sign[1] * margin, y = goal.y + sign[2] * margin }
    if not targeting.in_reach(e, step, origin, corner) then
      return false
    end
  end
  return true
end

-- A walk of `e` onto the tile of `spot` itself (a tile centre): she stops in it, never a tile short
-- of it (walk_on) -- the last steps of a job that needs that very spot, a build's way out.
function M.walk_onto(e, spot)
  local walk = M.walk(spot, u.WALK_DEAD)
  walk.stand_square, walk.path_radius = stop_margin(e), ONTO_ROUTE
  return walk
end

-- The room a goal leaves her stop: the widest square round it, up to stop_margin, from all of
-- which the step may be done (halved ROOM_STEPS times); -1 when not even from the goal itself.
local ROOM_STEPS = 8
local function room(e, step, origin, goal)
  if not targeting.in_reach(e, step, origin, goal) then
    return -1
  end
  local low, high = 0, stop_margin(e)
  if serves(e, step, origin, goal, high) then
    return high
  end
  for _ = 1, ROOM_STEPS do
    local mid = (low + high) / 2
    if serves(e, step, origin, goal, mid) then
      low = mid
    else
      high = mid
    end
  end
  return low
end

-- Why nobody could end a walk at its goal: what stands there, one she may not stop on, or -- the second
-- answer true -- her body does not fit there (water, a building: the pathfinder answers such a target
-- with no path at all); nil when she can. `for_good`: as u.char_spot_taken's.
local function goal_taken(q, e, for_good)
  local why = M.why_not(e.surface, q.target)
  if why then
    return "on " .. why, false
  end
  if not fits(e.surface, q.target, e, HER_HALF, for_good) then
    return "on water or on what stands there", true
  end
  return nil, false
end

-- Whether her body does not fit at the walk's goal (`taken`) for nothing but another companion on it.
local function only_a_companion(q, e, taken)
  return taken and goal_taken(q, e, true) == nil
end

-- Whether `spot` is one the walker still steers her to: any, but for a walk that came to an end nowhere
-- (q.no_way_on: walk_on) one outside its dead zone.
local function way_to(q, e, spot)
  return not q.no_way_on or u.get_direction(e.position, spot) ~= nil
end

-- A pool step's goal (walk_step): the nearest free tile within `within` of `origin` that serves
-- the step from its whole stop square (room = stop_margin); with none, the one -- the goal kept
-- first -- that leaves the most room, the step served at least from it itself (her walk on to
-- where it is served, walk_on: ended at once when she can come no closer); nil when no free
-- tile serves at all.
local function step_goal(e, q, origin, within)
  local full = stop_margin(e)
  local best, most = nil, -1
  local function weigh(c)
    local r = way_to(q, e, c) and room(e, q.stand_step, origin, c) or -1
    if r > most then
      best, most = c, r
    end
    return r >= full
  end
  if not goal_taken(q, e) and weigh(q.target) then
    return q.target
  end
  return M.free(e.surface, origin, within, weigh, e) or best
end

-- Why the walk's goal is no end for it: it is taken (goal_taken, its two answers), nothing steers her to it
-- any more (way_to), or -- a pool step's walk (walk_step) -- the step may not be done from wherever round it
-- she stops (serves); nil when it is one.
local function goal_unfit(q, e)
  local why, taken = goal_taken(q, e)
  if not why and not way_to(q, e, q.target) then
    return "too near to be steered to from where she may not stop", false
  end
  if not why and q.stand_step and not serves(e, q.stand_step, q.stand_origin, q.target, stop_margin(e)) then
    return "short of the step's reach round it", false
  end
  return why, taken
end

-- The nearest spot within `radius` of a goal her body does not fit at, her work's reach kept
-- (q.stand_within of q.stand_origin), or nil: a tile or two into an obstacle is rescued, a badly
-- chosen goal is not sent somewhere else.
local function spot_beside(q, e, radius)
  local in_reach = q.stand_within and function(spot)
    return u.distance(spot, q.stand_origin) <= q.stand_within
  end
  return M.free(e.surface, q.target, radius, in_reach, e)
end

-- The spot a walk's goal is moved to (fix_goal: where each kind of walk looks), or nil; how far it was
-- searched for and what that distance is, in words.
local function spot_for(q, e, radius, taken)
  local origin = q.stand_origin or q.target
  local function steered(c)
    return way_to(q, e, c)
  end
  if q.stand_step then
    -- (a step with no reach limit searches no farther than any goal: SEARCH_CAP)
    local within = math.min(targeting.stand_radius(e, q.stand_step), M.SEARCH_CAP)
    return step_goal(e, q, origin, within), within, "the step may be done from within"
  elseif taken then
    return spot_beside(q, e, radius)
  elseif q.stand_within then
    return M.free(e.surface, origin, q.stand_within, steered, e), q.stand_within, "within"
  end
  local spot, within = M.free_widening(e.surface, origin, radius, steered, e)
  return spot, within, "within"
end

-- A walk's goal (walk_tick.lua, once per walk, and again when it is no end any more: walk_on) moved off what
-- she cannot stand on (spot_beside within `radius`; none: the goal stays, the pathfinder gives its verdict
-- and she stops as near as she comes -- under way, with nothing but another companion on it, she goes on to
-- it: he moves on) and off what she may not stop on: to the nearest free spot within q.stand_within of
-- q.stand_origin (her work's reach of its spot), a pool step's walk (walk_step) -- its goal also when the
-- step may not be done from all round it -- to step_goal's; a walk with no such bound searches from `radius`
-- round its goal, widened up to SEARCH_CAP. q.stand_ok once the goal is one she may stop on, else q.no_stand
-- the reason (logged; the walk ends with it at once -- walk_end.no_stand) -- never a goal on a belt or rail
-- but walk_in_passing's.
function M.fix_goal(cid, q, e, radius)
  if storage.no_stand_why then
    storage.no_stand_why[cid] = nil
  end
  local why, taken = goal_unfit(q, e)
  local under_way = q.stand_ok -- (one she could end at when the walk began)
  local usual = taken or under_way -- (set onto a building, or built over since)
  q.stand_ok = not why or nil
  if not why then
    return
  end
  local spot, within, near = spot_for(q, e, radius, taken)
  if spot == q.target then
    q.stand_ok = true
    return
  end
  if not spot and (taken or q.in_passing) then
    q.stand_ok = under_way and only_a_companion(q, e, taken) or nil
    return
  end
  if not spot then
    local origin = q.stand_origin or q.target
    local text = "no spot to stop on %s %.1f of (%.1f,%.1f): the goal is %s and every free tile near "
      .. "it is a belt, a rail or blocked"
    q.no_stand = string.format(text, near, within, origin.x, origin.y, why)
    u.log_error("companion " .. cid .. ": " .. q.no_stand, "stand_spot")
    return
  end
  local text = "companion %d: walk goal (%.1f,%.1f) is %s -- moved to (%.1f,%.1f)"
  text = string.format(text, cid, q.target.x, q.target.y, why, spot.x, spot.y)
  u.log_error(text, usual and "walk_target_retargeted" or "stand_spot")
  q.target, q.stand_ok = spot, true
end

-- A follow walk's goal (walk_tick.lua, each update): the player's position, or -- when the player
-- stands on what she may not stop on -- the nearest free spot round it (searched again only
-- once the player moved); none: where she stands, if she may stop there (logged once a hold).
function M.follow_goal(cid, q, e)
  local p = q.target
  local seen = q.follow_seen
  if seen and u.distance(seen, p) < 0.5 then
    q.target = q.follow_goal or q.target
    return
  end
  q.follow_seen = { x = p.x, y = p.y }
  local why = M.why_not(e.surface, p)
  local spot = why and M.free_widening(e.surface, p, M.SEARCH_RADIUS, nil, e)
  q.follow_goal = (not why and p) or spot or (M.may_stop(e) and { x = e.position.x, y = e.position.y }) or nil
  q.stand_ok = q.follow_goal ~= nil
  if why and not spot and not q.follow_unheld then
    q.follow_unheld = true
    local text = "companion %d: the player stands on %s and no free spot within %d of them"
    u.log_error(string.format(text, cid, why, M.SEARCH_CAP), "stand_spot")
  elseif spot then
    q.follow_unheld = nil
  end
  q.target = q.follow_goal or q.target
end

-- Whether she stands beyond where the walk's work is done from: her work's reach of its spot (q.stand_within
-- of q.stand_origin), the tile she walks onto (walk_onto: q.stand_square), a pool step's own reach
-- (walk_step: targeting.in_reach).
local function out_of_place(q, e)
  local at, origin = e.position, q.stand_origin
  if q.stand_square then
    return math.max(math.abs(at.x - origin.x), math.abs(at.y - origin.y)) >= q.stand_square
  elseif q.stand_step then
    return not targeting.in_reach(e, q.stand_step, origin, at)
  end
  return q.stand_within ~= nil and u.distance(at, origin) > q.stand_within
end

-- Whether a walk within its arrival distance must go on to its goal itself: the goal is one she may stop on
-- (q.stand_ok), and where she is now is not or lies out of place (out_of_place). A goal that is no end any
-- more is checked anew at the walk's next update (walk_tick.lua, fix_goal), else she would stand there for
-- ever: one built over since (a lay's belts come to it before she does), and once a walk (q.no_way_on) one
-- in the walker's dead zone, with no direction left to steer her by. There again, or where a pool step's
-- goal, chosen for its reach, leaves her out of it, she can come no closer: the walk ends at once with that
-- cause (q.no_stand, walk_end.no_stand). A follow walk's goal moves with the player.
function M.walk_on(q, e)
  if q.stand_ok ~= true then
    return false
  end
  local beyond = out_of_place(q, e)
  if not beyond and M.may_stop(e) then
    return false
  end
  local taken = goal_taken(q, e) ~= nil
  if not taken and (q.follow_player or u.get_direction(e.position, q.target)) then
    return true
  end
  if taken or not (q.no_way_on or (beyond and q.stand_step)) then
    q.no_way_on = q.no_way_on or not taken or nil
    q.target_checked, q.follow_seen = nil, nil
    return true
  end
  walks.still(e)
  local text = "stopped at (%.1f,%.1f), within the walker's dead zone of its goal (%.1f,%.1f), still %s"
  q.no_stand = string.format(text, e.position.x, e.position.y, q.target.x, q.target.y,
    beyond and "out of reach: not where the step may be done from" or "on what she may not stop on")
  return false
end

-- A step off that did not come about: one fault (logged at its first try), tried again after a
-- doubling back-off, at most HOLD_TRIES times while she stays on what she may not stop on.
local function hold(cid, text)
  storage.stand_holds = storage.stand_holds or {}
  if back_off.hold_off(storage.stand_holds, cid, STEP_OFF).n == 1 then
    local line = "companion %d: %s -- tried again at most %d times, each after a longer wait"
    u.log_error(string.format(line, cid, text, M.HOLD_TRIES - 1), "stand_spot")
  end
end

-- Whether her step off waits (a hold not yet due, or its tries spent).
local function held(cid)
  local holds = storage.stand_holds
  return back_off.held(holds, cid) ~= nil or back_off.spent(holds, cid, STEP_OFF)
end

-- Her stand checked while she is not walking (her work, a craft's wait, a step acted on from
-- within its reach, her mining): on a spot she may not stop on, her mining stops and her walk to
-- the nearest free one within `within` tiles of `anchor` (nil: any; a pool `step`: one it may be
-- done from, targeting.in_reach) starts, the search widened up to SEARCH_CAP, logged with `what`
-- (her current work). Off one, her hold ends. True when she was sent off.
function M.step_off(cid, c, anchor, within, what, step)
  local e = c.entity
  local why = M.why_not(e.surface, e.position)
  if not why then
    if storage.stand_holds then
      storage.stand_holds[cid] = nil
    end
    return false
  end
  if held(cid) then
    return false
  end
  local ok = anchor and function(s)
    if step then
      return targeting.in_reach(e, step, anchor, s)
    end
    return u.distance(s, anchor) <= within
  end
  local spot = M.free_widening(e.surface, e.position, M.SEARCH_RADIUS, ok, e)
  if not spot then
    hold(
      cid,
      string.format(
        "she stands on %s during %s and no free spot within %d of her%s",
        why,
        what,
        M.SEARCH_CAP,
        anchor and string.format(" and %.1f of her work", within) or ""
      )
    )
    return false
  end
  e.mining_state = { mining = false }
  walks.set(cid, {
    target = spot,
    target_checked = true,
    stand_ok = true,
    step_off_until = u.approach_deadline(e.position, spot),
  }, "step off")
  local text = "companion %d stood on %s during %s -- she steps off to (%.1f,%.1f)"
  u.log_error(string.format(text, cid, why, what, spot.x, spot.y), "stand_spot")
  return true
end

-- Her work now: the pool step's target and stand radius (and the step), the build's spot and her
-- build distance, or her gather's ore tile and its reach -- (anchor, within, what, step); no
-- work: nil, nil, "no work".
local function work_of(cid, c)
  local active = storage.active_step and storage.active_step[cid]
  local t = active and storage.tasks and storage.tasks[active.task_id]
  local step = t and t.steps[t.cursor]
  if step then
    local pos = targeting.step_target_pos(t, step)
    local what = string.format("the %s step of task %s", step.type, tostring(active.task_id))
    return pos, pos and targeting.stand_radius(c.entity, step), what, step
  end
  local build = storage.build_queues and storage.build_queues[cid]
  if build and build.position then
    return build.position, c.entity.build_distance or 10, "the build of a " .. tostring(build.entity)
  end
  local gather = storage.gather_queues and storage.gather_queues[cid]
  if gather and gather.entity_pos then
    return gather.entity_pos, GATHER_REACH, "the gather of " .. tostring(gather.resource)
  end
  return nil, nil, "no work"
end

-- A step-off walk past its deadline ends (a try of its hold): nothing else bounds it. True
-- when it ended.
local function step_off_expired(cid, c)
  local q = walks.get(cid)
  if not (q and q.step_off_until and game.tick > q.step_off_until) then
    return false
  end
  walks.stop(cid, c.entity)
  hold(cid, "her step off a belt or rail did not end by its deadline")
  return true
end

-- Whether what `e` mines by hand (a tree, a rock, a building picked up; an ore tile is a gather's work)
-- can be mined from no spot she may stop on: sent off, she would come back to it for ever.
local function mines_in_passing(e)
  local thing = e.mining_state.mining and e.selected
  if not (thing and thing.valid) or thing.type == "resource" then
    return false
  end
  return M.free(e.surface, thing.position, hand_mining.REACH, nil, e) == nil
end

-- Every companion standing still (no walk of hers, not walking, not fighting) -- or mining --
-- on a spot she may not stop on steps off it (step_off) within her work's reach, but for an act in
-- passing (mines_in_passing); a step-off walk past its deadline ends (her next step off comes after its
-- hold, not in the same tick). Reads game.tick itself (control.lua's guard_tick calls it with no argument).
function M.tick()
  if game.tick % M.CHECK_TICKS ~= 0 or not storage.companions then
    return
  end
  for cid in pairs(storage.companions) do
    local c = u.get_companion(cid)
    local still = c
      and not step_off_expired(cid, c)
      and not walks.get(cid)
      and not c.entity.walking_state.walking
      and not (storage.combat_loop and storage.combat_loop[cid])
      and not mines_in_passing(c.entity)
    if still then
      local anchor, within, what, step = work_of(cid, c)
      M.step_off(cid, c, anchor, within, what, step)
    end
  end
end

return M

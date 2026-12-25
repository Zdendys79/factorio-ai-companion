-- The task pool's walking state (task_pool.lua tick): her walk to a step's target ends
-- at the target or within the step's reach, fails at its deadline or when blocked for
-- good, or gives way to a better step.
local u = require("commands.init")
local targeting = require("commands.task_pool_targeting")
local pick = require("commands.task_pool_pick")
local stand_spot = require("commands.stand_spot")
local common = require("commands.task_pool_tick_common")
local walk_path = require("commands.walk_path")

local M = {}

local step_target_pos = targeting.step_target_pos

-- A pool walk whose path needs a spot destroyed that holds nothing she can mine (a cliff:
-- control.lua flags q.unclearable_since) fails after this many ticks without her getting
-- WALK_BLOCKED_PROGRESS tiles away from where it began; the walk's own deadline can
-- be pushed out for ever by obstacle-clearing time, a blocked walk must not wait on it.
local WALK_BLOCKED_TICKS = 1800
local WALK_BLOCKED_PROGRESS = 8
-- No pool walk lasts longer than this whatever its grace adds (u.walk_grace).
local WALK_HARD_MAX_TICKS = 36000

-- Why the pool walk of `cid` must end now although its deadline has not run out, or nil.
-- Progress (she moved far enough from the first blocked spot) restarts the blocked clock.
local function walk_blocked(cid, c, active)
  local q = storage.walking_queues[cid]
  if game.tick - (active.step_start_tick or game.tick) >= WALK_HARD_MAX_TICKS then
    return string.format("walk exceeded %d ticks (hard bound)", WALK_HARD_MAX_TICKS)
  end
  if not (q and q.unclearable_since) then
    return nil
  end
  -- (she is clearing something now -- a tree stand on the way: not blocked, the clock starts again)
  if q.clearing_target or (q.clearing_ticks or 0) > (q.unclearable_clear_seen or 0) then
    q.unclearable_clear_seen = q.clearing_ticks or 0
    q.unclearable_since = game.tick
    return nil
  end
  local pos = c.entity.position
  if u.distance(pos, q.unclearable_pos) >= WALK_BLOCKED_PROGRESS then
    q.unclearable_since, q.unclearable_pos = game.tick, { x = pos.x, y = pos.y }
    return nil
  end
  if game.tick - q.unclearable_since >= WALK_BLOCKED_TICKS then
    return string.format(
      "walk blocked %d ticks by an obstacle that cannot be cleared " .. "(likely a cliff)",
      game.tick - q.unclearable_since
    )
  end
  return nil
end

-- The walker's stuck state for the give-up reason (control.lua's walking queue `q`).
local function walker_text(q, active)
  return string.format(
    "stuck %d samples, bypass round %d left, %d tries, waypoint stall %d ticks, after %d ticks; ",
    math.floor(q.stuck_ticks or 0),
    math.floor(q.bypass_ticks or 0),
    math.floor(q.bypass_attempts or 0),
    math.floor(q.waypoint_stall_ticks or 0),
    game.tick - (active.step_start_tick or game.tick)
  )
end

-- Her mining, the obstacle she cleared and her free slots, for the give-up reason.
local function clearing_text(q, c, obstacle, inv)
  return string.format(
    "mining %s, clearing %s, %d ticks cleared, %s free slots)",
    tostring(c.entity.mining_state and c.entity.mining_state.mining or false),
    (obstacle and obstacle.valid) and obstacle.name or "-",
    math.floor(q.clearing_ticks or 0),
    inv and tostring(inv.count_empty_stacks()) or "?"
  )
end

-- The turn the walk `active` was marked for ends with it (task_pool_pick.mark_turn_due): she acts on the
-- step or it failed. Till then the mark stands: nearer work below the task would turn her back.
local function end_turn(active)
  local t = storage.tasks[active.task_id]
  if t then
    t.turn_due = nil
  end
end

-- She acts on the step `active` she walked to.
local function begin_acting(active)
  active.state = "acting"
  end_turn(active)
end

-- The step fails with `why`: her walk is over, she cannot act on it.
local function fail(cid, c, active, why)
  end_turn(active)
  common.release(cid, c, active) -- (the walk's obstacle mining stops with it)
  u.log_error(why, "task_pool")
  common.fail_step(cid, active, why)
end

-- The start of every reason of a step she never got to: the upkeep (upkeep.lua UNREACHABLE) and the
-- controller (companion_tasks.UNREACHED) tell such a failure by it.
local NOT_REACHED = "could not reach step target"

-- Her walk is given up: `no_route` (walk_path.no_route), or its deadline passed ("walking timed
-- out: <tiles left>"): the controller judges the spot by them (build_blame.walk_short_of_spot). The
-- reason tells where the walk stood: the tiles left, her position, the path's progress, the
-- walker's stuck state (stuck = 5-tick samples without moving, reset by each bypass round; bypass
-- = the samples left in the current round; tries = the bypass rounds of this stuck spell), the
-- ticks she has not reached the next waypoint, the walk's age.
local function give_up(cid, c, active, walk_pos, step, no_route)
  local q = storage.walking_queues[cid] or {}
  local pos = c.entity.position
  local left = walk_pos and string.format("%.1f", u.distance(pos, walk_pos)) or "?"
  -- (what held her besides the path: an obstacle she was mining on the way -- a
  -- tree or rock, the stuck count does not run meanwhile -- and her free slots:
  -- a full inventory cannot take its wood; factorio-ai smoke_full_1119h, 9 walks
  -- timed out that walk fine on the end save)
  local inv = c.entity.get_main_inventory()
  local obstacle = q.clearing_target
  local why = string.format(
    NOT_REACHED .. " (%s: %s tiles left, she at %.1f,%.1f, path %s/%s%s, ",
    no_route or "walking timed out",
    left,
    pos.x,
    pos.y,
    tostring(q.path_idx or "-"),
    tostring(q.path and #q.path or "-"),
    q.path_pending and " pending" or ""
  ) .. walker_text(q, active) .. clearing_text(q, c, obstacle, inv)
  local blocked = walk_blocked(cid, c, active)
  if blocked then
    why = why .. "; " .. blocked
  end
  if walk_pos and not targeting.in_reach(c.entity, step, walk_pos, pos) then
    why = why .. "; not where the step may be done from (task_pool_targeting.in_reach)"
  end
  fail(cid, c, active, why)
end

-- a better step takes over (walk_preempted): the walk dropped, the task keeps its
-- cursor; the idle pick starts the better one this same tick
local function preempt(cid, c, active)
  common.release(cid, c, active) -- (the walk's obstacle mining stops with it)
  storage.active_step[cid] = nil
  storage.walk_preempts = storage.walk_preempts or {}
  storage.walk_preempts[cid] = (storage.walk_preempts[cid] or 0) + 1
end

-- Whether she may act on the step from where she stands: within its reach of `walk_pos` (a wire
-- step: every end of it within her reach -- targeting.in_reach; none: a step with no target) and
-- off every belt and rail.
local function may_act(c, step, walk_pos)
  if not walk_pos then
    return true
  end
  return targeting.in_reach(c.entity, step, walk_pos, c.entity.position) and stand_spot.may_stop(c.entity)
end

-- Her walk ended (arrived, ended with no spot to stop on, or ended by the walker): she acts only
-- from within the step's reach off every belt and rail, else the step fails with its reason.
local function walk_over(cid, c, active, step, walk_pos)
  local no_stand = stand_spot.no_stand_of(cid)
  if not no_stand and may_act(c, step, walk_pos) then
    begin_acting(active)
    return true
  end
  local pos = c.entity.position
  local why = no_stand
    or string.format(
      "the walk to (%.1f,%.1f) for the %s step ended at (%.1f,%.1f): out of its reach (%.1f) or on %s",
      walk_pos.x,
      walk_pos.y,
      step.type,
      pos.x,
      pos.y,
      targeting.stand_radius(c.entity, step),
      stand_spot.why_not(c.entity.surface, pos) or "nothing"
    )
  fail(cid, c, active, NOT_REACHED .. ": " .. why)
  return false
end

-- One tick of the walking step `active` (task t, its step); true when she now acts on it
-- (this same tick), false while she walks or once the walk ended.
function M.tick(cid, c, active, t, step)
  local walk_pos = step_target_pos(t, step)
  if not storage.walking_queues[cid] then
    return walk_over(cid, c, active, step, walk_pos)
  end
  if walk_pos and may_act(c, step, walk_pos) then
    -- within the step's reach (targeting.step_reach: a build, take, fill or empty
    -- reaches 10 tiles) and off every belt and rail: no need to come closer -- an enclosed
    -- burner's centre was never reached, the walk timed out 2.5 tiles from it
    common.release(cid, c, active) -- (an obstacle she was mining on the way stops too)
    begin_acting(active)
    return true
  end
  local no_route = walk_path.no_route(storage.walking_queues[cid])
  if
    no_route
    or (active.approach_deadline and game.tick >= active.approach_deadline + u.walk_grace(cid))
    or walk_blocked(cid, c, active)
  then
    give_up(cid, c, active, walk_pos, step, no_route)
  elseif game.tick % pick.PREEMPT_CHECK_TICKS == 0 and pick.walk_preempted(cid, c, active, t) then
    preempt(cid, c, active)
  end
  -- (else still walking, check again next tick)
  return false
end

return M

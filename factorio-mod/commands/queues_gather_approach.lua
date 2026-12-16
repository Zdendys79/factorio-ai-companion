-- The gather queue's APPROACH state (queues_gather.lua): she walks onto the ore tile; an
-- obstacle beside it she clears, a tile no route reaches or a walk that stalls is
-- blacklisted (after one respawn of her body), and the next candidate is found.
local u = require("commands.init")
local core = require("commands.queues_core")
local obstruction = require("commands.gather_obstruction")
local mine_diag = require("commands.queues_gather_diag")
local respawn = require("commands.queues_gather_respawn")
local stand_spot = require("commands.stand_spot")

local _tile_key = core.tile_key
local MINE_ADJACENT_RANGE = core.MINE_ADJACENT_RANGE
-- (near the ore tile, standing still this long: something may block her -- gather_obstruction)
local APPROACH_CLEAR_RANGE = 6
local APPROACH_STILL_TICKS = 90

local M = {}

-- She stops walking.
local function halt(cid, c)
  storage.walking_queues[cid] = nil
  c.entity.walking_state = { walking = false }
end

-- DIAGNOSTIC (2026-07-11 extension, see comment at the "find"->"approach"
-- transition above): per-cycle sample of the WALKING phase, same cadence
-- (every TICK_INTERVAL=5 ticks) and buffer as the "mine" phase's own samples
-- below, tagged st="approach" so a consumer can split/filter the two phases of
-- one continuous attempt. Reuses q.entity_pos's tile key as `r` (same identity
-- format the "mine" phase's `res_key` uses) so the whole trace for one candidate
-- -- approach AND mine -- shares one consistent target identifier.
local function sample(cid, q, c, inv, d_to_target)
  mine_diag.record(cid, {
    t = game.tick,
    st = "approach",
    r = _tile_key(q.entity_pos),
    d = d_to_target,
    pos = { x = c.entity.position.x, y = c.entity.position.y },
    w = c.entity.walking_state and c.entity.walking_state.walking or false,
    dir = c.entity.walking_state and c.entity.walking_state.direction or false,
    sel = c.entity.selected and c.entity.selected.name or false,
    ti = inv.get_item_count(),
    g = q.product and (inv.get_item_count(q.product) - (q.start_count or 0)) or 0,
  })
end

-- (a tree or rock keeps her from the ore tile: she clears it herself first; the
-- clearing's own mining is progress for the stale backstop and its own deadline
-- bounds it)
local function clear_obstacle(cid, q, c)
  if obstruction.step(cid, c, q) == "busy" then
    q._stale_ticks = 0
    return
  end
  -- (cleared or nothing came down: the walk to the tile goes on from where she stands)
  storage.walking_queues[cid] = stand_spot.walk(q.entity_pos, MINE_ADJACENT_RANGE)
  q.walk = storage.walking_queues[cid]
  q.approach_deadline = u.approach_deadline(c.entity.position, q.entity_pos)
end

-- The resource entity on the ore tile (the nearest within 0.5), or nil.
local function ore_on_tile(c, q)
  local res, res_d = nil, math.huge
  for _, r in
    ipairs(c.entity.surface.find_entities_filtered {
      name = q.resource,
      position = q.entity_pos,
      radius = 0.5,
    })
  do
    local d = u.distance(r.position, q.entity_pos)
    if r.valid and d < res_d then
      res, res_d = r, d
    end
  end
  return res
end

-- near the tile but not moving: something may stand on or beside it -- its clearing
-- started (true: she stopped for it), once per tile
local function stands_still_near(cid, q, c)
  local p = c.entity.position
  if not q._appr_pos or u.distance(q._appr_pos, p) >= 0.3 then
    q._appr_pos, q._appr_tick = { x = p.x, y = p.y }, game.tick
    return false
  end
  if game.tick - q._appr_tick < APPROACH_STILL_TICKS then
    return false
  end
  local tile = _tile_key(q.entity_pos)
  local res = ore_on_tile(c, q)
  q._appr_pos = nil
  if res and res.valid and not (q.obs_tried and q.obs_tried[tile]) and obstruction.start(c, q, res, tile) then
    halt(cid, c)
    return true
  end
  q.obs_tried = q.obs_tried or {}
  q.obs_tried[tile] = true
  return false
end

-- (two in a row again after the respawn: her spot still the likelier cause --
-- the gather ends with what it has and condemns no more tiles)
local function give_up_no_route(cid, q, c)
  if q.last_no_route then
    q.blacklist[q.last_no_route] = nil
  end
  u.log_error(
    string.format(
      "gather_queues: no route to '%s' twice in a row again after her respawn for "
        .. "companion %d -- the gather ends, no more tiles blacklisted",
      q.resource,
      cid
    ),
    "gather_no_route"
  )
  q.walk = nil
  halt(cid, c)
  q.run_end_tick = game.tick
  q.state = "done"
end

-- Two verdicts in a row: her body respawned once on a free spot, both tiles judged again.
local function respawn_for_route(cid, q, c)
  q._no_route_respawned = true
  q.no_route_run = 0
  if q.last_no_route then
    q.blacklist[q.last_no_route] = nil
  end
  q.last_no_route = nil
  if not respawn.respawn(cid, c) then
    q.walk = nil -- (no respawn: this tile by the deadline below)
    return
  end
  storage.walking_queues[cid] = stand_spot.walk(q.walk.target, MINE_ADJACENT_RANGE, q.entity_pos)
  q.walk = storage.walking_queues[cid]
  q.approach_deadline = u.approach_deadline(c.entity.position, q.entity_pos)
  u.log_error(
    string.format(
      "gather_queues: no route to '%s' twice in a row for companion %d -- her "
        .. "entity respawned on a free spot, the tiles judged again",
      q.resource,
      cid
    ),
    "gather_no_route"
  )
end

-- the pathfinder found no route to this tile even with its wide goal tolerance:
-- this one tile is unreachable now (blacklisted at once -- the deadline below
-- would walk the straight line toward it until it ran out), the next candidate
-- tried. A verdict is about her start and the tile together: a second one in a
-- row may come from where she stands (a shore, a ring of trees) -- then once per
-- gather her entity is respawned on a free spot (as the deadline's stall guard
-- does) and both tiles are judged again from there; two in a row again after it
-- end the gather (no tile condemned for her spot)
local function no_route(cid, q, c)
  q.no_route_run = (q.no_route_run or 0) + 1
  q.blacklist = q.blacklist or {}
  if q.no_route_run >= 2 and q._no_route_respawned then
    give_up_no_route(cid, q, c)
    return
  end
  if q.no_route_run >= 2 and not q._no_route_respawned then
    respawn_for_route(cid, q, c)
    return
  end
  u.log_error(
    string.format(
      "gather_queues: no route to '%s' at (%.1f,%.1f) for companion %d -- that tile "
        .. "blacklisted, the next one tried",
      q.resource,
      q.entity_pos.x,
      q.entity_pos.y,
      cid
    ),
    "gather_no_route"
  )
  q.last_no_route = _tile_key(q.entity_pos)
  q.blacklist[q.last_no_route] = true
  q.walk = nil
  halt(cid, c)
  q.state = "find"
end

-- cannot reach this patch -> blacklist + try next
local function stalled(cid, q, c)
  -- APPROACH-STALL-RESPAWN (2026-07-13): mirrors the identical guard added to
  -- process_queue's generic UNIVERSAL_STALE_TICKS backstop above (see its own much
  -- longer comment for the full root-cause analysis -- the "667 coal tiles
  -- blacklisted within one fresh episode" incident). In practice the generic
  -- backstop's 600-tick threshold sits below this deadline's own >=1800-tick floor
  -- and usually fires first, but a companion that keeps moving (resetting the
  -- generic backstop's staleness clock) without ever actually reaching q.entity_pos
  -- can still land here -- give it the SAME one respawn-and-retry chance before
  -- condemning the whole neighborhood, for consistency and defense in depth.
  if not q._approach_stall_respawned and respawn.respawn(cid, c) then
    q._approach_stall_respawned = true
    q.approach_deadline = u.approach_deadline(c.entity.position, q.entity_pos)
    u.log_error(
      string.format(
        "gather_queues approach_deadline: approach toward '%s' at (%.1f,%.1f) stalled "
          .. "for companion %d -- respawned its entity and retrying the SAME target once "
          .. "before blacklisting that tile",
        q.resource,
        q.entity_pos.x,
        q.entity_pos.y,
        cid
      ),
      "gather_queue"
    )
    return
  end
  q.no_route_run = 0 -- (no verdict: the run of verdicts ends)
  q.blacklist = q.blacklist or {}
  -- NARROWED to the single candidate tile only (2026-07-21, Zdendys's own
  -- explicit decision after discussing the tradeoff live): the original
  -- radius=15 "whole neighborhood" sweep (kept here in history: blacklisting
  -- every tile of `resource` within patch range, on the theory that an
  -- entirely unreachable patch -- e.g. coal across water -- is typically
  -- dozens of adjacent 1-tile entities at nearly identical distance, so
  -- sweeping saved O(patch size) repeated deadline cycles) was the
  -- suspected root cause of the recurring "mass-coal-blacklist" bug
  -- (mass_coal_blacklist_recurs_despite_respawn_retry_fix_2026_07_18.md):
  -- Zdendys's own 4-state resource-tile model treats blacklisting as
  -- something that should never happen based on an ASSUMED regional
  -- property. Accepted tradeoff, explicit and deliberate: a genuinely
  -- unreachable whole patch across water will now need one approach_deadline
  -- cycle PER TILE to exhaust instead of one sweep -- slower in that
  -- specific case, but no longer risks wrongly condemning reachable coal
  -- alongside genuinely-unreachable coal.
  q.blacklist[_tile_key(q.entity_pos)] = true
  halt(cid, c)
  q.state = "find"
end

-- Her walk to the tile ended with no spot to stop on within mining reach of it (stand_spot): the
-- tile is blacklisted at once, logged, the next candidate found. True when it was.
local function no_stand(cid, q, c)
  local why = storage.walking_queues[cid] == nil and stand_spot.no_stand_of(cid)
  if not why then
    return false
  end
  u.log_error(
    string.format(
      "gather_queues: companion %d leaves the '%s' tile %s: %s",
      cid,
      q.resource,
      _tile_key(q.entity_pos),
      why
    ),
    "gather_queue"
  )
  q.blacklist = q.blacklist or {}
  q.blacklist[_tile_key(q.entity_pos)] = true
  q.walk = nil
  halt(cid, c)
  q.state = "find"
  return true
end

-- Within mining reach of the tile: she mines only off every belt and rail (a belt carries her
-- off the tile); on one with her walk over, her walk to a free spot within that reach starts.
local function may_mine(cid, q, c)
  if stand_spot.may_stop(c.entity) then
    return true
  end
  if storage.walking_queues[cid] == nil then
    storage.walking_queues[cid] = stand_spot.walk(q.entity_pos, MINE_ADJACENT_RANGE)
    q.walk = storage.walking_queues[cid]
  end
  return false
end

function M.tick(cid, q, c, _, inv)
  local d_to_target = u.distance(c.entity.position, q.entity_pos)
  if q.walk and q.walk.path then
    q.no_route_run = 0
  end -- (a route: the run ends)
  sample(cid, q, c, inv, d_to_target)
  if no_stand(cid, q, c) then
    return
  end
  if q.obs_clear then
    clear_obstacle(cid, q, c)
    return
  end
  if
    d_to_target > MINE_ADJACENT_RANGE
    and d_to_target <= APPROACH_CLEAR_RANGE
    and stands_still_near(cid, q, c)
  then
    return
  end
  if d_to_target <= MINE_ADJACENT_RANGE and may_mine(cid, q, c) then
    halt(cid, c)
    q.no_route_run = 0 -- (a tile reached: the run of verdicts ends)
    q.state = "mine"
  -- (mine_diag buffer already started at the "find"->"approach" transition
  -- above -- 2026-07-11 extension -- so it is deliberately NOT reset again here;
  -- this keeps the walking-phase trace attached to the mine-phase trace that
  -- follows, for the SAME candidate, in one continuous buffer.)
  elseif q.walk and q.walk == storage.walking_queues[cid] and q.walk.no_path_tick then
    no_route(cid, q, c)
  elseif game.tick >= (q.approach_deadline or 0) + u.clearing_grace(cid) then
    stalled(cid, q, c)
  end
end

return M

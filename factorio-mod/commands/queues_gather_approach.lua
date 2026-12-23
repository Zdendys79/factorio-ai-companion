-- The gather queue's APPROACH state (queues_gather.lua): she walks onto the ore tile; an
-- obstacle beside it she clears, a tile no route reaches or a walk that stalls is
-- blacklisted and the next candidate is found; two tiles in a row no route reaches end the
-- gather with that cause.
local u = require("commands.init")
local core = require("commands.queues_core")
local nearest = require("commands.nearest")
local obstruction = require("commands.gather_obstruction")
local stand_spot = require("commands.stand_spot")
local walks = require("commands.walk")

local _tile_key = core.tile_key
local MINE_ADJACENT_RANGE = core.MINE_ADJACENT_RANGE
-- (near the ore tile, standing still this long: something may block her -- gather_obstruction)
local APPROACH_CLEAR_RANGE = 6
local APPROACH_STILL_TICKS = 90

local M = {}

-- (a tree or rock keeps her from the ore tile: she clears it herself first; the
-- clearing's own mining is progress for the stale backstop and its own deadline
-- bounds it)
local function clear_obstacle(cid, q, c)
  if obstruction.step(cid, c, q) == "busy" then
    q._stale_ticks = 0
    return
  end
  -- (cleared or nothing came down: the walk to the tile goes on from where she stands)
  q.walk = walks.set(cid, stand_spot.walk(q.entity_pos, MINE_ADJACENT_RANGE), "gather approach")
  q.approach_deadline = u.approach_deadline(c.entity.position, q.entity_pos)
end

-- The resource entity on the ore tile (the nearest within 0.5), or nil.
local function ore_on_tile(c, q)
  local on_tile = { name = q.resource, position = q.entity_pos, radius = 0.5 }
  return nearest.closest_in(c.entity.surface.find_entities_filtered(on_tile), q.entity_pos)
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
    walks.stop(cid, c.entity)
    return true
  end
  q.obs_tried = q.obs_tried or {}
  q.obs_tried[tile] = true
  return false
end

-- Two tiles in a row no route reaches: where she stands is the likelier cause (a shore, a ring
-- of trees) -- the gather ends with what it has, names it (none_why) and condemns no tile for it.
local function give_up_no_route(cid, q, c)
  q.blacklist[q.last_no_route] = nil
  q.none_why = string.format(
    "no route to two %s tiles in a row from (%.1f,%.1f)",
    q.resource,
    c.entity.position.x,
    c.entity.position.y
  )
  u.log_error(
    string.format("gather_queues: companion %d's gather ends -- %s", cid, q.none_why),
    "gather_no_route"
  )
  q.walk = nil
  walks.stop(cid, c.entity)
  q.run_end_tick = game.tick
  q.state = "done"
end

-- the pathfinder found no route to this tile even with its wide goal tolerance:
-- this one tile is unreachable now (blacklisted at once -- the deadline below
-- would walk the straight line toward it until it ran out), the next candidate
-- tried. A verdict is about her start and the tile together: a second one in a
-- row ends the gather (give_up_no_route)
local function no_route(cid, q, c)
  q.no_route_run = (q.no_route_run or 0) + 1
  if q.no_route_run >= 2 then
    give_up_no_route(cid, q, c)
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
  q.blacklist = q.blacklist or {}
  q.blacklist[q.last_no_route] = true
  q.walk = nil
  walks.stop(cid, c.entity)
  q.state = "find"
end

-- Her walk to the tile ended with no spot to stop on within mining reach of it (stand_spot): the
-- tile is blacklisted at once, logged, the next candidate found. True when it was.
local function no_stand(cid, q, c)
  local why = walks.get(cid) == nil and stand_spot.no_stand_of(cid)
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
  walks.stop(cid, c.entity)
  q.state = "find"
  return true
end

-- Within mining reach of the tile: she mines only off every belt and rail (a belt carries her
-- off the tile); on one with her walk over, her walk to a free spot within that reach starts.
local function may_mine(cid, q, c)
  if stand_spot.may_stop(c.entity) then
    return true
  end
  if walks.get(cid) == nil then
    q.walk = walks.set(cid, stand_spot.walk(q.entity_pos, MINE_ADJACENT_RANGE), "gather approach")
  end
  return false
end

-- A gather a fight held goes on from where she stands now: the nearest tile found again, its walk and
-- deadline fresh; what it gathered and which tiles it condemned stay.
function M.afresh(_cid, q)
  q.state = "find"
  q.walk, q.obs_clear, q._appr_pos = nil, nil, nil
  q.find_retry_deadline, q.find_next_tick = nil, nil
end

function M.tick(cid, q, c)
  local d_to_target = u.distance(c.entity.position, q.entity_pos)
  if q.walk and q.walk.path then
    q.no_route_run = 0
  end -- (a route: the run ends)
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
    walks.stop(cid, c.entity)
    q.no_route_run, q.stall_run = 0, 0 -- (a tile reached: the runs of verdicts and stalls end)
    q.state = "mine"
  elseif walks.is_mine(cid, q.walk) and q.walk.no_path_tick then
    no_route(cid, q, c)
  elseif game.tick >= (q.approach_deadline or 0) + u.clearing_grace(cid) then
    core.leave_stalled_tile(cid, c, q, "her walk to it ran past its deadline")
  end
end

return M

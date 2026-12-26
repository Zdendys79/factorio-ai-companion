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
local walk_path = require("commands.walk_path")
local find = require("commands.queues_gather_find")
local step_cause = require("commands.step_cause")

local _tile_key = core.tile_key
local MINE_ADJACENT_RANGE = core.MINE_ADJACENT_RANGE
-- (near the ore tile, standing still this long: something may block her -- gather_obstruction)
local APPROACH_CLEAR_RANGE = 6
local APPROACH_STILL_TICKS = 90
local APPROACH_STILL_TILES = 0.3 -- (moved no more than this: standing still)
-- how many tiles in a row she may stand still on the way to before her gather ends: one is the
-- tile's fault, two are where she stands
local MAX_STALLS = 2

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
  q.approach_still = q.approach_still or {}
  if
    walks.moved_since(q.approach_still, c.entity.position, APPROACH_STILL_TILES)
    or game.tick - q.approach_still.since < APPROACH_STILL_TICKS
  then
    return false
  end
  local tile = _tile_key(q.entity_pos)
  local res = ore_on_tile(c, q)
  q.approach_still = nil
  if res and res.valid and not (q.obs_tried and q.obs_tried[tile]) and obstruction.start(c, q, res, tile) then
    walks.stop(cid, c.entity)
    return true
  end
  q.obs_tried = q.obs_tried or {}
  q.obs_tried[tile] = true
  return false
end

-- The one way she leaves a tile she did not get to (`why`): that one tile blacklisted -- never its
-- neighbourhood, which may well be reached --, the next candidate looked for.
local function leave_tile(cid, q, c, why, category)
  q.blacklist = q.blacklist or {}
  q.blacklist[_tile_key(q.entity_pos)] = true
  u.log_error(
    string.format(
      "gather_queues: companion %d leaves the '%s' tile at (%.1f,%.1f): %s -- blacklisted",
      cid,
      q.resource,
      q.entity_pos.x,
      q.entity_pos.y,
      why
    ),
    category
  )
  walks.stop(cid, c.entity)
  q.walk = nil
  q.state = "find"
end

-- Two tiles in a row no route reaches: where she stands is the likelier cause (a shore, a ring
-- of trees) -- the gather ends with what it has, names it (none_why) and condemns no tile for it.
local function give_up_no_route(cid, q, c)
  if q.last_no_route then
    q.blacklist[q.last_no_route] = nil
  end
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
  q.run_end_tick = game.tick
  q.state = "done"
end

-- The pathfinder found no route to this tile (`why`: walk_path.no_route): left at its first
-- verdict -- the straight way toward it would hold her until the deadline -- and the next one tried.
-- A verdict is about her start and the tile together: a second tile in a row ends the gather
-- (give_up_no_route). `fault` WAYPOINT: the tile itself was never judged -- skipped, not condemned
-- (queues_gather_find.bar).
local function no_route(cid, q, c, why, fault)
  q.no_route_run = (q.no_route_run or 0) + 1
  if q.no_route_run >= 2 then
    give_up_no_route(cid, q, c)
    return
  end
  if fault == step_cause.WAYPOINT then
    q.last_no_route = nil
    find.bar(cid, q, q.entity_pos, why)
    walks.stop(cid, c.entity)
    q.walk, q.state = nil, "find"
    return
  end
  q.last_no_route = _tile_key(q.entity_pos)
  leave_tile(cid, q, c, why, "gather_no_route")
end

-- Her walk to the tile ended with no spot to stop on within mining reach of it (stand_spot): the
-- tile is left at once. True when it was.
local function no_stand(cid, q, c)
  local why = walks.get(cid) == nil and stand_spot.no_stand_of(cid)
  if not why then
    return false
  end
  leave_tile(cid, q, c, why, "gather_queue")
  return true
end

-- Her walk to the tile stalled (`why`): the tile left; no verdict of the pathfinder, so their run ends.
local function leave_stalled_tile(cid, q, c, why)
  q.no_route_run = 0
  leave_tile(cid, q, c, why, "gather_queue")
end

-- The approach's answer to the queues' backstop, whose limit lies below the approach's own deadline:
-- the tile left for the next one (true: the gather goes on), or, MAX_STALLS in a row, the gather's
-- end with that cause (none_why).
function M.stalled(cid, q, c)
  leave_stalled_tile(cid, q, c, string.format("no progress for %d ticks", core.UNIVERSAL_STALE_TICKS))
  q.stall_run = (q.stall_run or 0) + 1
  if q.stall_run < MAX_STALLS then
    return true
  end
  q.none_why = string.format(
    "she stood still on the way to %d %s tiles in a row at (%.1f,%.1f)",
    q.stall_run,
    q.resource,
    c.entity.position.x,
    c.entity.position.y
  )
  return false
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
-- deadline fresh, a tile no safe way led to judged anew from here; what it gathered and which tiles
-- it condemned stay.
function M.afresh(_cid, q)
  q.state = "find"
  q.walk, q.obs_clear, q.approach_still = nil, nil, nil
  q.find_retry_deadline, q.find_next_tick = nil, nil
  q.barred, q.barred_why, q.barred_cause = nil, nil, nil
end

-- Why the leg of her walk to the tile she is on leads nowhere (its first verdict: walk_path.no_route)
-- and what is at fault, or nil.
local function missing_route(cid, q)
  if walks.is_mine(cid, q.walk) then
    return walk_path.no_route(walks.get(cid), 1)
  end
  return nil
end

function M.tick(cid, q, c)
  local d_to_target = u.distance(c.entity.position, q.entity_pos)
  if q.walk and walks.last(q.walk).path then
    q.no_route_run = 0
  end -- (a route to the tile itself: the run ends)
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
    return
  end
  local why, fault = missing_route(cid, q)
  if why then
    no_route(cid, q, c, why, fault)
  elseif game.tick >= (q.approach_deadline or 0) + u.walk_grace(cid) then
    leave_stalled_tile(cid, q, c, "her walk to it ran past its deadline")
  end
end

return M

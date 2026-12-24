-- The gather queue's MINE state (queues_gather.lua): she mines the ore tile natively (its
-- entity selected, mining_state held) until the target is met or her inventory takes no more of
-- it; a tile that cannot be selected, or yields nothing for MINE_STUCK_TICKS, is blacklisted and
-- the next candidate is found (a selection refused: her body is replaced before the tile is
-- blamed, queues_gather_respawn.lua).
local u = require("commands.init")
local core = require("commands.queues_core")
local inv_watch = require("commands.inventory_watch")
local obstruction = require("commands.gather_obstruction")
local clearing_release = require("commands.clearing").release
local respawn = require("commands.queues_gather_respawn")
local find = require("commands.queues_gather_find")
local Room = require("commands.upkeep_room")
local hand_mining = require("commands.hand_mining")
local closest_in = require("commands.nearest").closest_in
local step_cause = require("commands.step_cause")

local _tile_key = core.tile_key
local TICK_INTERVAL = core.TICK_INTERVAL
local MINE_ADJACENT_RANGE = core.MINE_ADJACENT_RANGE

local M = {}

-- ticks: how long she asks for a tile that refuses her selection (select_failed) before it is given
-- up for the next one
local SELECT_FAIL_TICKS = 120

-- ticks: how long a tile she has selected and mines may bring nothing before it is given up for the
-- next one -- the cause is not known. Below queues_core's UNIVERSAL_STALE_TICKS, which would end the
-- whole gather over one bad tile.
local MINE_STUCK_TICKS = 300

-- Counts the ticks her mining brings nothing (MINE_STUCK_TICKS). Another tile does not start the
-- count anew: a gather that goes from tile to tile and never gains is what it is there to catch.
local function track_progress(q, gathered)
  if q.mine_gathered_at_entry == nil or gathered ~= q.mine_gathered_at_entry then
    q.mine_gathered_at_entry = gathered
    q.mine_stuck_ticks = 0
  else
    q.mine_stuck_ticks = (q.mine_stuck_ticks or 0) + TICK_INTERVAL
  end
end

-- Whether the resource entity `e` may be mined (valid, not mined out, not built over).
local function minable(surf, e)
  return e.valid and (e.amount or 0) > 0 and not find.building_covers_tile(surf, e.position)
end

-- The ore tile she mines now and how far it is: the one of the last cycle for as long as it may be
-- mined and is in her reach, else the nearest this gather has not given up. Of two tiles about
-- equally near, now one and now the other would be the nearest, and each change of her selection
-- loses the mining done so far.
local function pick_resource(c, q, surf)
  local kept = q.last_res
  if kept and minable(surf, kept) then
    local d = u.distance(c.entity.position, kept.position)
    if d <= MINE_ADJACENT_RANGE then
      return kept, d
    end
  end
  -- The nearest to where she stands, not to q.entity_pos: a neighbour of the tile she was sent to
  -- may lie just out of her mining reach.
  local candidates = surf.find_entities_filtered { name = q.resource, position = q.entity_pos, radius = 2 }
  local res = closest_in(candidates, c.entity.position, function(e)
    return minable(surf, e) and not (q.blacklist and q.blacklist[_tile_key(e.position)])
  end)
  return res, res and u.distance(c.entity.position, res.position)
end

-- She stops mining this tile and the next candidate is found.
local function leave_tile(cid, c, q)
  hand_mining.stop(cid, c.entity)
  q.select_fail_ticks = nil -- leaving "mine" -- don't let a stale count leak into the next tile
  q.last_res = nil
  q.last_res_key = nil
  q.state = "find"
end

-- Keeps the tile as the one she mines (pick_resource); returns its key. A change of the tile while
-- she mines is logged: it starts the mining anew (commands/hand_mining.lua), so many of them are why
-- a gather brings little.
local function note_resource(q, res, best_d)
  local res_key = _tile_key(res.position)
  if q.last_res_key and q.last_res_key ~= res_key then
    u.log_error(
      string.format(
        "gather mine-state: selected entity changed mid-mine %s -> %s (best_d=%.2f, tick=%d)",
        q.last_res_key,
        res_key,
        best_d,
        game.tick
      ),
      "gather_trace"
    )
  end
  q.last_res_key = res_key
  q.last_res = res
  return res_key
end

-- The tile is given up for the rest of this gather.
local function blacklist(q, at)
  q.blacklist = q.blacklist or {}
  q.blacklist[_tile_key(at.res.position)] = true
end

-- The selection's retry budget ran out: an obstacle's clearing started, else her body replaced for
-- the engine's selection fault (the tile stays allowed: the new body judges it), else the tile given
-- up.
local function select_gave_up(cid, c, q, at)
  -- OBSTRUCTION-CLEAR: a tree or rock on or beside the ore tile blocks its
  -- selection for every body alike (a new one cannot help); she clears it
  -- in real time (gather_obstruction.lua, driven from the top of this state) and
  -- selects the tile again. Tried once per tile.
  if not (q.obs_tried and q.obs_tried[at.key]) and obstruction.start(c, q, at.res, at.key) then
    return
  end
  u.log_error(
    string.format(
      "gather mine-state: %s at %s never became selectable after %d ticks (best_d=%.2f)",
      q.resource,
      at.key,
      q.select_fail_ticks,
      at.d
    ),
    "gather_queue"
  )
  leave_tile(cid, c, q)
  if not respawn.selection_failed(cid, c) then
    blacklist(q, at)
  end
end

-- A valid tile in her range now and then refuses the selection, for no cause the script can see, and
-- mostly takes it a moment later: she tries again for SELECT_FAIL_TICKS, then the tile is given up.
local function select_failed(cid, c, q, at)
  q.select_fail_ticks = (q.select_fail_ticks or 0) + TICK_INTERVAL
  if q.select_fail_ticks > SELECT_FAIL_TICKS then
    select_gave_up(cid, c, q, at)
  end
end

-- A tile she has selected and mines brought nothing for MINE_STUCK_TICKS: given up, the next
-- candidate found. Her body is not to blame: its selection took.
local function stuck(cid, c, q, at, gathered)
  u.log_error(
    string.format(
      "gather mine-state: %s at %s selected+mining but gathered=%d for %d ticks "
        .. "(target=%d, best_d=%.2f) -- blacklisting, trying next patch (MINE_STUCK_TICKS)",
      q.resource,
      at.key,
      gathered,
      q.mine_stuck_ticks,
      q.target,
      at.d
    ),
    "gather_queue"
  )
  q.mine_stuck_ticks = 0
  q.mine_gathered_at_entry = nil
  blacklist(q, at)
  leave_tile(cid, c, q)
end

-- The mine state's answer to the queues' backstop, for a stall neither of its own bounds caught
-- (SELECT_FAIL_TICKS, MINE_STUCK_TICKS): the tile she mined -- the one she was sent to may be its
-- neighbour -- blacklisted, so that the next gather does not walk back to it, and the cause named
-- (none_why); the gather ends.
function M.stalled(q)
  local key = q.last_res_key or _tile_key(q.entity_pos)
  q.blacklist = q.blacklist or {}
  q.blacklist[key] = true
  q.none_why = string.format("mining the %s tile %s made no progress", q.resource, key)
  u.log_error("gather_queues: " .. q.none_why .. " -- blacklisted, the gather ends", "gather_queue")
end

-- The gather is done: she stops mining (an obstacle's clearing ends too). `why`: the cause of an end
-- short of the target, `cause` its fields (step_cause.lua; nil: none known).
local function finish(cid, c, q, why, cause)
  hand_mining.stop(cid, c.entity)
  q.run_end_tick = game.tick
  if q.obs_clear then
    clearing_release(cid, c)
    q.obs_clear = nil
  end
  q.none_why, q.none_cause = why, cause
  q.state = "done"
end

-- Her inventory takes nothing of the tile: neither the tile nor her body is at fault, and the
-- put-away that frees a slot starts only once this gather ended (a running gather holds the task
-- pool: task_pool_dispatch.busy_elsewhere). The caller asks for the room (an ensure_item step:
-- task_pool_ensure_waits.room_wait; the controller: /fac_make_room).
local function no_room(cid, c, q, gathered)
  local why = Room.no_room_for(q.product)
  u.log_error(
    string.format("gather mine-state: %s -- the gather ends with %d of %d", why, gathered, q.target),
    "gather_queue"
  )
  finish(cid, c, q, why, step_cause.no_room(q.product))
end

-- (she is clearing an obstacle off the ore tile: nothing else of this state runs;
-- the clearing's own mining is progress for the stale backstop, which the clearing's
-- own deadline bounds)
local function clear_obstacle(cid, c, q)
  local cleared = obstruction.step(cid, c, q)
  if cleared == "busy" then
    q._stale_ticks = 0
    return
  end
  if cleared == "cleared" then
    q.select_fail_ticks = 0
  end
end

function M.tick(cid, q, c, surf, inv)
  local gathered = inv.get_item_count(q.product) - (q.start_count or 0)
  if gathered > (q.watch_gathered or 0) then
    q.watch_gathered = gathered
    inv_watch.gained(c.entity)
  end
  if gathered >= q.target then
    finish(cid, c, q)
    return
  end
  if q.obs_clear then
    clear_obstacle(cid, c, q)
    return
  end
  local res, best_d = pick_resource(c, q, surf)
  if not res or best_d > MINE_ADJACENT_RANGE then
    leave_tile(cid, c, q) -- depleted -> next patch
    return
  end
  if not Room.room_for(inv, res) then
    no_room(cid, c, q, gathered)
    return
  end
  local at = { res = res, d = best_d, key = note_resource(q, res, best_d) }
  if not hand_mining.start(cid, c.entity, res) then
    select_failed(cid, c, q, at)
    return
  end
  q.select_fail_ticks = nil
  respawn.selection_took(c)
  track_progress(q, gathered)
  if q.mine_stuck_ticks > MINE_STUCK_TICKS then
    stuck(cid, c, q, at, gathered)
  end
end

return M

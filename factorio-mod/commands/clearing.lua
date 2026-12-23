-- Clearing a build footprint the way a player does (Zdendys: "Nyara stood on the north
-- side, trees stood where the generator was to go -- farther than 5 tiles -- and were
-- removed without her moving and clearing the area herself" -- the mod's instant
-- obs.mine{} from any distance was cheating, no mining time, no walking):
-- she WALKS to each tree / rock / loose item of the footprint until it is within REACH
-- tiles, STANDS there and mines it with the engine's own mining (mining_state: the
-- real mining time, her own mining speed), one after another, nearest first.
--
-- The caller keeps one state table per footprint (`st`, a fresh {} for each) and calls
-- M.step every cycle while it answers "busy"; "done" means nothing is left that can be
-- cleared (an obstacle she cannot reach or cannot mine -- a full inventory -- is
-- skipped after a bound, so the build then fails its collision check as before).
local u = require("commands.init")
local inv_watch = require("commands.inventory_watch")
local Surplus = require("commands.upkeep_surplus")
local Room = require("commands.upkeep_room")
local rail_parts = require("commands.rail_parts")
local body_collision = require("commands.body_collision")
local walks = require("commands.walk")
local hand_mining = require("commands.hand_mining")
local closest_in = require("commands.nearest").closest_in

local M = {}

-- she mines / picks an obstacle from this near (the engine's own mining reach is ~2.7: a tree
-- 3.3 off never came down)
M.REACH = 2.5
-- the walker stops within 2 tiles of its target (walk_tick.lua): aimed this near the
-- obstacle she ends at most 2.3 tiles from it, inside REACH
local AIM_NEAR = 0.3
M.STEER_FROM = 6.0 -- nearer than this she steers straight at the obstacle
M.MINE_TICKS = 900 -- the longest she mines one obstacle before she leaves it
M.WALK_TICKS = 1200 -- the longest she walks toward one obstacle
M.STUCK_TICKS = 90 -- steering straight at it without moving this long: the pathfinder takes her
-- a tree she cannot get nearer to is mined from this far (its selection box is ~0.4 round it)
M.STUCK_REACH = 3.1
-- the longest she mines from the stuck spot (a tree ~66 ticks; a build's no-progress
-- backstop pauses while she mines -- queues_core.update_stale)
M.STUCK_MINE_TICKS = 150
-- a path walk that moves her less than STUCK_MOVE this long: she tries from here, then leaves
-- the obstacle
M.PATH_STUCK_TICKS = 200
M.STUCK_MOVE = 0.3 -- (moved less than this many tiles in STUCK_TICKS = stuck)
local OBSTACLE_TYPES = { "tree", "simple-entity" }

local function key(e)
  return e.unit_number or string.format("%.2f,%.2f", e.position.x, e.position.y)
end

-- The entity's collision box on the build's direction, padded by half a tile (the area
-- queues_build.clear_build_area always used); a rail, signal or stop's by its
-- sixteen-way box (rail_parts.box).
local function footprint(entity_name, position, direction)
  local proto = prototypes.entity[entity_name]
  if not proto or not proto.collision_box then
    return nil
  end
  local x1, y1, x2, y2
  if rail_parts.TYPES[proto.type] then
    x1, y1, x2, y2 = rail_parts.box(entity_name, { x = 0, y = 0 }, rail_parts.index(direction))
  else
    x1, y1, x2, y2 = body_collision.box_at(proto, { x = 0, y = 0 }, direction)
  end
  return {
    { x = position.x + math.min(x1, x2) - 0.5, y = position.y + math.min(y1, y2) - 0.5 },
    { x = position.x + math.max(x1, x2) + 0.5, y = position.y + math.max(y1, y2) + 0.5 },
  }
end

-- Items she may put away to make room (never what a build or a craft needs: plates,
-- parts, tools stay) -- raw material and surplus only.
local RELIEF_ITEMS = { "wood", "stone", "iron-ore", "copper-ore", "coal", "stone-brick" }
M.ROOM_TICKS = 3600 -- the longest she waits for a chest (the planner asked for one)
-- the longest walk to a chest (a deadline scaled by its distance, u.approach_deadline): one
-- within upkeep_surplus.RADIUS always fits; a farther one is left to her upkeep
M.RELIEF_WALK_TICKS = Surplus.RADIUS * u.APPROACH_TICKS_PER_TILE
-- the longest the work on one target lasts in all: its walk, its mining, a relief
M.TARGET_TICKS = M.WALK_TICKS + M.MINE_TICKS + M.ROOM_TICKS + M.RELIEF_WALK_TICKS

-- Whether her inventory takes what mining `o` yields (also the walk's clearing, walk_clearing.lua):
-- each item product's amount (its most) fits -- the room left in its part stacks first,
-- the rest in empty slots counted across all the products (a huge rock's stone and coal
-- do not both fit in one slot). can_insert would answer whether SOME fit: a stack of 99
-- wood takes 1 of a tree's 4, and the tree then never comes down.
local function room_for(inv, o)
  local empty, slots = inv.count_empty_stacks(), 0
  for _, p in ipairs(o.prototype.mineable_properties.products or {}) do
    if p.type == "item" then
      local n = p.amount or p.amount_max or 1
      local stack = prototypes.item[p.name].stack_size
      local in_parts = math.max(0, inv.get_insertable_count(p.name) - empty * stack)
      if n > in_parts then
        slots = slots + math.ceil((n - in_parts) / stack)
      end
    end
  end
  return slots <= empty
end
M.room_for = room_for

-- Her walk toward a target (an obstacle, a chest) stops.
local function stop_walk(cid, e, st)
  if st.walking then
    walks.stop(cid, e)
    st.walking = false
  end
end

-- Her walk to the relief chest `chest`: started with a deadline scaled by its distance
-- (u.approach_deadline) when that fits RELIEF_WALK_TICKS -- the walker ends within 2 tiles
-- of its target --, given up past it; a chest farther off is never walked to from here (the
-- clearing's own bounds would end it half-way): her upkeep is asked for the room (a room
-- request: its put-away walks her there as a task of its own) and the obstacle is left.
-- @return string "busy" (walking) or "none" (gave up)
local function walk_to_chest(cid, e, st, chest)
  local at = chest.position
  if not st.room_walk_until then
    local deadline = u.approach_deadline(e.position, at)
    local tiles = math.floor(u.distance(e.position, at))
    if deadline - game.tick > M.RELIEF_WALK_TICKS then
      Room.request(cid, 1, deadline - game.tick, "clearing: her inventory full, its chest far")
      u.log_error(
        string.format(
          "clearing: her inventory is full and the chest with room lies %d tiles off -- "
            .. "left to her upkeep, the obstacle is left",
          tiles
        ),
        "clearing"
      )
      return "none"
    end
    walks.set(cid, { target = { x = at.x, y = at.y + 1.5 } }, "clearing")
    st.walking, st.room_walk_until = true, deadline
    return "busy"
  end
  if game.tick < st.room_walk_until then
    return "busy"
  end
  u.log_error(
    string.format(
      "clearing: the walk to the chest at (%.1f,%.1f) ran past its deadline -- the obstacle is left",
      at.x,
      at.y
    ),
    "clearing"
  )
  return "none"
end

-- The RELIEF_ITEMS item she holds most of, and how many (nil, 0 when she holds none).
local function most_held(inv)
  local best, best_n = nil, 0
  for _, name in ipairs(RELIEF_ITEMS) do
    local n = inv.get_item_count(name)
    if n > best_n then
      best, best_n = name, n
    end
  end
  return best, best_n
end

-- Her inventory is full: she frees it herself, the mod's own business (Zdendys: Python
-- is only told she has nowhere to put things). The item she holds most of (of
-- RELIEF_ITEMS) goes, all but half a stack, into the nearest role chest of it
-- (upkeep_surplus: the item's store, else a surplus chest; for an ore, else the nearest
-- furnace smelting it) -- inserted from where she stands within her reach, else she walks to
-- it (walk_to_chest); with no such chest with room anywhere Python is asked for a surplus
-- chest (the "surplus" event; an ore waits for a furnace) and she waits, bounded by
-- ROOM_TICKS.
-- @return string "done" (room made), "busy" (walking / waiting), "none" (gave up)
local function make_room(cid, c, st)
  local e = c.entity
  local inv = e.get_main_inventory()
  st.room_since = st.room_since or game.tick
  if not st.room_walk_until and game.tick - st.room_since >= M.ROOM_TICKS then
    u.log_error(
      "clearing: her inventory is full and nothing took her surplus in "
        .. M.ROOM_TICKS
        .. " ticks -- the obstacle is left",
      "clearing"
    )
    return "none"
  end
  local best, best_n = most_held(inv)
  if not best then
    return "none"
  end
  local half = math.floor((prototypes.item[best].stack_size or 50) / 2)
  -- (all but half a stack; half a stack or less goes whole, so a slot comes free)
  local move = best_n > half and best_n - half or best_n
  local chest = Surplus.relief_chest(cid, c, best, move)
  if not chest then
    -- (Python asked: she waits, bounded by ROOM_TICKS again -- a walk to a chest that
    -- filled meanwhile stops)
    stop_walk(cid, e, st)
    st.room_walk_until = nil
    return "busy"
  end
  if u.distance(e.position, chest.position) > 8 then
    return walk_to_chest(cid, e, st, chest)
  end
  stop_walk(cid, e, st)
  st.room_walk_until = nil
  local put = chest.insert { name = best, count = move }
  if put > 0 then
    e.remove_item { name = best, count = put }
  end
  inv_watch.gained(e)
  u.log_error(
    string.format(
      "clearing: her inventory was full -- %d %s put into the chest at " .. "(%.1f,%.1f)",
      put,
      best,
      chest.position.x,
      chest.position.y
    ),
    "clearing"
  )
  if put > 0 then
    st.room_since = nil
  end -- (a full chest keeps the ROOM_TICKS clock running)
  return put > 0 and "done" or "busy"
end

-- Stand down: her mining and the walk toward an obstacle stop.
local function stand_down(cid, c, st)
  hand_mining.stop(cid, c.entity)
  st.mining = nil
  stop_walk(cid, c.entity, st)
end

-- The relief and the came-down bookkeeping every cycle starts with.
-- @return boolean true when this cycle is spent (her inventory is being relieved)
local function prelude(cid, c, st)
  st.skip = st.skip or {}
  if st.relief then
    -- her inventory is being relieved (a walk to a chest, or a wait for one): nothing
    -- else runs meanwhile
    local r = make_room(cid, c, st)
    if r == "busy" then
      return true
    end
    if r == "none" then
      st.skip[st.relief] = true
      st.room_failed = true -- (no room could be made: a pick-up reads "inventory full")
      stop_walk(cid, c.entity, st) -- (a walk to a chest given up stops with it)
    end
    st.relief, st.room_since, st.room_walk_until = nil, nil, nil
    return true
  end
  if st.target and not st.target.valid then
    -- (it came down: its wood or stone is in her inventory)
    inv_watch.gained(c.entity)
    st.target = nil
    st.cleared = (st.cleared or 0) + 1
  end
  return false
end

-- A target wider than this (half its box side; a tree's box is under it) is reached from its
-- edge, not from its centre (a crash-site wreck's centre lies inside its own collision box:
-- nobody can stand there).
local BIG_HALF = 1.4

-- The point of `best` she reaches from: its centre for a small target; for a big one the
-- point of its box nearest to her.
local function reach_point(best, p)
  local bb = best.selection_box
  if not bb then
    return best.position
  end
  local hx = (bb.right_bottom.x - bb.left_top.x) / 2
  local hy = (bb.right_bottom.y - bb.left_top.y) / 2
  if hx <= BIG_HALF and hy <= BIG_HALF then
    return best.position
  end
  return {
    x = math.min(math.max(p.x, bb.left_top.x), bb.right_bottom.x),
    y = math.min(math.max(p.y, bb.left_top.y), bb.right_bottom.y),
  }
end

-- A new target: the work state of the one before is reset.
local function take_target(st, best)
  if st.target ~= best then
    st.target, st.mining, st.mine_started = best, nil, nil
    st.steer_pos, st.steer_tick, st.path_mode = nil, nil, nil
    st.path_pos, st.path_tick, st.reach_ext = nil, nil, nil
    st.started = game.tick
  end
end

-- The walker's pathfinding takes her toward `spot` (`d` tiles from `p`, her position): to a
-- point AIM_NEAR from it, on her side -- unless a walk is queued already.
local function path_to(cid, p, spot, d)
  if not walks.get(cid) then
    walks.set(cid, {
      target = {
        x = spot.x + (p.x - spot.x) / d * AIM_NEAR,
        y = spot.y + (p.y - spot.y) / d * AIM_NEAR,
      },
    }, "clearing")
  end
end

-- The path walk round what stands between her and `best`, kept going while it moves her.
-- @return string "busy" when this cycle is spent (the obstacle left, or tried from here), else nil
local function path_walk(cid, c, st, best, spot, best_d, p)
  -- (a path walk that gets her no nearer is left after PATH_STUCK_TICKS -- sooner than the
  -- task pool's no-progress backstop (600 ticks), which would otherwise fail the whole
  -- build: smoke 2026-11-21, a tree 2.7 tiles off, her reach 2.5, "state clearing, path=true")
  if not st.path_pos or u.distance(st.path_pos, p) >= M.STUCK_MOVE then
    st.path_pos, st.path_tick = { x = p.x, y = p.y }, game.tick
  elseif game.tick - st.path_tick >= M.PATH_STUCK_TICKS then
    st.path_pos, st.path_tick = nil, nil
    stand_down(cid, c, st)
    if best_d <= M.STUCK_REACH and not st.reach_ext then
      -- (she cannot get nearer: the engine mines a tree from its selection box, a little
      -- farther than REACH -- try from here before leaving it)
      st.reach_ext = true
      return "busy"
    end
    st.skip[key(best)] = true
    u.log_error(
      string.format(
        "clearing: %s at (%.1f,%.1f) %.1f tiles off, the path walk "
          .. "got her no nearer in %d ticks -- left",
        best.name,
        best.position.x,
        best.position.y,
        best_d,
        M.PATH_STUCK_TICKS
      ),
      "clearing"
    )
    return "busy"
  end
  path_to(cid, p, spot, best_d) -- (kept going: the walker's pathfinding is taking her round)
end

-- Near: her last steps straight at it (the walker ends a walk within 2 tiles of its
-- target -- too coarse: she stood 3 tiles off a tree, out of mining reach).
-- @return string "busy" when this cycle is spent (see path_walk), else nil
local function steer_near(cid, c, st, best, spot, best_d)
  local e = c.entity
  local p = e.position
  if st.path_mode then
    return path_walk(cid, c, st, best, spot, best_d, p)
  end
  if
    st.steer_pos
    and u.distance(st.steer_pos, p) < M.STUCK_MOVE
    and game.tick - st.steer_tick >= M.STUCK_TICKS
  then
    -- straight at it she does not get nearer (a boiler, a belt, a chest in the way --
    -- smoke: 605 ticks standing 4 tiles off a build): the walker's pathfinding takes
    -- her round, aimed AIM_NEAR from the obstacle, until it is within reach
    st.path_mode = true
    path_to(cid, p, spot, best_d)
    return nil
  end
  if not st.steer_pos or u.distance(st.steer_pos, p) >= M.STUCK_MOVE then
    st.steer_pos, st.steer_tick = { x = p.x, y = p.y }, game.tick
  end
  walks.stop(cid)
  walks.step(e, u.get_direction(p, best.position))
  return nil
end

-- She walks closer to `best`: to a point AIM_NEAR from it, on her side; left after WALK_TICKS.
-- @return string "busy"
local function walk_closer(cid, c, st, best, spot, best_d, waited)
  if waited >= M.WALK_TICKS then
    st.skip[key(best)] = true
    stand_down(cid, c, st)
    u.log_error(
      string.format(
        "clearing: %s at (%.1f,%.1f) not reached in %d ticks -- left",
        best.name,
        best.position.x,
        best.position.y,
        waited
      ),
      "clearing"
    )
    return "busy"
  end
  if best_d > M.STEER_FROM then
    -- far: the walker's pathfinding brings her near
    path_to(cid, c.entity.position, spot, best_d)
  elseif steer_near(cid, c, st, best, spot, best_d) then
    return "busy"
  end
  st.walking = true
  return "busy"
end

-- A loose item within reach: picked up (instant in the game too).
local function pick_up(e, st, best)
  local moved = e.get_main_inventory().insert(best.stack)
  if moved >= best.stack.count then
    best.destroy()
    inv_watch.gained(e)
  else
    if moved > 0 then
      best.stack.count = best.stack.count - moved
    end
    st.skip[key(best)] = true -- (her inventory is full)
  end
end

-- She mines `best` within reach, from `spot`; left after MINE_TICKS (STUCK_MINE_TICKS from
-- the stuck spot).
-- @return string "busy"
local function mine(cid, c, st, best, spot)
  local e = c.entity
  if not room_for(e.get_main_inventory(), best) then
    -- the inventory is full: she makes room (a relief chest) and goes on -- a build
    -- planned right does not fail for want of a slot (Zdendys)
    stand_down(cid, c, st)
    st.relief = key(best)
    return "busy"
  end
  st.mine_started = st.mine_started or game.tick -- (the mining time counts from here)
  -- (from the stuck spot she tries only a while: the task pool's no-progress backstop is 600 ticks)
  if game.tick - st.mine_started >= (st.reach_ext and M.STUCK_MINE_TICKS or M.MINE_TICKS) then
    -- it does not come down (a full inventory): left, the build fails its check
    st.skip[key(best)] = true
    stand_down(cid, c, st)
    u.log_error(
      string.format(
        "clearing: %s at (%.1f,%.1f) not down after %d ticks -- left",
        best.name,
        best.position.x,
        best.position.y,
        game.tick - st.mine_started
      ),
      "clearing"
    )
    return "busy"
  end
  st.mining = true -- (she works on it: queues_core's backstop waits for a build that does)
  hand_mining.start(cid, e, best, spot)
  return "busy"
end

-- One cycle of work on `best`: the walk to it, then its mining (or the pick-up of a loose
-- item).
-- @return string "busy"
local function work(cid, c, st, best, kind)
  local e = c.entity
  take_target(st, best)
  local waited = game.tick - (st.started or game.tick)
  local reach = st.reach_ext and M.STUCK_REACH or M.REACH
  local spot = reach_point(best, e.position)
  local best_d = u.distance(e.position, spot)
  if best_d > reach then
    return walk_closer(cid, c, st, best, spot, best_d, waited)
  end
  stop_walk(cid, e, st)
  if kind == "item" then
    pick_up(e, st, best)
    return "busy"
  end
  return mine(cid, c, st, best, spot)
end

-- How many trees, rocks and loose items lie on the footprint of `entity_name` at
-- `position` now (what a clearing of it has to work through).
function M.count_on(surf, entity_name, position, direction)
  local area = footprint(entity_name, position, direction)
  if not area then
    return 0
  end
  return surf.count_entities_filtered { area = area, type = OBSTACLE_TYPES }
    + surf.count_entities_filtered { area = area, type = "item-entity" }
end

-- What of `area` she clears next: the nearest tree, rock or (unless `leave_items`) loose item that
-- is not given up, and its kind -- nil when none is left.
local function next_in(e, st, area, leave_items)
  local surf = e.surface
  local function open(o)
    return o.valid and not st.skip[key(o)]
  end
  local found = surf.find_entities_filtered { area = area, type = OBSTACLE_TYPES }
  local best = closest_in(found, e.position, open)
  if leave_items then
    return best, "obstacle"
  end
  local lying = surf.find_entities_filtered { area = area, type = "item-entity" }
  local item = closest_in(lying, e.position, function(it)
    return open(it) and it.stack and it.stack.valid_for_read
  end)
  if item and (not best or u.distance(e.position, item.position) < u.distance(e.position, best.position)) then
    return item, "item"
  end
  return best, "obstacle"
end

-- Whether a tree or rock stands in `area`.
function M.blocked(surf, area)
  return surf.count_entities_filtered { area = area, type = OBSTACLE_TYPES } > 0
end

-- One cycle of the clearing of `area`: the one loop over what stands in a way.
-- @param st table the caller's state for this area (a fresh {} per area); st.cleared: how many
--   came down so far
-- @param opts table|nil {leave_items = true}: loose items stay where they lie
-- @return string "busy" (call again next cycle) or "done"
function M.step_area(cid, c, st, area, opts)
  if prelude(cid, c, st) then
    return "busy"
  end
  local best, kind = next_in(c.entity, st, area, opts and opts.leave_items)
  if not best then
    stand_down(cid, c, st)
    return "done"
  end
  return work(cid, c, st, best, kind)
end

-- One cycle of the clearing of the footprint of `entity_name` at `position` (step_area).
-- @return string "busy" (call again next cycle) or "done"
function M.step(cid, c, st, entity_name, position, direction)
  local area = footprint(entity_name, position, direction)
  if not area then
    return "done"
  end
  return M.step_area(cid, c, st, area)
end

-- One cycle of felling the one tree `target`: she walks to it and mines it with the
-- engine's mining, her own mining speed (the wood chop of the task pool's ensure_item).
-- @param st table the caller's state for this tree (a fresh {} per tree)
-- @return string "busy" (call again next cycle) or "done": the tree is down -- or left
--   standing (not reached, not mined in time): the caller reads target.valid
function M.step_target(cid, c, st, target)
  if prelude(cid, c, st) then
    return "busy"
  end
  if not target.valid or st.skip[key(target)] then
    stand_down(cid, c, st)
    return "done"
  end
  return work(cid, c, st, target, "obstacle")
end

-- Her mining stops at once, and her walk when it is the clearing's own or one the job `by` set (its
-- setter's name in commands/walk.lua): a task, a build or a lay that ends or is cancelled
-- mid-clearing, which nothing else resets. Her walk of any other job -- a fight that took her
-- meanwhile -- goes on.
function M.release(cid, c, by)
  hand_mining.stop(cid, c.entity)
  if walks.stop_of(cid, "clearing") or walks.stop_of(cid, by) then
    walks.still(c.entity)
  end
end

return M

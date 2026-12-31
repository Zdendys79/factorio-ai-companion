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
-- skipped after a bound, so the build then fails its collision check as before). A caller that
-- ends or leaves the clearing before "done" stops it by commands/job_release.lua.
local u = require("commands.init")
local faults = require("commands.faults")
local Surplus = require("commands.upkeep_surplus")
local Room = require("commands.upkeep_room")
local rail_parts = require("commands.rail_parts")
local body_collision = require("commands.body_collision")
local walks = require("commands.walk")
local walk_end = require("commands.walk_end")
local nest_way = require("commands.walk_nest_way")
local stand_spot = require("commands.stand_spot")
local hand_mining = require("commands.hand_mining")
local clearable = require("commands.clearable")
local felling = require("commands.felling")
local ground_pick = require("commands.ground_pick")
local machine_fill = require("commands.machine_fill")

local M = {}

-- her walk is aimed this near the obstacle, on her side of it; it ends within her reach of the obstacle
-- (stand_spot.walk_in_passing)
local AIM_NEAR = 0.3
M.WALK_TICKS = 1200 -- the longest she walks toward one obstacle
-- a tree she cannot get nearer to is mined from this far (its selection box is ~0.4 round it)
M.STUCK_REACH = 3.1
-- the longest she mines from the stuck spot (a tree ~66 ticks; a build's no-progress
-- backstop pauses while she mines -- queues_core.update_stale)
M.STUCK_MINE_TICKS = 150
-- a walk that brings her no NEARER_TILES nearer to the obstacle this long: she tries from here, then
-- leaves the obstacle
M.PATH_STUCK_TICKS = 200
local NEARER_TILES = 0.3
local key = clearable.key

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

local CHEST_REACH = 8 -- she inserts into a chest this near without a walk
M.ROOM_TICKS = 3600 -- the longest she waits for a chest (the planner asked for one)
-- the longest walk to a chest (a deadline scaled by its distance, u.approach_deadline): one
-- within upkeep_surplus.RADIUS always fits; a farther one is left to her upkeep
M.RELIEF_WALK_TICKS = Surplus.RADIUS * u.APPROACH_TICKS_PER_TILE
-- the longest the work on one target lasts in all: its walk, its mining, a relief and the walk back
M.TARGET_TICKS = 2 * M.WALK_TICKS + felling.MINE_TICKS + M.ROOM_TICKS + M.RELIEF_WALK_TICKS

-- Her walk toward a target (an obstacle, a chest) stops.
local function stop_walk(cid, e, st)
  if st.walking then
    walks.stop(cid, e)
    st.walking = false
  end
end

-- The room is left to her upkeep (a room request: its put-away walks her to a chest as a task of its
-- own) for the empty slots the obstacle takes, `ticks` the longest it is asked for, and the obstacle is
-- left: `why` told.
-- @return string "none"
local function leave_room_to_upkeep(cid, st, ticks, why)
  Room.request(cid, st.relief_slots or 1, ticks, "clearing: her inventory full, " .. why)
  u.log_error(
    "clearing: her inventory is full and " .. why .. " -- left to her upkeep, the obstacle is left",
    "clearing"
  )
  return "none"
end

-- Her walk to the relief chest `chest`, planned round the seen nests and camps: started with a
-- deadline scaled by its way (u.approach_deadline) when that fits RELIEF_WALK_TICKS -- the walker
-- ends within 2 tiles of its target --, given up past it (moved on by the walk's grace); a chest
-- farther off (the clearing's own bounds would end the walk half-way) or with no safe way is never
-- walked to from here (leave_room_to_upkeep).
-- @return string "busy" (walking) or "none" (gave up)
local function walk_to_chest(cid, e, st, chest)
  local at = chest.position
  if st.room_walk_until then
    if game.tick < st.room_walk_until + u.walk_grace(cid) then
      return "busy"
    end
    local text = "the walk to the chest at (%.1f,%.1f) ran past its deadline -- the obstacle is left"
    u.log_error("clearing: " .. string.format(text, at.x, at.y), "clearing")
    return "none"
  end
  local spot = { x = at.x, y = at.y + 1.5 }
  local ways, refused = nest_way.plan(e, spot)
  local length = walks.way_length(e.position, ways or {}, at)
  local deadline = u.approach_deadline(e.position, at, length)
  if not ways then
    return leave_room_to_upkeep(cid, st, deadline - game.tick, "no safe way leads to its chest: " .. refused)
  elseif deadline - game.tick > M.RELIEF_WALK_TICKS then
    local why = string.format("the chest with room lies %d tiles off", math.floor(length))
    return leave_room_to_upkeep(cid, st, deadline - game.tick, why)
  end
  walks.set(cid, nest_way.routed(ways, { target = spot }), "clearing")
  st.walking, st.room_walk_until = true, deadline
  return "busy"
end

-- What goes for room, how much and into which chest: her put-away's one answer
-- (upkeep_surplus.room_offer) -- kept while she walks to its chest and that chest takes the item; at the
-- chest only how much of it may go is judged anew. Another chest than the one she walks to ends that
-- walk: the next one has its own way and deadline.
local function offer_of(cid, c, st)
  local kept = st.offer
  local box = kept and kept.box
  local stands = box and box.valid
  if stands and u.distance(c.entity.position, box.position) > CHEST_REACH then
    if Surplus.room_in(box, kept.item) > 0 then
      return kept
    end
  end
  st.offer = Surplus.room_offer(cid, c, kept, st.relief_slots)
  local same = stands and st.offer and st.offer.box == box
  if st.room_walk_until and not same then
    stop_walk(cid, c.entity, st)
    st.room_walk_until = nil
  end
  return st.offer
end

-- `offer.count` of `offer.item` from her inventory into the chest `offer.box` in her reach: how many
-- went in.
local function put_away(c, offer)
  local chest = offer.box
  local put = machine_fill.put(c, chest, offer.item, offer.count) or 0
  local text = "clearing: her inventory was full -- %d %s put into the chest at (%.1f,%.1f)"
  local tell = put > 0 and faults.usual or u.log_error
  tell(string.format(text, put, offer.item, chest.position.x, chest.position.y), "clearing")
  return put
end

-- Her inventory is full: she frees it herself, the mod's own business (Zdendys: Python
-- is only told she has nowhere to put things). What may go (offer_of) goes into its chest --
-- inserted from where she stands within her reach, else she walks to it (walk_to_chest);
-- with no chest with room anywhere Python is asked for one and she waits, bounded by
-- ROOM_TICKS; with nothing that may go the obstacle is left, the room to her upkeep.
-- @return string "done" (the slots the obstacle takes are free: st.relief_slots), "busy" (walking /
-- waiting / more to give), "none" (gave up)
local function make_room(cid, c, st)
  local e = c.entity
  st.room_since = st.room_since or game.tick
  local offer = offer_of(cid, c, st)
  if not st.room_walk_until and game.tick - st.room_since >= M.ROOM_TICKS then
    local what = offer and string.format("%d %s", offer.count or 0, offer.item) or "none"
    local text = "clearing: her inventory is full and nothing took her surplus (%s) in %d ticks -- it is left"
    u.log_error(string.format(text, what, M.ROOM_TICKS), "clearing")
    return "none"
  end
  if not offer then
    local why = "nothing she holds may go (" .. Surplus.ALL_STAYS .. ")"
    return leave_room_to_upkeep(cid, st, M.ROOM_TICKS, why)
  end
  if offer.box and u.distance(e.position, offer.box.position) > CHEST_REACH then
    return walk_to_chest(cid, e, st, offer.box)
  end
  stop_walk(cid, e, st)
  st.room_walk_until = nil
  if not offer.box then
    return "busy" -- (Python asked: she waits, bounded by ROOM_TICKS again)
  end
  if put_away(c, offer) == 0 then
    return "busy" -- (a full chest keeps the ROOM_TICKS clock running)
  end
  st.room_since, st.offer = nil, nil
  if st.relief_slots and e.get_main_inventory().count_empty_stacks() < st.relief_slots then
    return "busy" -- (the next item from where she stands, not one walk from the obstacle for each)
  end
  return "done"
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
    st.relief, st.room_since, st.room_walk_until, st.offer = nil, nil, nil, nil
    st.target = nil -- (she stands at a chest now: the walk back has a clock of its own)
    return true
  end
  if st.target and not st.target.valid then
    -- (it came down: its wood or stone is in her inventory)
    st.target = nil
    st.cleared = (st.cleared or 0) + 1
  end
  return false
end

-- A new target: the work state of the one before is reset.
local function take_target(st, best)
  if st.target ~= best then
    st.target, st.mining = best, nil
    st.walk, st.reach_ext = nil, nil
    st.path_gap = nil
    st.started = game.tick
  end
end

-- How near she must come to the target: her reach of it, or the stuck spot's once she tried to.
local function reach_of(st)
  return st.reach_ext and M.STUCK_REACH or felling.REACH
end

-- The walker takes her toward `spot` (`d` tiles from `p`, her position): to a point AIM_NEAR from it, on
-- her side, ended within her reach of it -- the clearing's own walk, kept while it runs; a walk of the
-- job that clears (a lay's on to its next piece) gives way to it.
local function path_to(cid, st, p, spot, d)
  if walks.is_mine(cid, st.walk) then
    return
  end
  local aim = {
    x = spot.x + (p.x - spot.x) / d * AIM_NEAR,
    y = spot.y + (p.y - spot.y) / d * AIM_NEAR,
  }
  st.walk = walks.set(cid, stand_spot.walk_in_passing(aim, reach_of(st), spot), "clearing")
end

-- Whether the clearing's walk, within her reach of the target already, goes on to where she may stop: mined
-- from a belt or a rail she passes, the target would be left half done (stand_spot.tick sends her off).
local function walks_to_stand(cid, st, e)
  return walks.is_mine(cid, st.walk) and st.walk.stand_ok == true and not stand_spot.may_stop(e)
end

-- Why: she has one pair of hands. A walk that goes on while she stands at her target -- the lay's to its next
-- piece, a step off a belt -- fells what stands in ITS way (walk_clearing.lua): the two take the selection
-- from each other every cycle and neither thing ever comes down.
-- What: whether her hands are free for the target `best` in her reach: any walk ends here, but for a step off
-- to a spot `best` can be mined from as well, which comes to its end first (bounded: stand_spot).
local function hands_free(cid, st, e, best)
  local walk = walks.get(cid)
  if walk and walk.step_off_until and not stand_spot.only_in_passing(e, best) then
    return false
  end
  if walk then
    walk_end.note_taken(cid, { by = "clearing" }) -- (the controller's waiter reads its end now)
    walks.stop(cid, e)
  end
  stop_walk(cid, e, st)
  return true
end

-- Why: a walk that gets her no nearer is left sooner than the no-progress backstop of the queues and
-- the lay (queues_core.UNIVERSAL_STALE_TICKS), which would fail the whole build; and steps to and fro
-- before the obstacle are no way made. What: whether she, `gap` tiles from the target now, came no
-- nearer to it than she was before (st.path_gap) for PATH_STUCK_TICKS of her walk and what its route
-- leads round (init.lua walk_grace); the time she waits for the route or fells what stands in its way
-- is none of it.
local function walk_stuck(cid, st, e, gap)
  -- (no ticks counted yet: a new target)
  if not st.path_gap or gap <= st.path_gap - NEARER_TILES then
    st.path_gap, st.path_ticks = gap, 0
    return false
  end
  local walk = walks.get(cid)
  if not (walk and walk.path_pending) and not e.mining_state.mining then
    st.path_ticks = st.path_ticks + u.WALK_UPDATE_TICKS
  end
  return st.path_ticks >= M.PATH_STUCK_TICKS + u.walk_grace(cid)
end

-- She walks closer to `best`, `best_d` tiles off at `spot`; it is left after WALK_TICKS, or once her walk
-- is stuck (walk_stuck) -- tried from where she stands first when that is within STUCK_REACH.
-- @return string "busy"
local function walk_closer(cid, c, st, best, spot, best_d, waited)
  local late = waited >= M.WALK_TICKS and string.format("not reached in %d ticks", waited) or nil
  local stuck = not late and walk_stuck(cid, st, c.entity, best_d)
  local why = late or stuck and string.format("the walk got her no nearer in %d ticks", st.path_ticks)
  if not why then
    path_to(cid, st, c.entity.position, spot, best_d)
    st.walking = true
    return "busy"
  end
  stand_down(cid, c, st)
  st.walk, st.path_gap = nil, nil
  if stuck and best_d <= M.STUCK_REACH and not st.reach_ext then
    -- (the engine mines a tree from its selection box, a little farther than REACH)
    st.reach_ext = true
    return "busy"
  end
  st.skip[key(best)] = true
  u.log_error(
    string.format(
      "clearing: %s at (%.1f,%.1f) %.1f tiles off, %s -- left",
      best.name,
      best.position.x,
      best.position.y,
      best_d,
      why
    ),
    "clearing"
  )
  return "busy"
end

-- A loose item within reach: picked up (instant in the game too); one that does not fit whole is
-- left, her inventory is full (told).
local function pick_up(e, st, best)
  local _, gone = ground_pick.take(e.get_main_inventory(), best)
  if gone then
    return
  end
  st.skip[key(best)] = true
  local text = "clearing: %d %s at (%.1f,%.1f) left on the ground: her inventory is full"
  local at = best.position
  u.log_error(string.format(text, best.stack.count, best.stack.name, at.x, at.y), "clearing")
end

-- The clearing's cycle of mining `best` from `spot` (from the stuck spot only a while: the task
-- pool's no-progress backstop is 600 ticks): with her inventory full she makes room and goes on -- a
-- build planned right does not fail for want of a slot (Zdendys); one that does not come down is
-- left, and the build then fails its check.
-- @return string "busy"
local function mine(cid, c, st, best, spot)
  st.clock = st.clock or {}
  local most = st.reach_ext and M.STUCK_MINE_TICKS or nil
  local answer = felling.mine(cid, c.entity, st.clock, best, spot, most)
  if answer == "mining" then
    st.mining = true -- (she works on it: queues_core's backstop waits for a build that does)
    return "busy"
  end
  stand_down(cid, c, st)
  if answer == "full" then
    st.relief, st.relief_slots = key(best), Room.slots_for(c.entity.get_main_inventory(), best)
    return "busy"
  end
  st.skip[key(best)] = true
  u.log_error(
    string.format(
      "clearing: %s at (%.1f,%.1f) not down after %d ticks -- left",
      best.name,
      best.position.x,
      best.position.y,
      game.tick - st.clock.since
    ),
    "clearing"
  )
  return "busy"
end

-- One cycle of work on `best`: the walk to it, then its mining (or the pick-up of a loose
-- item).
-- @return string "busy"
local function work(cid, c, st, best)
  local e = c.entity
  take_target(st, best)
  local waited = game.tick - (st.started or game.tick)
  local reach = reach_of(st)
  local spot = felling.reach_point(best, e.position)
  local best_d = u.distance(e.position, spot)
  if best_d > reach or walks_to_stand(cid, st, e) then
    return walk_closer(cid, c, st, best, spot, best_d, waited)
  end
  if not hands_free(cid, st, e, best) then
    return "busy"
  end
  if best.type == clearable.LYING then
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
  return clearable.count(surf, area)
end

-- The loose items on the footprint of `entity_name` now.
local function lying_on(surf, entity_name, position, direction)
  local area = footprint(entity_name, position, direction)
  return area and surf.find_entities_filtered({ area = area, type = clearable.LYING }) or {}
end

-- Where loose items lie on the footprint of `entity_name` now, entered in `lain`: what laid one there -- an
-- inserter or a drill whose machine is gone -- lays the next one on the same spot.
function M.note_lying(surf, lain, entity_name, position, direction)
  for _, item in ipairs(lying_on(surf, entity_name, position, direction)) do
    lain[key(item)] = { x = item.position.x, y = item.position.y }
  end
end

-- Why: picked up any tick before the placement, such an item lies there again when the piece is tried.
-- What: the loose items on the footprint of `entity_name` within the reach of `e` (her character) picked up
-- now, for a placement in this very tick; what lies farther off or does not fit into her inventory stays.
function M.take_lying(e, entity_name, position, direction)
  for _, item in ipairs(lying_on(e.surface, entity_name, position, direction)) do
    if u.distance(e.position, item.position) <= felling.REACH then
      ground_pick.take(e.get_main_inventory(), item)
    end
  end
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
  local e = c.entity
  local best = clearable.nearest(e.surface, e.position, area, st.skip, opts and opts.leave_items)
  if not best then
    stand_down(cid, c, st)
    return "done"
  end
  return work(cid, c, st, best)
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
  return work(cid, c, st, target)
end

return M

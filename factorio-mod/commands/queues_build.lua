-- AI Companion -- BUILD queue (2026-07-19 size-refactor split out of
-- queues.lua). Its spots and bounds: queues_build_spots.lua; its BUILDING state:
-- queues_build_place.lua.

local u = require("commands.init")
local core = require("commands.queues_core")
local clearing = require("commands.clearing")
local body_collision = require("commands.body_collision")
local build_area = require("commands.build_area")
local keep_off = require("commands.keep_off")
local rail_parts = require("commands.rail_parts")
local spots = require("commands.queues_build_spots")
local place = require("commands.queues_build_place")
local stand_spot = require("commands.stand_spot")
local walks = require("commands.walk")
local walk_path = require("commands.walk_path")
local step_cause = require("commands.step_cause")

local valid_companion = core.valid_companion
local process_queue = core.process_queue

local M = {}

-- Start a smart build: auto-approach + auto-clear + place
-- State machine: approaching -> clearing -> building -> done

-- `filter` (0.16.186, optional): an inserter's item filter -- one item or several, "a|b"
-- (inserter_filter.items) -- set as it is placed.
-- `ug` (0.16.191, optional): an underground belt's side, "input" or "output" (a raw
-- place step can carry it too, so it is checked here, not only by build_plan.lua).
-- The keep-off owners whose ground no build takes but their own pieces (Python's
-- keep_off.PLANT_GROWTH_KEEP_OFF: the steam plant's next columns -- smokes 1124u-y, a belt, two
-- poles and a coal tap's inserter took a column's spot, one placer after another); the
-- entities each owner's own builds place there. A piece laid again where it stood (start_build's
-- `restores`: a failed build's put-back) takes no new ground and is let in: else a belt cut there stays cut.
M.STRICT_KEEP_OFF = { ["plant-growth"] = { boiler = true, ["steam-engine"] = true, pipe = true } }

-- The strict keep-off owner whose ground (x, y) lies on and that `entity_name` is not one of
-- its own pieces of, or nil.
local function kept_off(entity_name, x, y)
  for owner, own in pairs(M.STRICT_KEEP_OFF) do
    if not own[entity_name] and keep_off.covers(x, y, (storage.keep_off or {})[owner]) then
      return owner
    end
  end
  return nil
end

-- Why a build of `entity_name` is refused before it starts (each nil when not): a bad
-- underground side; outside the build area (logged); the strict keep-off ground; too few
-- of the item that places it.
local function ug_refusal(entity_name, ug)
  if ug == nil then
    return nil
  end
  local proto = prototypes.entity[entity_name]
  if ug ~= "input" and ug ~= "output" then
    return "ug must be input or output, not " .. tostring(ug)
  end
  if not proto or proto.type ~= "underground-belt" then
    return entity_name .. " is no underground belt (ug)"
  end
  return nil
end

-- Why the ground outside the build area takes no `entity_name` of companion `c` at `position`, or nil.
-- Two have no such bound: a rail, signal or stop (factorio-ai game rules 105, 106), and the scout's own
-- chest (build_area.scouts_chest).
local function ground_refusal(c, entity_name, position, dir)
  local at = { x = position.x or position[1], y = position.y or position[2] }
  local unbound = rail_parts.is_rail(entity_name) or build_area.scouts_chest(c, entity_name)
  local outside = not unbound and build_area.refusal(entity_name, at, dir)
  if outside then
    u.log_error("build queue: " .. outside, "build_queue")
    return outside
  end
  return nil
end

local function kept_off_refusal(entity_name, position)
  local owner = kept_off(entity_name, position.x or position[1], position.y or position[2])
  if owner then
    return "kept off: the ground of " .. owner .. " takes no " .. entity_name
  end
  return nil
end

-- Why she cannot place `entity_name` from what she holds, and its cause (step_cause.lua), or nil (the
-- item that places it: its own, or a rail's "rail", several for a curved one).
local function items_refusal(c, entity_name, item, item_count)
  local missing = item_count - c.entity.get_main_inventory().get_item_count(item)
  if missing <= 0 then
    return nil
  end
  local cause = step_cause.short(item, missing)
  if item == entity_name then
    return "No " .. entity_name .. " in inventory", cause
  end
  return string.format("No %s in inventory (%d for %s)", item, item_count, entity_name), cause
end

function M.start_build(
  cid,
  entity_name,
  position,
  direction,
  mirror,
  filter,
  ug,
  chest,
  bounds,
  splitter,
  restores
)
  local c = valid_companion(cid)
  if not c then
    return { error = "Invalid companion" }
  end
  local dir = direction or defines.direction.north
  local item, item_count = rail_parts.item_of(entity_name)
  local refusal, cause = (position and not restores and kept_off_refusal(entity_name, position))
    or ug_refusal(entity_name, ug)
    or (position and ground_refusal(c, entity_name, position, dir)), nil
  if not refusal then
    refusal, cause = items_refusal(c, entity_name, item, item_count)
  end
  if refusal then
    return { error = refusal, cause = cause }
  end

  -- Find safe approach position and start walking there
  local build_reach = c.entity.build_distance or 10
  local approach = spots.find_approach_pos(c.entity, position, build_reach)
  walks.set(cid, stand_spot.walk(approach, build_reach, position), "build approach")

  storage.build_queues[cid] = {
    entity = entity_name,
    -- item, item_count: what one placement spends (rail_parts.item_of)
    item = item,
    item_count = item_count,
    position = position,
    direction = dir,
    -- mirror (2026-07-18, coal-mining-row task): horizontal mirroring for
    -- directional entities that support it (live-verified: burner-mining-
    -- drill's own drop_position flips to the opposite side of its footprint
    -- when mirror=true, same direction otherwise -- needed so a drill tapping
    -- a shared belt from the OPPOSITE side still ejects onto the same
    -- absolute side as one tapping from the near side, instead of the plain
    -- 180-degree rotation's mirrored-through-center result). nil for every
    -- OTHER existing caller (never set) -- Factorio's own create_entity/
    -- can_place_entity treat a nil mirror field identically to omitting it,
    -- so this is a no-op for all pre-existing build_queues use.
    mirror = mirror or nil,
    filter = filter,
    -- splitter: {output, filter} -- a splitter's settings (splitter_settings)
    splitter = splitter,
    -- chest: {role, item} -- a chest's role, registered as it is placed (chest_roles)
    chest = chest,
    -- ug: an underground belt's side ("input" | "output" | nil) -- create_entity's
    -- type only (can_place_entity takes none); nil for every other build
    ug = ug,
    -- bounds: the build's bounds (escape.lua) a placed piece must not close her in; nil for
    -- a single build (its own box and a ring are used)
    escape_bounds = bounds,
    approach = approach,
    state = "approaching",
    tick_start = game.tick,
    -- run_start_tick (2026-07-28, action-timing instrumentation, batch 2): a
    -- SEPARATE field from tick_start, which this domain reuses/resets at
    -- several state transitions (clearing->building, approaching-retry) to
    -- drive get_build_status's own progress percentage -- unusable as a
    -- stable whole-run marker. This domain already has a "done"/"failed"
    -- freeze grace period (get_build_status consumes it exactly once before
    -- deleting), so run_end_tick (set at each terminal transition below) is
    -- reliably readable by the next poll.
    run_start_tick = game.tick,
    -- Bounded deadline for the approach walk (2026-07-07, live-caught via
    -- task_pool.lua: a companion that couldn't physically reach the build target
    -- left this queue stuck in "approaching" forever -- CLAUDE.md checklist item
    -- #3, this was the ONE async queue in this file missing the deadline every
    -- other one (tick_gather_queues/belt_connect) already has).
    -- Same distance-scaled formula as those: 25 ticks/tile, floor 1800.
    approach_deadline = u.approach_deadline(c.entity.position, approach),
  }

  return { started = true, entity = entity_name, position = position, state = "approaching" }
end

-- Whether her walk onto the spot of a step aside (spots.step_to) still runs, a route leads there and its
-- deadline, moved on by the walk's grace, is not over.
local function steps_aside(cid, q)
  local walk = walks.get(cid)
  return walk ~= nil and not walk_path.no_route(walk) and game.tick < q.step_away_deadline + u.walk_grace(cid)
end

-- Her walk to a spot of the build's own choice (step_to) is over: the build goes on from where she stands --
-- or, led out of its reach, from a fresh approach.
local function go_on(cid, q, c, reach)
  if u.distance(c.entity.position, q.position) > reach then
    spots.reapproach(cid, c, q, reach)
    return
  end
  q.approach = c.entity.position
  q.state = "approaching"
  q.escape_checked = nil
  q.approach_deadline = u.approach_deadline(c.entity.position, q.position)
end

-- ESCAPING (factorio-ai P7): she walks onto the spot from which the piece keeps her way out, then the
-- build goes on from where she stands -- or, led out of its reach by a walk that found no way, from a
-- fresh approach.
local function escaping(cid, q, c, _surf, reach)
  if steps_aside(cid, q) then
    return
  end
  walks.stop(cid, c.entity)
  -- (a walk that found no spot to stop on is this state's end, no failure of the approach)
  stand_spot.no_stand_of(cid)
  go_on(cid, q, c, reach)
end

-- How her step aside ended, for the failure of a build she still stands on (own_body_blocks).
local function step_end(cid, near)
  if not near then
    return "off it"
  end
  local walk = walks.get(cid)
  return walk == nil and "its walk over" or walk_path.no_route(walk) or "out of time"
end

-- STEPPING_AWAY: she walks off the build's footprint, until her body is spots.STEP_CLEAR off it on a spot
-- she may stop on (from a belt beside it the walk to a better spot led her over the footprint again) and,
-- sent to where she reaches what lay on it, in that reach, her walk ended or its deadline passed; then the
-- placement is tried afresh from there: no walk leads back over it.
local function stepping_away(cid, q, c, _surf, reach)
  local near = body_collision.blocks(c.entity, q.entity, q.position, q.direction, spots.STEP_CLEAR)
  local on = near or spots.steps_on_for_lain(q, c.entity.position) or not stand_spot.may_stop(c.entity)
  if on and steps_aside(cid, q) then
    return
  end
  q.step_ends = (q.step_ends and q.step_ends .. ", then " or "")
    .. string.format("%s at (%.1f,%.1f)", step_end(cid, near), c.entity.position.x, c.entity.position.y)
  walks.stop(cid, c.entity)
  stand_spot.no_stand_of(cid) -- (a walk aside that found no spot is no failure of the approach)
  if near then -- (no way off by that spot: another walk, not the same one again)
    spots.reapproach(cid, c, q, reach)
    return
  end
  go_on(cid, q, c, reach)
end

-- In reach and on a spot she may stop on (commands/stand_spot.lua: never a belt -- it carried
-- her out of reach during the BUILD_TICKS wait -- nor a rail), and not where her walk crosses the build's
-- own footprint (stopped there she blocks it herself, each time anew); else, her walk over (the walker
-- stops up to 2 tiles short of its spot), she walks on toward a free spot within reach.
local function ready_to_build(cid, q, c, reach)
  if u.distance(c.entity.position, q.position) > reach then
    return false
  end
  local walk = walks.get(cid)
  local crosses = walk ~= nil and body_collision.blocks(c.entity, q.entity, q.position, q.direction)
  local ready = not crosses and stand_spot.may_stop(c.entity)
  if not ready and walk == nil then
    local approach = spots.find_approach_pos(c.entity, q.position, reach)
    walks.set(cid, stand_spot.walk(approach, reach, q.position), "build approach")
  end
  return ready
end

-- Her walk ended with no spot to stop on within reach of the build (stand_spot.no_stand_of):
-- the build fails with that reason at once. True when it failed.
local function no_stand_failed(cid, q)
  local why = walks.get(cid) == nil and stand_spot.no_stand_of(cid)
  if not why then
    return false
  end
  local at = string.format("(%s,%s)", q.position.x, q.position.y)
  spots.fail(q, "cannot stand within reach of the build target " .. at .. ": " .. why)
  return true
end

-- APPROACHING: wait until character is within build reach of target
local function approaching(cid, q, c, _surf, reach)
  if no_stand_failed(cid, q) then
    return
  end
  if ready_to_build(cid, q, c, reach) then
    walks.stop(cid, c.entity)
    q.state = "clearing"
    return
  end
  local no_route = walk_path.no_route(walks.get(cid))
  if no_route or game.tick >= q.approach_deadline + u.walk_grace(cid) then
    local at = "(" .. q.position.x .. "," .. q.position.y .. ")"
    spots.fail(q, "cannot reach build target " .. at .. (no_route and ": " .. no_route or ""))
  end
end

-- The clearing is done: her body off the footprint first, then the BUILDING state.
local function cleared(cid, q, c)
  q.clear = nil
  -- (the clearing walked her onto the footprint: off it before the placement -- free
  -- while the clearing worked on something there, within q.free_step_offs; else
  -- counted, the building state below failing the build once they are spent)
  local worked = q.clear_worked and (q.free_step_offs or 0) > 0
  q.clear_worked = nil
  if
    body_collision.blocks(c.entity, q.entity, q.position, q.direction)
    and (worked or (q.self_collision_step_away_count or 0) < spots.MAX_SELF_COLLISION_STEP_AWAY)
    and spots.step_off_footprint(cid, c, q, not worked)
  then
    if worked then
      q.free_step_offs = q.free_step_offs - 1
    end
    return
  end
  q.state = "building"
  q.tick_start = game.tick
  -- Fresh collision-retry window for THIS building attempt (2026-07-13): without
  -- this reset, a stale collision_retry_deadline left over from an EARLIER failed
  -- attempt (e.g. the one that just triggered a self-collision step-away and
  -- re-approach below) would already be in the past the moment we re-enter
  -- BUILDING, making the very next can_place_entity check think its 60-tick
  -- retry budget is already exhausted -- defeating the step-away fix entirely
  -- (it would immediately re-evaluate self-collision/fail again with zero actual
  -- retry ticks elapsed).
  q.collision_retry_deadline = nil
  q.collision_clear_until, q.clear_target, q.collision_clear_left = nil, nil, nil
  return
end

-- CLEARING: remove trees/rocks from build footprint
local function clearing_state(cid, q, c, surf)
  -- she clears the footprint herself (commands/clearing.lua: walks to each tree, rock
  -- or loose item, stands within reach and mines it in real time -- Zdendys: the
  -- trees were removed from afar without her moving: cheating)
  q.clear_skip = q.clear_skip or {} -- (what she gave up on stays given up)
  if not q.clear then
    q.clear = { skip = q.clear_skip }
    -- (the step-offs a clearing that walked her onto the footprint may cost without
    -- counting: one for each tree, rock or loose item on it at the build's first
    -- clearing -- each is cleared or given up once)
    q.free_step_offs = q.free_step_offs or clearing.count_on(surf, q.entity, q.position, q.direction)
  end
  if q.clear.target then
    q.clear_worked = true
  end
  spots.note_lain(surf, q)
  if clearing.step(cid, c, q.clear, q.entity, q.position, q.direction) == "busy" then
    -- (she is making room in her inventory for what she mines: a wait the clearing
    -- itself bounds -- clearing.ROOM_TICKS -- not a stall for the stale backstop)
    if q.clear and q.clear.relief then
      q._stale_ticks = 0
    end
    return
  end
  cleared(cid, q, c)
end

local STATES = {
  escaping = escaping,
  stepping_away = stepping_away,
  approaching = approaching,
  clearing = clearing_state,
  building = place.tick,
}

-- A build a fight held goes on from where she stands now: a fresh way to it and its deadline.
local function approach_afresh(cid, q, c)
  q.clear = nil
  spots.reapproach(cid, c, q, c.entity.build_distance or 10)
end

function M.tick_build_queues()
  process_queue("build_queues", function(cid, q, c)
    -- TERMINAL: sit here (do nothing more) until get_build_status consumes+clears this entry.
    -- Returning true immediately on failure used to delete the queue in the SAME tick it was set,
    -- so a Python poll a moment later saw plain "active:false" -- indistinguishable from success
    -- (place_smart then reported {"placed": true} for a build that never happened; the entity was
    -- never created, e.g. collision or item consumed mid-walk). Now the failure reason survives
    -- until it is actually read.
    if q.state == "done" or q.state == "failed" then
      return false
    end
    local state = STATES[q.state]
    if state then
      state(cid, q, c, c.entity.surface, c.entity.build_distance or 10)
      return false
    end
    q.run_end_tick = game.tick
    return true
  end, approach_afresh)
end

function M.get_build_status(cid)
  local q = storage.build_queues[cid]
  if not q then
    return { active = false }
  end
  -- Terminal states are consumed HERE (not by tick_build_queues) so the result -- success OR the
  -- failure reason -- survives long enough for a Python poll to actually read it. Previously the
  -- queue was deleted the same tick a failure was detected, so the NEXT poll just saw plain
  -- "active:false" (indistinguishable from success) and place_smart reported a build that never
  -- happened as {"placed": true}.
  if q.state == "done" then
    storage.build_queues[cid] = nil
    return {
      active = false,
      placed = true,
      position = q.placed_position,
      direction = q.placed_direction,
      adopted = q.adopted, -- (queues_build_place.adopt: it stood before, the step only took it)
      run_start_tick = q.run_start_tick,
      run_end_tick = q.run_end_tick,
    }
  end
  if q.state == "failed" then
    storage.build_queues[cid] = nil
    return {
      active = false,
      placed = false,
      error = q.failed,
      cause = q.cause,
      run_start_tick = q.run_start_tick,
      run_end_tick = q.run_end_tick,
    }
  end
  local progress = 0
  if q.state == "approaching" then
    progress = 10
  elseif q.state == "stepping_away" then
    progress = 55 -- self-collision fix, 2026-07-13
  elseif q.state == "escaping" then
    progress = 55 -- the way out kept (escape.lua)
  elseif q.state == "clearing" then
    progress = 50
  elseif q.state == "building" then
    progress = 60 + math.floor((game.tick - q.tick_start) / spots.BUILD_TICKS * 40)
  end
  return {
    active = true,
    entity = q.entity,
    position = q.position,
    state = q.state,
    progress = progress,
  }
end

return M

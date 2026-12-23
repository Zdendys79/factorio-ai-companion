-- The task pool's "place" step (task_pool.lua acting state): its position and direction,
-- a free one of its candidate positions (their footprints cleared by her first), and the
-- build started -- polled to its end in the "building" state.
local u = require("commands.init")
local clearing = require("commands.clearing")
local ledger = require("commands.task_pool_ledger")
local targeting = require("commands.task_pool_targeting")
local queues = require("commands.queues")
local escape = require("commands.escape")
local rail_parts = require("commands.rail_parts")
local lane_check = require("commands.lane_check")
local tick_common = require("commands.task_pool_tick_common")
local ArmsKept = require("commands.arms_kept")

local M = {}

-- The engine direction of the step: its explicit step.dir (simple 0-3) translated, or its
-- step.dir16 (a rail's 16 directions); false (the step failed) for a dir16 out of range.
local function place_direction(cid, active, step)
  local place_dir = 0
  if step.dir ~= nil then
    place_dir = u.dir_map[step.dir]
  end
  if step.dir16 ~= nil then
    if not rail_parts.valid_index(step.dir16) then
      ledger.step_failed(
        active.task_id,
        "place: dir16 must be 0-15",
        active.step_start_tick,
        active.step_start_walked
      )
      storage.active_step[cid] = nil
      return false
    end
    place_dir = rail_parts.direction(step.dir16)
  end
  return true, place_dir
end

-- candidates (2026-07-07, live-caught): a SINGLE precomputed {x,y,dir}
-- position (e.g. an inserter placed 1 tile from a chest read via
-- read_drop_position) can intermittently collide -- observed twice
-- across separate live runs with the EXACT same code on different maps
-- (sub-tile snap variance at that specific spot, not a logic bug). An
-- optional list of {x=,y=,dir=} alternatives lets the caller offer a
-- few nearby fallback spots; the FIRST one that passes can_place_entity
-- is used instead of committing to one fixed spot with no recourse.
-- The first candidate {x, y, dir} the entity can be placed at, or nil.
local function free_candidate(c, step)
  local surf = c.entity.surface
  local chosen = nil
  for _, cand in ipairs(step.candidates) do
    local cdir = u.dir_map[cand.dir or 0]
    if
      surf.can_place_entity {
        name = step.entity,
        position = { x = cand.x, y = cand.y },
        direction = cdir,
        force = c.entity.force,
        mirror = step.mirror,
      }
    then
      chosen = { x = cand.x, y = cand.y, dir = cdir }
      break
    end
  end
  return chosen
end

-- CLEAR FIRST, like a player would (2026-11-05, live-caught: a coal pair's
-- 2nd criss-cross inserter failed "no candidate position free" 3x on the only
-- free gap tile; Zdendys placed it by hand later without trouble). A lying
-- item-entity, a tree or a rock blocks can_place_entity (live A/B test
-- 2026-07-27, see queues_build.lua's clear_build_area) -- start_build clears
-- those from the footprint, but this pre-check ran BEFORE start_build ever
-- got the chance. Clear each candidate's footprint once (mined into the
-- companion's inventory, never destroyed) when it is within build reach,
-- then re-check on the next tick.
-- (she clears them herself, one candidate after another: commands/clearing.lua
-- walks to each tree and mines it in real time -- no removal from afar)
local function clear_candidates(cid, c, active, step)
  local reach = c.entity.build_distance or 10
  active.cand_clear = active.cand_clear or { idx = 1, st = {} }
  local cc = active.cand_clear
  while cc.idx <= #step.candidates do
    local cand = step.candidates[cc.idx]
    if
      u.distance(c.entity.position, cand) <= reach
      and clearing.step(cid, c, cc.st, step.entity, { x = cand.x, y = cand.y }, u.dir_map[cand.dir or 0])
        == "busy"
    then
      return
    end
    cc.idx, cc.st = cc.idx + 1, {}
  end
  active.candidates_cleared = true
end

-- Bounded retry across ticks (2026-07-08, task #35) instead of failing on
-- the FIRST check: live-observed "no candidate position free" 3x across
-- separate runs with the exact same code on different maps, leading
-- hypothesis being a transient/settling-timing collision (sub-tile snap
-- variance, or a moment where something else briefly occupies the tile)
-- rather than a genuine permanent block. can_place_entity is re-evaluated
-- fresh every tick (no caching here), so simply trying again on a LATER
-- tick gives a transient blocker a real chance to clear before giving up
-- -- same "bounded deadline, not instant give-up" pattern already used for
-- approach_deadline elsewhere in this file. 60 ticks is deliberately short
-- (this is meant to catch a passing moment, not wait out a real block) --
-- a genuinely permanent collision still correctly fails, just after a
-- few retries instead of zero.
local function retry_or_fail(cid, active, step)
  active.candidate_retry_deadline = active.candidate_retry_deadline or (game.tick + 60)
  if game.tick < active.candidate_retry_deadline then
    return
  end
  ledger.step_failed(
    active.task_id,
    "no candidate position free for " .. step.entity,
    active.step_start_tick,
    active.step_start_walked
  )
  storage.active_step[cid] = nil
end

-- Handled entirely inline (not via the generic ok/err fall-through below,
-- see the bug note there): start_build's OWN failure is reported
-- immediately (queues.start_build never queues anything in that case, so
-- there is no later "building" state to catch it) -- fail_task here or the
-- task would sit stuck in "acting" forever with active_step never cleared.
-- Returns true when the step's tick ends here (it failed, waits or clears first).
function M.run(cid, c, active, t, step)
  local pos = targeting.step_target_pos(t, step)
  local ok, place_dir = place_direction(cid, active, step)
  if not ok then
    return true
  end
  if step.candidates then
    local chosen = free_candidate(c, step)
    if not chosen and not active.candidates_cleared then
      clear_candidates(cid, c, active, step)
      return true
    end
    if not chosen then
      retry_or_fail(cid, active, step)
      return true
    end
    pos, place_dir = { x = chosen.x, y = chosen.y }, chosen.dir
  end
  -- (a belt piece's planned lanes against the belts ahead of it now: lane_check.lua)
  local dir = math.floor(place_dir / 4) % 4
  local piece = { entity = step.entity, x = pos.x, y = pos.y, dir = dir, ug = step.ug, lanes = step.lanes }
  local lane = lane_check.first(c.entity.surface, { piece })
  if lane then
    step.lane_refusal = lane
    tick_common.fail_step(cid, active, lane_check.reason(lane))
    return true
  end
  -- (her own arms are placed by no build: arms_kept.givable -- the piece waits for its own item)
  local item, count = rail_parts.item_of(step.entity)
  local held = c.entity.get_main_inventory().get_item_count(item)
  if held >= count and ArmsKept.givable(c, item, held, t.steps) < count then
    tick_common.fail_step(cid, active, "place: no " .. item .. " to give but her own arms")
    return true
  end
  -- (the whole plan's bounds: a piece must not close her in them -- escape.lua, rule 93)
  t.escape_bounds = t.escape_bounds or escape.bounds(t.steps)
  local r = queues.start_build(
    cid,
    step.entity,
    pos,
    place_dir,
    step.mirror,
    step.filter,
    step.ug,
    step.chest,
    t.escape_bounds,
    step.splitter
  )
  if r.error then
    ledger.step_failed(active.task_id, r.error, active.step_start_tick, active.step_start_walked)
    storage.active_step[cid] = nil
  else
    -- Poll build_queues to completion via the SEPARATE "building" state
    -- below (own stale-progress backstop, same as every other queue type).
    active.state = "building"
  end
  return false
end

return M

-- The task pool's acting step (task_pool.lua tick): a step acted on by type -- the
-- synchronous ones resolved at once (the cursor on, or the step failed), a lay, a place or
-- an ensure_item handed to its own state -- and the polls of the pick-up ("removing"), the
-- lay ("laying") and the build ("building") a step started.
local u = require("commands.init")
local ledger = require("commands.task_pool_ledger")
local targeting = require("commands.task_pool_targeting")
local steps = require("commands.task_pool_steps")
local queues = require("commands.queues")
local entity_at = require("commands.entity_at")
local machine_steps = require("commands.task_pool_machine_steps")
local lay = require("commands.task_pool_lay")
local pickup = require("commands.task_pool_remove")
local rail_parts = require("commands.rail_parts")
local run_replace = require("commands.task_pool_replace").run_replace
local place = require("commands.task_pool_place")
local fuel_step = require("commands.task_pool_fuel_step")
local module_swap = require("commands.module_swap")
local ensure_step = require("commands.task_pool_ensure_step")
local common = require("commands.task_pool_tick_common")
local reach_steps = require("commands.task_pool_reach_steps")
local swap_belt = require("commands.task_pool_swap_belt")
local step_cause = require("commands.step_cause")

local M = {}

local step_target_pos = targeting.step_target_pos

-- the steps that act on their target by hand, only within her reach (the acting state)
local REACH_STEPS = {
  remove = true,
  fuel = true,
  insert = true,
  set_recipe = true,
  take = true,
  fill = true,
  take_out = true,
  take_belt = true,
  module_swap = true,
  replace = true,
  swap_belt = true,
  wire = true,
  wire_chain = true,
  rotate = true,
  walk = true,
}

-- a step handler that reports no result: its ok and err, and a failure's cause
local function ok_err(run)
  return function(c, t, step)
    local ok, err, cause = run(c, t, step)
    return ok, err, not ok and cause or nil
  end
end

-- the synchronous step handlers by step type: true, nil, result (a fill's {inserted, item,
-- into}, a take_out's {extracted, item} -- reported in step_results), or false, err and its cause
-- (step_cause.lua; nil: none known)
local RUNNERS = {
  fuel = fuel_step.run,
  insert = ok_err(steps.run_insert),
  set_recipe = ok_err(steps.run_set_recipe),
  replace = ok_err(run_replace),
  fill = machine_steps.run_fill,
  take_out = machine_steps.run_take_out,
  take_belt = machine_steps.run_take_belt,
  module_swap = module_swap.run,
  take = ok_err(steps.run_take),
  set_position = ok_err(steps.run_set_position),
  verify_tile = ok_err(steps.run_verify_tile),
  walk = reach_steps.run_walk,
  wire = reach_steps.run_wire,
  wire_chain = reach_steps.run_wire_chain,
  rotate = reach_steps.run_rotate,
}

-- One tick of the pick-up of a "remove" step; true while it goes on (this tick ends).
function M.poll_removing(cid, c, active)
  -- a pick-up in real mining time (task_pool_remove.lua); its end runs through the
  -- acting state below, this same tick, with the result
  local going, done_ok, done_err, cause = pickup.tick(cid, c, active)
  if going then
    return true
  end
  active.remove_result = { ok = done_ok, err = done_err, cause = cause }
  active.state = "acting"
  return false
end

-- A step that acts on a target by hand (remove, fuel, insert, set_recipe, take,
-- fill, take_out, wire, wire_chain, rotate) or a walk acts only
-- within her reach: the walk also ends when the walker gives it up (its queue
-- dropped -- an entity across water), and the step would then reach from any
-- distance (independent review: a pick-up mined from tens of tiles away). Out
-- of reach it fails "Too far". Where it may be done from is targeting.in_reach's answer, the
-- same its walk's goal asks (a wire step: every end within her reach).
-- The "Too far" reason of a step out of her reach and its cause, or nil.
local function too_far(c, active, t, step)
  local reach_pos = REACH_STEPS[step.type] and step_target_pos(t, step)
  local here = c.entity.position
  local far = reach_pos
    and not active.remove_result
    and not targeting.in_reach(c.entity, step, reach_pos, here)
  if not far then
    return nil
  end
  local text = string.format(
    "Too far: %s target (%.1f,%.1f) is %.1f tiles from her at (%.1f,%.1f)%s",
    step.type,
    reach_pos.x,
    reach_pos.y,
    u.distance(here, reach_pos),
    here.x,
    here.y,
    targeting.wire_ends(step) and ", an end of the wire beyond her reach" or ""
  )
  return text, step_cause.unreached(reach_pos, u.distance(here, reach_pos), step_cause.PLACE)
end

-- The "remove" step's target, or why it cannot be picked up: ok, err.
local function begin_remove(c, active, t, step)
  local pos = step_target_pos(t, step)
  local want_dir = rail_parts.valid_index(step.dir16) and rail_parts.direction(step.dir16) or nil
  local target = pos and entity_at.find(c.entity.surface, step.entity, pos, c.entity.force, want_dir)
  local kept = entity_at.kept(target)
  if step.dir16 ~= nil and not want_dir then
    return false, "remove: dir16 must be 0-15"
  elseif not pos then
    return false, "remove: no target position resolved"
  elseif not target then
    -- "Not found" first: a caller tells a part already gone from a real
    -- failure by it (CompanionAPI.pick_up)
    return false, "Not found: no " .. step.entity .. " at the target"
  elseif kept then
    -- (a player's build: judged by its function, never taken down for its shape; the ship: it
    -- stays; "Kept" is no "Not found": the caller must not take it for gone)
    return false, "Kept: the " .. step.entity .. " at the target " .. kept .. " -- not taken down"
  else
    pickup.begin(c, active, target)
  end
  return true
end

-- Pick up an existing entity (2026-07-07, coal_pair upgrade task: reuses
-- the 2 ALREADY-BUILT coal_pair drills rather than crafting new ones --
-- Zdendys: "zvedne obe vrtacky, nemusi je vyrabet"). She mines it with real
-- mining time (task_pool_remove.lua, the "removing" state above): the item and
-- a chest's contents go into her inventory; it stands on when her inventory
-- cannot hold it. The entity is the one the position means (entity_at.find:
-- the nearest of that name and force, on it -- a neighbour of the same name
-- must not be mined). An unresolved position fails the step cleanly (the fuel
-- step's nil-pos wedge below).
local function run_remove(c, active, t, step)
  if active.remove_result then
    local ended = active.remove_result
    active.remove_result = nil
    return ended.ok, ended.err, ended.cause
  end
  return begin_remove(c, active, t, step)
end

-- A synchronous step's outcome, unless the step went to its own state: the cursor on (what it
-- moved reported, the need of the steps ahead recomputed), or the step failed with its cause
-- (`result`: RUNNERS' third value).
local function resolve(cid, active, t, step, ok, err, result)
  -- "place"/"ensure_item" are fully handled above (either resolved inline, or
  -- transitioned to their own separate polling state) -- every OTHER step
  -- type completes synchronously within this same tick, so their ok/err is
  -- resolved here.
  if step.type == "place" or step.type == "ensure_item" or step.type == "lay" or active.state ~= "acting" then
    return
  end
  if not ok then
    common.fail_step(cid, active, err, result)
    return
  end
  common.finish_step(cid, active, t, step, result)
end

-- The acting step of `active` (task t, its step); true when the tick ends here (a place
-- step that failed), false when it goes on in the state the step went to.
function M.act(cid, c, active, t, step)
  local ok, err, result = true, nil, nil
  local far, unreached = too_far(c, active, t, step)
  if far then
    ok, err, result = false, far, unreached
  elseif step.type == "lay" then
    -- a run of belt pieces (task_pool_lay.lua): laid in its own "laying" state below,
    -- this same tick on (each piece recorded in t.placed as it stands); the opening
    -- walk's deadline is not the lay's (each piece has its own)
    active.state = "laying"
    active.approach_deadline = nil
  elseif step.type == "place" then
    return place.run(cid, c, active, t, step)
  elseif step.type == "ensure_item" then
    ensure_step.act(cid, c, active, t, step)
  elseif step.type == "remove" then
    ok, err, result = run_remove(c, active, t, step)
  elseif step.type == "swap_belt" then
    -- (its chest's pick-up runs in the "removing" state, then this step again: the belt)
    ok, err, result = swap_belt.run(c, active, t, step)
  elseif RUNNERS[step.type] then
    ok, err, result = RUNNERS[step.type](c, t, step)
  else
    ok, err = false, "unknown step type " .. tostring(step.type)
  end
  resolve(cid, active, t, step, ok, err, result)
  return false
end

-- One tick of the "laying" state (task_pool_lay.lua): the lay done, failed or going on.
function M.poll_laying(cid, c, active, t, step)
  local res, why, cause = lay.tick(cid, c, t, step, active)
  if res == "done" then
    common.finish_step(cid, active, t, step)
  elseif not res then
    common.fail_step(cid, active, why, cause)
  end
end

-- A placed entity booked: the task's ctx synced to its real position, the entity the task's
-- (ledger.put_down).
local function record_placed(t, step, st)
  -- Sync ctx to the REAL placed position (2026-07-07, live-caught): create_entity
  -- can snap a 2x2 entity to a different grid alignment than the 1x1 ore tile
  -- position its plan names (observed: requested (46.5,-185.5), actually
  -- landed at (47,-185)). Fuel steps use step_target_pos too, so this must happen
  -- before a later step's target position is read.
  if step.which == "primary" then
    t.ctx.px, t.ctx.py = st.position.x, st.position.y
  elseif step.which == "secondary" then
    t.ctx.sx, t.ctx.sy = st.position.x, st.position.y
  end
  local piece = { name = step.entity, position = st.position, direction = st.direction }
  ledger.put_down(t, piece, st.adopted)
end

-- One tick of the "building" state: the build still going, placed (the cursor on), or failed.
-- True when the build has ended: its result can be read only once, so whoever asks books it here.
function M.poll_building(cid, active, t, step)
  local st = queues.get_build_status(cid)
  if st.active then
    return false -- still building, check again next tick
  end
  if st.placed then
    record_placed(t, step, st)
    place.load(u.get_companion(cid), t, step, st.position)
    -- step_ticks: see the "ensure_item" cursor-advance site for the full rationale.
    -- This is the "place" step's own completion point.
    common.finish_step(cid, active, t, step)
  else
    common.fail_step(cid, active, st.error, st.cause)
  end
  return true
end

return M

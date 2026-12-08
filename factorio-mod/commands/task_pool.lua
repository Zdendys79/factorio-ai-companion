-- AI Companion -- generic task pool (2026-07-07, Zdendys's redesign)
--
-- Replaces Python-orchestrated monolithic macros (which block on ONE goal's whole
-- step sequence at a time, and restart every step from scratch after any failure)
-- with a mod-side pool: Python submits an ORDERED list of generic atomic STEPS
-- under a task_id. The mod derives item NEEDS from those steps, reserves whatever
-- is already on hand, and works through the remaining steps of ALL currently-
-- submitted tasks together -- each time the companion goes idle, the NEXT step
-- executed is whichever ready task's next step has the highest priority raised by
-- nearness (commands/priority.lua; among tasks of one kind: the CLOSEST step; task_id
-- order as the tiebreak), not necessarily the same task as last time.
-- This is what lets an unrelated-but-nearby task's step get done WHILE a slow/
-- distant task is still working out its own next move, instead of the whole
-- companion sitting idle-but-blocked on one goal (Zdendys: "coal_pair @259k je
-- naprosto nepredstavitelne pomalu").
--
-- Procurement (mining raw ore, crafting intermediate items) is NOT reimplemented
-- here -- a task with unmet needs just stays blocked until enough of the needed
-- item exists in the main inventory (not for an optional fuel / insert step's items,
-- 0.16.173 -- see "Any step: optional" below); something ELSE (the existing gather_queues/
-- craft_queues macros, or a future task that supplies coal/plates as a side
-- effect) is expected to top that up. This keeps this first version's scope to
-- the mechanism Zdendys actually described tonight (pool/reservation/priority),
-- not a from-scratch reimplementation of every existing procurement macro.
--
-- Step vocabulary (v1 -- exactly what iron_drill/stone_drill/coal_pair/coal_pair
-- upgrade/furnace-upgrade need, not yet a fully general DSL):
--   {type="find_patch", resource=NAME}                 -> ctx.px, ctx.py
--   {type="find_existing", entity=NAME, radius=N}       -> ctx.px, ctx.py
--   {type="set_position", x=, y=}                       -> ctx.px, ctx.py
--   {type="verify_tile", resource=NAME}                -> aborts task if patch gone
--   {type="place", which=/x,y/ref/candidates={{x=,y=,dir=},...}, entity=NAME, dir=N,
--                  mirror=true|nil, filter=ITEM|"ITEM|..."|nil,
--                  ug="input"|"output"|nil, dir16=0-15|nil}
--                                                       -> dir16: a rail's, signal's or
--                                                             stop's sixteen-way direction
--                                                             (rail_parts.lua), over dir;
--                                                             mirror: horizontal mirror (live-
--                                                             verified: burner-mining-drill's
--                                                             own drop_position flips side);
--                                                             an inserter's filters (0.16.186;
--                                                             several as "a|b": 0.16.277);
--                                                             an underground belt's side
--   {type="lay", pieces={{entity=, x=, y=, dir=0-3, ug=|nil},...}, laid=N|nil}
--                                                       -> a run of belt pieces laid as
--                                                             she walks along (0.16.192,
--                                                             task_pool_lay.lua; a build
--                                                             plan's expand makes it)
--   {type="remove", which=/x,y/ref=, entity=NAME, dir16=0-15|nil}
--                                                       -> dir16: a rail's, signal's or
--                                                             stop's direction (a crossing's
--                                                             two rails share a centre)
--   {type="fuel", which=/x,y/ref=, item=NAME, count=N, swap=true|nil}
--                                                       -> swap: the target's other fuel
--                                                          into her inventory first
--                                                          (task_pool_steps.swap_at_target)
--   {type="insert", x=, y=, entity=NAME, item=NAME, count=N}
--                                                       -> N into the entity of that name
--                                                          (a fuel chest -- the upkeep's;
--                                                          task_pool_steps.run_insert)
--   {type="take", x=, y=, entity=NAME, item=NAME, count=N}
--                                                       -> up to N out of the chest of
--                                                          that name (the upkeep's
--                                                          coal store; run_take)
--   {type="fill", x=, y=, item=NAME, count=N}            -> up to N of what she holds into
--                                                          the entity closest to (x, y)
--                                                          (fac_building_fill's load;
--                                                          run_fill) -- its result
--                                                          {inserted, item, into} in the
--                                                          task's step_results
--   {type="fuel", x=, y=, item=NAME, count=N}            -> up to N into the burners round
--                                                          (x, y), nearest first -- its result
--                                                          {inserted, item} in step_results
--   {type="take_belt", x=, y=, item=NAME, count=N}       -> up to N off the belts there
--                                                          (machine_steps.run_take_belt)
--   {type="take_out", x=, y=, item=NAME, count=N}        -> up to N out of the entity
--                                                          closest to (x, y): chest,
--                                                          crafter output, fuel
--                                                          (fac_building_empty's take;
--                                                          run_take_out) -- {extracted,
--                                                          item} in step_results
--   {type="read_drop_position", which=/x,y/ref=, entity=NAME, save_as=NAME}
--                                                       -> ctx.saved[save_as]
--   {type="ensure_item", item=NAME, count=N}            -> gets / crafts NAME
--                                                          up to N in inventory
--                                                          BEFORE the next step
--     (a raw material from the stores first, mined only while no drill of it with a
--     chest can be had -- task_pool_ensure_item.lua); options: no_pull=true (nothing
--     taken from places -- mining only), raw=true (N counts all she holds of NAME,
--     not what other tasks have not reserved) -- both the upkeep's getting material;
--     more=M (N is what she holds of NAME when the step starts plus M); no_mine=true
--     (a raw material only from the stores / the drills' wait -- where it would have
--     to mine, the step fails "would mine NAME ...": the controller mines itself)
-- Any step: optional=true -- when it fails, its error goes into the task's step_errors
-- and the task goes on with the next step (task_pool_ledger.step_failed). An optional
-- fuel / insert step does not hold its task back for its items (task_ready: it runs
-- with what she holds free -- her own reservation and what no other task reserved --
-- since 0.16.173); once a fuel / insert step is passed, the task's need of its item is
-- recomputed for the steps ahead (task_pool_ledger.step_passed).
--   {type="set_recipe", x=, y=, entity=NAME, recipe=NAME}
--   {type="replace", x=, y=, entity=NEW, old=OLD}       (an upgrade in place: the OLD
--                                                        building fast-replaced by NEW --
--                                                        task_pool_replace.lua)
--                                                       -> the recipe of the machine of that
--                                                          name (a plan's piece's "recipe";
--                                                          task_pool_steps.run_set_recipe)
-- The hand steps (remove, fuel, insert, set_recipe, take, fill, take_out, replace) act
-- only within her reach (replace: her build distance).
--
-- ensure_item (2026-07-17, Zdendys's own architecture correction: procurement was
-- kept OUT of this module by the ORIGINAL v1 design above, back when neither
-- recipe resolution nor a hand-craftable check existed anywhere in this repo --
-- both now do (resolve_recipe/HAND_CRAFTABLE_CATEGORIES below, mirroring
-- companion.py's get_recipe_ingredients; queues.start_gather/start_craft), so
-- there is no longer a reason to keep this Python's job). Recursively resolves
-- missing INGREDIENTS first (bottom-up, exactly like ColdStartOpening.ensure_item,
-- spatial_demo.py) via an explicit stack in ctx.ensure_stack, ending with the recipe
-- tree (a recipe loop fails) -- a raw/minable resource (no recipe) is gathered via the
-- existing gather_queues machinery, a non-hand-craftable recipe (smelting) fails
-- fast instead of wasting a doomed start_craft attempt, and wood (no
-- gather()-compatible resource-tile path -- trees are type="tree", not
-- type="resource") is chopped via its own small bounded walk+mine sub-state.
-- Should normally be the FIRST step of a task whose later place/fuel steps
-- consume the same item, so the whole task is self-sufficient once submitted.
--
-- find_existing (2026-07-07, furnace-upgrade task): locates an ALREADY-PLACED
-- entity by name nearest the companion's CURRENT position (radius search, no
-- ore/resource patch involved) and sets ctx.px/py to it -- for a task that
-- upgrades something already built (e.g. adding a drill next to a lone
-- bootstrap furnace, Zdendys: "it's the same as building a new pair, but the
-- furnace is already there, just add a drill to it") rather than starting from a raw
-- resource tile like find_patch does.
--
-- Every place/fuel/remove/read_drop_position step resolves ITS OWN target
-- position the SAME way (step_target_pos), trying in order: explicit {x=,y=}
-- (caller precomputed it) > candidates[1] (nominal walking target only -- see
-- "place"'s own candidates note for actual placement resolution) > {ref=NAME}
-- (a position an earlier read_drop_position step in THIS task saved under that
-- name) > which="primary"|"secondary" (ctx.px/py or ctx.sx/sy, set by the position
-- steps and by a finished place step with that which).
--
-- "place"'s candidates (2026-07-07, live-caught TWICE across separate runs: a
-- single precomputed position -- e.g. an inserter placed exactly 1 tile from a
-- chest's read_drop_position -- can intermittently fail with "Cannot place
-- (collision)" from sub-tile snap variance at that specific spot, even though
-- the SAME code succeeds on a different map). An optional list of {x=,y=,dir=}
-- alternatives lets the caller offer a few nearby fallback spots; the FIRST one
-- that passes can_place_entity at "acting" time is used.
--
-- read_drop_position (2026-07-07, coal_pair upgrade task) reads an entity's LIVE
-- LuaEntity.drop_position -- the engine's own already-rotated absolute output
-- position -- rather than reimplementing vector_to_place_result rotation math on
-- the Python side (a real, verified-via-doc field; deliberately not guessed).
-- Lets a task place a chest/container exactly where an EXISTING drill's mined
-- output actually lands, whatever direction that drill happens to face.
--
-- "place" takes its direction from an explicit simple-0-3 `dir` (north when absent).

local u = require("commands.init")
local R = require("commands.reservations")
local queues = require("commands.queues")
local clearing = require("commands.clearing")
local ledger = require("commands.task_pool_ledger")
local ensure_item = require("commands.task_pool_ensure_item")
local targeting = require("commands.task_pool_targeting")
local steps = require("commands.task_pool_steps")
local priority = require("commands.priority")
local requests = require("commands.controller_requests")
local picklog = require("commands.task_pool_pick_log")
local activity = require("commands.activity")
local entity_at = require("commands.entity_at")
local machine_steps = require("commands.task_pool_machine_steps")
local fetch = require("commands.task_pool_fetch")
local lay = require("commands.task_pool_lay")
local escape = require("commands.escape")
local pickup = require("commands.task_pool_remove")
local rail_parts = require("commands.rail_parts")

-- an ensure_item craft waits at most this long for her crafting queue to empty
local CRAFT_QUEUE_WAIT_TICKS = 1800
-- An ensure_item step ends within this many ticks from its first pick (kept in its task's ctx:
-- a wait it yields and takes up again counts on): each of its gathers, crafts, fetches and
-- waits is bounded, a cycle of them is not (point 3 of the pre-commit checklist). Above its
-- longest healthy sum: two raw waits and a smelt wait (3 x 14400) with their gathers and crafts.
local ENSURE_STEP_MAX_TICKS = 108000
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
  replace = true,
}

local M = {}

local FUEL_REACH = 3 -- mirrors fac_building_fuel's own radius (building.lua)
local step_target_pos = targeting.step_target_pos
local task_ready = targeting.task_ready
local run_read_drop_position = steps.run_read_drop_position
local run_find_existing = steps.run_find_existing
local run_set_position = steps.run_set_position
local run_find_patch = steps.run_find_patch
local run_verify_tile = steps.run_verify_tile
local run_insert = steps.run_insert
local run_set_recipe = steps.run_set_recipe
local run_replace = require("commands.task_pool_replace").run_replace
local inv_watch = require("commands.inventory_watch")
local run_take = steps.run_take

-- ensure_item step (2026-07-17, Zdendys's own architecture correction -- see
-- task_pool_ensure_item.lua's own header for the full design/history): the
-- {type="ensure_item", item=NAME, count=N} step's actual recipe-resolution/
-- gather/craft/chop engine moved there in the 2026-07-19 size-refactor split
-- (this file only dispatches to ensure_item.start_ensure_item_action below and
-- handles the resulting "gather"/"craft"/"chop" async polling itself, since that
-- polling is scheduler state, not procurement logic).
function M.init()
  storage.tasks = storage.tasks or {}
  storage.next_task_id = storage.next_task_id or 1
  -- storage.active_step[cid] = {task_id=, state="walking"|"acting"} -- at most ONE step
  -- in flight per companion at a time (single physical entity, can only do one thing).
  storage.active_step = storage.active_step or {}
end

-- ---- needs derivation + reservation ledger ----
-- Moved to task_pool_ledger.lua (2026-07-12 size-refactor split): derive_needs,
-- fail_task, complete_task, M.submit_task, M.get_task_status now live there --
-- see that file for the full historical-rationale comments attached to each.
-- Thin re-exports below so external callers (require("commands.task_pool").
-- submit_task/.get_task_status) keep working unchanged.
M.submit_task = ledger.submit_task
M.get_task_status = ledger.get_task_status

-- Withdraw a task its submitter no longer waits for (/fac_task_cancel: Python gave up
-- on it -- left in the pool, it would still run later, unseen). Status "cancelled",
-- its reservations released (ledger.cancel_task); when it is her current step, the
-- step is dropped: her walk to it stopped (the step's own walk, its wood or fetch walk), a
-- build it started ended (no entity placed after the cancel), a hand gather it started
-- ended with its own walk and her mining (end_step_gather -- a gather with no task to
-- serve holds her; ended, not only its walk stopped, so it does not judge its tile
-- unreachable).
-- A craft queue a step started ends by itself. Returns {cancelled = true} or
-- {cancelled = false, status | error}.
-- The hand gather an ensuring step started, ended with the step: the gather queue done
-- and its own walk stopped (queues_gather q.walk: only that walk; a gather saved by an
-- older version keeps no q.walk -- her walk then is its own, the step holding her). Not
-- stamped with an end tick: no reader waits for it.
local function end_step_gather(cid)
  local g = storage.gather_queues and storage.gather_queues[cid]
  if not g or g.state == "done" then
    return
  end
  g.state = "done"
  local c = u.get_companion(cid)
  -- (her mining stops with it: a done gather no longer runs the step that stops it)
  if c and c.entity.mining_state.mining then
    c.entity.mining_state = { mining = false }
  end
  local walk = storage.walking_queues and storage.walking_queues[cid]
  if walk and (g.walk == nil or walk == g.walk) then
    if c then
      clearing.release(cid, c)
    else
      storage.walking_queues[cid] = nil
    end
  end
end

function M.cancel_task(task_id)
  local t = storage.tasks[task_id]
  if not t then
    return { cancelled = false, error = "no task " .. tostring(task_id) }
  end
  if t.status ~= "active" then
    return { cancelled = false, status = t.status }
  end
  local active = storage.active_step[t.cid]
  if active and active.task_id == task_id then
    storage.active_step[t.cid] = nil
    local own_walk = active.state == "walking"
      or active.state == "building"
      or active.state == "laying"
      or (active.state == "ensuring" and active.ensuring_kind == "fetch_walk")
    if active.state == "building" then
      storage.build_queues[t.cid] = nil
    end
    if active.state == "ensuring" and active.ensuring_kind == "gather" then
      end_step_gather(t.cid)
    end
    if
      active.state == "building"
      or (active.state == "acting" and active.cand_clear)
      or active.state == "removing"
      or (active.state == "ensuring" and active.ensuring_kind == "chop")
    then
      local c = u.get_companion(t.cid)
      if c then
        clearing.release(t.cid, c)
      end -- (mid-clearing: her mining and steps stop)
    end
    if own_walk then
      local c = u.get_companion(t.cid)
      if c then
        clearing.release(t.cid, c)
      else
        storage.walking_queues[t.cid] = nil
      end
    end
  end
  ledger.cancel_task(task_id, "cancelled by its submitter")
  return { cancelled = true }
end

-- step_target_pos/task_ready moved to task_pool_targeting.lua (2026-07-19
-- size-refactor split) -- see local aliases above (targeting.step_target_pos/
-- task_ready; the walk's end: targeting.step_reach).

-- The synchronous step handlers (read_drop_position/find_existing/set_position/
-- find_patch/verify_tile) are in task_pool_steps.lua -- see the local aliases above.

-- ---- main scheduler tick ----

-- Picks the single best (task, step) to advance right now: among all ACTIVE, READY
-- tasks whose companion is currently IDLE, the one whose current step has the highest
-- priority raised by nearness (commands/priority.lua: p ^ (1 / (distance + 1)), p the
-- task's base priority by its kind -- build < relocate < dismantle, Zdendys); ties
-- broken by task_id (older task wins -- Zdendys: "stari kroku odpovida cca poradi
-- taskID"). With every task of one kind this is the nearest step, as before.
-- Every task's priority ages (priority.aged: times log2 of the ticks since it was
-- given -- Zdendys: every command and task), and the controller's pending direct
-- command competes on the same scale (controller_requests.lua: never refused, queued
-- while a step holds her) -- picked, it is started instead of a step (M.CONTROLLER).
M.CONTROLLER = "controller"

-- A task's current step's effective priority from where she stands.
local function task_eff(t, c)
  -- (an ensure_item step ranks from where the task delivers: targeting.rank_pos)
  local pos = targeting.rank_pos(t)
  local dist = pos and u.distance(c.entity.position, pos) or 0 -- instant steps: distance 0
  -- (a task from an older save has no priority: a build's)
  local p = priority.aged(t.priority or priority.base(priority.DEFAULT_KIND), t.created_tick)
  -- (the distance shrinks with the waiting time: a far task is not starved by near ones for ever)
  return priority.effective_aged(p, dist, t.created_tick and (game.tick - t.created_tick) or 0)
end

-- (task_id or M.CONTROLLER, its effective priority, its position) of the best step, or nil.
-- `record`: the idle dispatch's pick -- written to the pick log when that is on
-- (task_pool_pick_log.lua; not the walk takeover's checks every PREEMPT_CHECK_TICKS);
-- `exclude`: a task id left out (the waiting step's own task -- wait_preempted); a task
-- whose waiting step gave way is left out until its wait_held_until -- unless no other
-- task is ready (review: she stood idle the rest of the hold).
local function pick_next(cid, c, record, exclude)
  local best_task_id, best_eff, best_pos = nil, -math.huge, nil
  local held_id, held_eff, held_pos = nil, -math.huge, nil
  local cands = record and picklog.enabled() and {} or nil
  for task_id, t in pairs(storage.tasks) do
    local ready = t.cid == cid
      and t.status == "active"
      and task_ready(t)
      and t.cursor <= #t.steps
      and task_id ~= exclude
    if ready and t.wait_held_until and game.tick < t.wait_held_until then
      local eff = task_eff(t, c)
      if cands then
        cands[#cands + 1] = {
          id = task_id,
          kind = t.kind,
          p = t.priority or 0,
          age = game.tick - (t.created_tick or game.tick),
          d = 0,
          eff = eff,
          held = true,
        }
      end
      if eff > held_eff or (eff == held_eff and (not held_id or task_id < held_id)) then
        held_id, held_eff = task_id, eff
        held_pos = step_target_pos(t, t.steps[t.cursor])
      end
    elseif ready then
      local eff = task_eff(t, c)
      if cands then
        local pos = targeting.rank_pos(t)
        cands[#cands + 1] = {
          id = task_id,
          kind = t.kind,
          p = t.priority or 0,
          age = game.tick - (t.created_tick or game.tick),
          d = pos and u.distance(c.entity.position, pos) or 0,
          eff = eff,
        }
      end
      if eff > best_eff or (eff == best_eff and (not best_task_id or task_id < best_task_id)) then
        best_task_id, best_eff = task_id, eff
        best_pos = step_target_pos(t, t.steps[t.cursor])
      end
    end
  end
  local req_eff, req_pos = requests.effective(cid, c)
  -- (a held task only when neither another task nor the controller's command is there --
  -- live: chosen before the command was weighed, the yielded wait came back at once and
  -- the queued fuel round never started)
  if not best_task_id and held_id and not req_eff then
    best_task_id, best_eff, best_pos = held_id, held_eff, held_pos
  end
  local chosen = best_task_id
  if req_eff and req_eff >= best_eff then -- (a tie: the controller's command)
    chosen, best_eff, best_pos = M.CONTROLLER, req_eff, req_pos
  end
  if cands then
    local r = requests.pending(cid)
    if r then
      cands[#cands + 1] = {
        id = M.CONTROLLER,
        kind = r.kind,
        p = priority.base(priority.DEFAULT_KIND),
        age = game.tick - r.tick,
        d = r.pos and u.distance(c.entity.position, r.pos) or 0,
        eff = req_eff,
      }
    end
    if #cands > 0 then
      picklog.write(cid, chosen, cands)
    end
  end
  return chosen, best_eff, best_pos
end

-- While she walks to a step, the choice is re-evaluated every PREEMPT_CHECK_TICKS from
-- where she stands (factorio-ai docs/architecture_roles.md, Zdendys: the queue changes
-- its order dynamically by the priorities): a step whose effective priority beats the
-- walked-to one's by PREEMPT_MARGIN times takes over -- the walk is dropped, the walked-to
-- task keeps its place (its cursor), the next pick starts the better one. A step being
-- acted on is never preempted. (the margin: no flapping between two near equals)
local PREEMPT_CHECK_TICKS = 60

-- A pool walk whose path needs a spot destroyed that holds nothing she can mine (a cliff:
-- control.lua flags q.unclearable_since) fails after this many ticks without her getting
-- WALK_BLOCKED_PROGRESS tiles away from where it began; the walk's own deadline can
-- be pushed out for ever by obstacle-clearing time, a blocked walk must not wait on it.
local WALK_BLOCKED_TICKS = 1800
local WALK_BLOCKED_PROGRESS = 8
-- No pool walk lasts longer than this whatever the clearing grace and the route added.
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
local PREEMPT_MARGIN = 1.05
-- a waiting step that gave way is left out of the picks this long (t.wait_held_until)
local WAIT_YIELD_TICKS = 600

-- Whether the walk of `active` (task t, its step) gives way to a better step now -- only
-- a step with a position of its own (review: a position-less step counts as distance 0,
-- its full priority -- an ensure_item / the coal fetch's mining, whose gather walks far
-- itself, would drop every walk; it waits for her to be free, as before).
local function walk_preempted(cid, c, active, t)
  local best_id, best_eff, best_pos = pick_next(cid, c)
  if not best_id or best_id == active.task_id or not best_pos then
    return false
  end
  return best_eff > task_eff(t, c) * PREEMPT_MARGIN
end

-- Whether a step waiting (an ensure_item's smelt or raw wait -- it does nothing until a
-- furnace or the drills deliver) gives way: any other ready step with a position of its
-- own (one doing real work -- live: a dismantle never beat the position-less wait's full
-- priority under walk_preempted, the wait held her 60 s; position-less steps would only
-- pass a wait between two waiting tasks).
local function wait_preempted(cid, c, active)
  local best_id, _, best_pos = pick_next(cid, c, nil, active.task_id)
  -- (the controller's direct command too -- a fuel / gather command has no position:
  -- review, else it waited behind the whole wait and hid the steps that would take over)
  return best_id == M.CONTROLLER or (best_id ~= nil and best_pos ~= nil)
end

-- Re-check every active task's outstanding `needs` against CURRENT inventory
-- (2026-07-07, live-caught in scripts/test_task_pool.py: a task submitted before
-- its coal arrived stayed stuck on cursor 1 forever -- `needs` was computed ONCE
-- at submit_task time and nothing ever refreshed it afterward, even though the
-- whole point of submitting ahead of having materials is that something else
-- -- gather_queues, another task's own by-product, a later delivery -- can supply
-- them in the meantime). Iterates tasks in task_id order (oldest first) so an
-- older task claims newly-available stock before a younger one, consistent with
-- the pool's own task_id tiebreak elsewhere.
--
-- ONLY does this work for companions whose inventory actually CHANGED since the
-- last tick (2026-07-07, Zdendys: "Ono neni jakym jinym zpusobem, bez zasahu
-- companiona samotneho, by doslo ke zmene stavu jeho inventare!" -- correct,
-- inventory only ever changes as a result of the companion's OWN actions
-- (mining/crafting/fueling/collecting), so polling get_item_count for every
-- outstanding need on EVERY tick regardless was wasted work on every tick where
-- nothing could possibly have changed. storage.inv_count_cache[cid] tracks the
-- last-seen total item count per companion; a plain sum is enough to detect ANY
-- change cheaply without needing to hook into every individual queue type's own
-- completion point (harvest/gather/craft/fuel/build each add or remove items in
-- their own way -- comparing the total sidesteps enumerating all of them).
-- TASK_NEEDS_UNMET_GIVEUP_TICKS (2026-07-29, ep106 discard investigation): a task
-- whose needs are STILL unmet after this many ticks since submission is failed
-- explicitly, instead of sitting in storage.tasks forever with active_step[cid]
-- never set. This is a deliberate, bounded DEPARTURE from this module's own
-- documented v1 design above ("a task with unmet needs just stays blocked...
-- something ELSE is expected to top that up") -- that design has no give-up of
-- its own, and pick_next() (below) only ever considers task_ready() tasks, so a
-- task whose one missing item never actually arrives (crafted under a different
-- name, consumed by a concurrent task, or simply never provisioned) never gets a
-- chance to hit ANY of queues_build.lua's own bounded per-step deadlines --
-- those only start counting once a step is actually scheduled as active, which
-- never happens while task_ready() is false. Live-caught: power_plant's pump
-- "place" step (then a single-item need, without the ensure_item precondition a place
-- step has now)
-- stalled this way for a full episode; the ONLY thing that eventually recovered
-- it was power_plant_dispatch.py's own outer POWER_PLANT_STAGE_DEADLINE_TICKS=
-- 18000 blind timeout, burning a full 300s per shore attempt before the 3-strikes
-- budget (_abort_power_build_failed_3x) was exhausted mid-episode.
-- Set well below every established *_STAGE_DEADLINE_TICKS=18000 convention in
-- this project's Python side, so a genuinely-stuck task gets a fast, explicit
-- "failed" status well within that outer deadline's own window -- Python's
-- existing st.get("status")=="failed" checks (already present at every stage
-- poll site, e.g. power_plant_dispatch.py's pump-stage branch) then react almost
-- immediately instead of waiting out the blind timeout, leaving MORE of the same
-- outer retry budget usable within one episode. Still generous relative to any
-- legitimate procurement wait actually in progress (gather_queues/craft_queues
-- deliveries typically resolve in low thousands of ticks when genuinely working;
-- a task with a truly active supplier is not the case this guards against --
-- see the reservation_epoch mechanism just below, which re-evaluates needs the
-- moment ANY inventory change makes them satisfiable, well before this ceiling).
local TASK_NEEDS_UNMET_GIVEUP_TICKS = 6000 -- 100 game-seconds @ 60 ticks/s

local function refresh_needs()
  local ids = {}
  for task_id, t in pairs(storage.tasks) do
    if t.status == "active" and next(t.needs) ~= nil then
      ids[#ids + 1] = task_id
    end
  end
  if #ids == 0 then
    return
  end
  table.sort(ids)
  for _, task_id in ipairs(ids) do
    local t = storage.tasks[task_id]
    -- counted only while the task cannot go on (its current step's needs unmet): a task
    -- whose own ensure_item step is still getting what a later step needs is working
    -- on it (independent review: a feed task mining its ore, a far build waiting
    -- behind near upkeep, failed "needs never satisfied" from its creation on).
    -- unready_since nil: a task from an older save, or ready -- starts counting now.
    if task_ready(t) then
      t.unready_since = nil
    else
      t.unready_since = t.unready_since or game.tick
    end
    if t.unready_since and game.tick - t.unready_since >= TASK_NEEDS_UNMET_GIVEUP_TICKS then
      local missing = {}
      for item, deficit in pairs(t.needs) do
        missing[#missing + 1] = item .. "x" .. deficit
      end
      ledger.fail_task(
        task_id,
        "needs never satisfied within "
          .. TASK_NEEDS_UNMET_GIVEUP_TICKS
          .. " ticks: "
          .. table.concat(missing, ",")
      )
    end
  end
  -- Re-fetch: any task failed just above must be excluded from the reservation
  -- work below (release_reservations already cleared its t.reserved/t.needs,
  -- but it may still be in `ids` from the snapshot taken above).
  local ids2 = {}
  for _, task_id in ipairs(ids) do
    local t = storage.tasks[task_id]
    if t.status == "active" then
      ids2[#ids2 + 1] = task_id
    end
  end
  ids = ids2
  if #ids == 0 then
    return
  end
  storage.inv_count_cache = storage.inv_count_cache or {}
  -- reservation_epoch check (2026-07-09, see release_reservations' own comment for the
  -- full live-caught symptom): a task's needs must be re-evaluated not just when ITS
  -- OWN companion's inventory total changes, but also whenever ANY task anywhere
  -- released a reservation -- that release alone can be exactly what makes previously
  -- unavailable stock available now, with zero accompanying inventory-total change
  -- for THIS companion. epoch_changed is true at most once per actual release (cheap),
  -- and forces the full inv-count-mismatch bypass below for every pending task this
  -- call, exactly once.
  local epoch = storage.reservation_epoch or 0
  local epoch_changed = (storage.last_seen_reservation_epoch or -1) ~= epoch
  storage.last_seen_reservation_epoch = epoch
  -- (per companion, decided once per call: the cache updated on her first task left
  -- every later task of hers unrefreshed after an inventory change -- independent
  -- review: a feed task's insert never got the ore its ensure_item had mined)
  local changed = {}
  for _, task_id in ipairs(ids) do
    local t = storage.tasks[task_id]
    local c = u.get_companion(t.cid)
    if c then
      local inv = c.entity.get_main_inventory()
      if changed[t.cid] == nil then
        local total = inv.get_item_count()
        changed[t.cid] = storage.inv_count_cache[t.cid] ~= total
        storage.inv_count_cache[t.cid] = total
      end
      if changed[t.cid] or epoch_changed then
        for item, deficit in pairs(t.needs) do
          local have = inv.get_item_count(item)
          local already_reserved = R.get(t.cid, item)
          local available = math.max(0, have - already_reserved)
          local take = math.min(available, deficit)
          if take > 0 then
            R.add(t.cid, item, take)
            t.reserved[item] = (t.reserved[item] or 0) + take
            if take >= deficit then
              t.needs[item] = nil
            else
              t.needs[item] = deficit - take
            end
          end
        end
      end
    end
  end
end

-- an ended gather / build entry ("done" / "failed") keeps holding the pool this long
-- after its job ended -- its caller's status poll has time to read the result before a
-- pool step's start_gather / start_build would overwrite it (review); after that it
-- holds nothing (live: a gather whose status nobody read -- its caller had given up --
-- blocked every task until the next gather). At least ENDED_GRACE_TICKS, and about
-- ENDED_GRACE_REAL_S of real time at a high game speed (60 ticks a second x speed).
local ENDED_GRACE_TICKS = 600
local ENDED_GRACE_REAL_S = 1

-- The read window in game ticks now (ENDED_GRACE_TICKS, or ENDED_GRACE_REAL_S of real
-- time at a high game speed).
local function read_window()
  return math.max(ENDED_GRACE_TICKS, 60 * ENDED_GRACE_REAL_S * game.speed)
end

-- Whether a queue entry holds the pool: running, or -- `grace` set: a queue whose
-- result a pool step could overwrite -- ended within the read window (an entry without
-- run_end_tick, an older save, holds only while running).
local function holds_pool(q, grace)
  if activity.running(q) then
    return true
  end
  if not grace or type(q) ~= "table" or q.run_end_tick == nil then
    return false
  end
  return game.tick - q.run_end_tick < read_window()
end

-- the controller's walks holding the pool without a break longer than this let it pick
-- again (review: back-to-back service walks shut every upkeep task out -- a hand-fed
-- boiler could run dry); its holds count from storage.controller_hold_since
local HOLD_STARVE_TICKS = 3600

-- Whether the controller's own walk (fac_move_to) ended within the read window
-- (storage.controller_walk_end, control.lua): its controller has not read the arrival
-- yet -- a pool step taking her now walked her off before the poll, and the controller's
-- wait read that as stuck (factorio-ai smoke_no_give_up11). Not once such holds have
-- lasted HOLD_STARVE_TICKS without a break (note_controller_hold). Read-only.
local function controller_walk_held(cid)
  local ended = storage.controller_walk_end and storage.controller_walk_end[cid]
  if ended == nil or game.tick - ended >= read_window() then
    return false
  end
  local since = storage.controller_hold_since and storage.controller_hold_since[cid]
  return since == nil or game.tick - since < HOLD_STARVE_TICKS
end

-- The idle dispatch's book of the holds (controller_walk_held): the tick the current
-- unbroken hold began, dropped once no walk holds (its window over) or the pool picked.
local function note_controller_hold(cid, picked)
  storage.controller_hold_since = storage.controller_hold_since or {}
  local ended = storage.controller_walk_end and storage.controller_walk_end[cid]
  local in_window = ended ~= nil and game.tick - ended < read_window()
  if picked or not in_window then
    storage.controller_hold_since[cid] = nil
  elseif storage.controller_hold_since[cid] == nil then
    storage.controller_hold_since[cid] = game.tick
  end
end

-- 2026-07-08, task #42: true if cid is busy in gather/fuel/build/belt_queues (see the
-- "Extended" comment at this function's call site below for the full rationale) --
-- holds_pool: a running entry; a gather / build one also within its read window (the
-- pool starts gathers and builds itself, never fuel or belt jobs).
local function busy_elsewhere(cid)
  return holds_pool(storage.gather_queues and storage.gather_queues[cid], true)
    or holds_pool(storage.fuel_queues and storage.fuel_queues[cid], false)
    or holds_pool(storage.build_queues and storage.build_queues[cid], true)
    or holds_pool(storage.belt_queues and storage.belt_queues[cid], false)
    -- (an attack the controller's queued request started -- controller_requests.lua)
    or (storage.combat_queues and storage.combat_queues[cid]) ~= nil
    or controller_walk_held(cid)
end

-- A task whose helper is gone (died, disappeared) ends FAILED at once ("its helper is gone"): its
-- reservations are released and the submitter, told by the status, submits it again -- to the
-- team, so it lands on a helper that stands (the helpers are interchangeable). Before, such a task
-- stayed active for good.
local function fail_orphans()
  for task_id, t in pairs(storage.tasks) do
    if t.status == "active" and t.cid and not u.get_companion(t.cid) then
      ledger.fail_task(task_id, "its helper is gone (companion #" .. t.cid .. ")")
    end
  end
end

-- The tree standing at `pos` (the nearest of those within a tile), or nil.
local function nearest_tree(surface, pos)
  local best, best_d = nil, math.huge
  for _, tr in ipairs(surface.find_entities_filtered { type = "tree", position = pos, radius = 1 }) do
    local d = u.distance(pos, tr.position)
    if tr.valid and d < best_d then
      best, best_d = tr, d
    end
  end
  return best
end

function M.tick()
  fail_orphans()
  refresh_needs()
  for cid, active in pairs(storage.active_step) do
    local c = u.get_companion(cid)
    if not c then
      storage.active_step[cid] = nil
      goto continue
    end
    local t = storage.tasks[active.task_id]
    if not t or t.status ~= "active" then
      -- (a walk of the step's own stops with it -- review: a task failed or cancelled
      -- through the ledger left her walking to its target, the idle pick blocked)
      if
        active.state == "building"
        or (active.state == "acting" and active.cand_clear)
        or active.state == "removing"
        or (active.state == "ensuring" and active.ensuring_kind == "chop")
      then
        clearing.release(cid, c) -- (mid-clearing: her mining and steps stop)
      end
      if
        active.state == "walking"
        or active.state == "laying"
        or (active.state == "ensuring" and active.ensuring_kind == "fetch_walk")
      then
        clearing.release(cid, c) -- (the walk's obstacle mining stops with it)
      end
      if active.state == "ensuring" and active.ensuring_kind == "gather" then
        end_step_gather(cid) -- (as M.cancel_task)
      end
      -- (a build it started ends too -- as M.cancel_task: no entity placed after it;
      -- one that finished in this same tick before the task ended -- the needs
      -- give-up runs after the build tick -- is still recorded as placed, review)
      if active.state == "building" then
        local st = queues.get_build_status(cid)
        if t and st.placed and st.position then
          local s = t.steps[t.cursor]
          t.placed = t.placed or {}
          t.placed[#t.placed + 1] = rail_parts.record(s and s.entity, st.position, st.direction)
        end
        storage.build_queues[cid] = nil
      end
      storage.active_step[cid] = nil
      goto continue
    end
    local step = t.steps[t.cursor]

    if step and step.type == "ensure_item" then
      t.ctx = t.ctx or {}
      local since = t.ctx.ensure_since
      if not since or since.cursor ~= t.cursor then
        since = { cursor = t.cursor, tick = active.step_start_tick or game.tick }
        t.ctx.ensure_since = since
      end
    end
    if
      step
      and step.type == "ensure_item"
      and game.tick - t.ctx.ensure_since.tick > ENSURE_STEP_MAX_TICKS
    then
      local stack = t.ctx and t.ctx.ensure_stack
      local top = stack and stack[#stack]
      local why = string.format(
        "ensure_item not done in %d ticks (state %s, %s; still after %s x%s)",
        game.tick - t.ctx.ensure_since.tick,
        tostring(active.state),
        tostring(active.ensuring_kind),
        top and top.item or "-",
        top and tostring(top.count) or "-"
      )
      if active.state == "ensuring" and active.ensuring_kind == "gather" then
        end_step_gather(cid)
      end
      if
        active.state == "ensuring"
        and (active.ensuring_kind == "chop" or active.ensuring_kind == "fetch_walk")
      then
        clearing.release(cid, c) -- (as M.cancel_task: its own walk or chop stops)
      end
      u.log_error(why, "task_pool")
      ledger.step_failed(active.task_id, why, active.step_start_tick, active.step_start_walked)
      storage.active_step[cid] = nil
      goto continue
    end

    if active.state == "walking" then
      local walk_pos = step_target_pos(t, step)
      if not storage.walking_queues[cid] then
        -- Arrived (or walking_queue was never set for a non-walk step) -> act.
        active.state = "acting"
      elseif walk_pos and u.distance(c.entity.position, walk_pos) <= targeting.step_reach(c.entity, step) then
        -- within the step's reach (targeting.step_reach: a build, take, fill or empty
        -- reaches 10 tiles): no need to come closer -- an enclosed burner's centre was
        -- never reached, the walk timed out 2.5 tiles from it
        clearing.release(cid, c) -- (an obstacle she was mining on the way stops too)
        active.state = "acting"
      elseif
        (active.approach_deadline and game.tick >= active.approach_deadline + u.clearing_grace(cid))
        or walk_blocked(cid, c, active)
      then
        -- Bounded give-up (2026-07-08/09, task-pool's OWN walking phase previously had
        -- NO deadline at all -- see the dispatch site's own comment for the live
        -- symptom this caused). Mirrors queues.lua's identical "cannot reach -> fail
        -- and let the caller retry/relocate" pattern instead of spinning forever.
        -- The reason keeps its start (the controller matches "could not reach") and
        -- tells where the walk stood (a smoke's power plant block failed with no
        -- detail -- STATUS 8 (q)): the tiles left, her position, the path's progress,
        -- the walker's stuck state (control.lua: stuck = 5-tick samples without moving,
        -- reset by each bypass round; bypass = the samples left in the current round;
        -- tries = the bypass rounds of this stuck spell), the ticks she has not reached
        -- the next waypoint, the walk's age.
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
          "could not reach step target (walking timed out: %s tiles left, she at %.1f,%.1f, "
            .. "path %s/%s%s, stuck %d samples, bypass round %d left, %d tries, waypoint "
            .. "stall %d ticks, after %d ticks; mining %s, clearing %s, %d ticks cleared, %s "
            .. "free slots)",
          left,
          pos.x,
          pos.y,
          tostring(q.path_idx or "-"),
          tostring(q.path and #q.path or "-"),
          q.path_pending and " pending" or "",
          math.floor(q.stuck_ticks or 0),
          math.floor(q.bypass_ticks or 0),
          math.floor(q.bypass_attempts or 0),
          math.floor(q.waypoint_stall_ticks or 0),
          game.tick - (active.step_start_tick or game.tick),
          tostring(c.entity.mining_state and c.entity.mining_state.mining or false),
          (obstacle and obstacle.valid) and obstacle.name or "-",
          math.floor(q.clearing_ticks or 0),
          inv and tostring(inv.count_empty_stacks()) or "?"
        )
        local blocked = walk_blocked(cid, c, active)
        if blocked then
          why = why .. "; " .. blocked
        end
        u.log_error(why, "task_pool")
        clearing.release(cid, c) -- (the walk's obstacle mining stops with it)
        ledger.step_failed(active.task_id, why, active.step_start_tick, active.step_start_walked)
        storage.active_step[cid] = nil
        goto continue
      elseif game.tick % PREEMPT_CHECK_TICKS == 0 and walk_preempted(cid, c, active, t) then
        -- a better step takes over (walk_preempted): the walk dropped, the task keeps its
        -- cursor; the idle pick below starts the better one this same tick
        clearing.release(cid, c) -- (the walk's obstacle mining stops with it)
        storage.active_step[cid] = nil
        storage.walk_preempts = storage.walk_preempts or {}
        storage.walk_preempts[cid] = (storage.walk_preempts[cid] or 0) + 1
        goto continue
      else
        goto continue -- still walking, check again next tick
      end
    end

    if active.state == "removing" then
      -- a pick-up in real mining time (task_pool_remove.lua); its end runs through the
      -- acting state below, this same tick, with the result
      local going, done_ok, done_err = pickup.tick(cid, c, active)
      if going then
        goto continue
      end
      active.remove_result = { ok = done_ok, err = done_err }
      active.state = "acting"
    end

    if active.state == "acting" then
      local ok, err, result = true, nil, nil
      -- A step that acts on a target by hand (remove, fuel, insert, set_recipe, take,
      -- fill, take_out) acts only
      -- within her reach: the walk also ends when the walker gives it up (its queue
      -- dropped -- an entity across water), and the step would then reach from any
      -- distance (independent review: a pick-up mined from tens of tiles away). Out
      -- of reach it fails "Too far".
      local reach_pos = REACH_STEPS[step.type] and step_target_pos(t, step)
      local too_far = reach_pos
        and not active.remove_result
        and u.distance(c.entity.position, reach_pos) > targeting.step_reach(c.entity, step)
      if too_far then
        ok, err =
          false,
          string.format(
            "Too far: %s target (%.1f,%.1f) is %.1f tiles from her",
            step.type,
            reach_pos.x,
            reach_pos.y,
            u.distance(c.entity.position, reach_pos)
          )
      elseif step.type == "lay" then
        -- a run of belt pieces (task_pool_lay.lua): laid in its own "laying" state below,
        -- this same tick on (each piece recorded in t.placed as it stands); the opening
        -- walk's deadline is not the lay's (each piece has its own)
        active.state = "laying"
        active.approach_deadline, active.route_extend = nil, nil
      elseif step.type == "place" then
        -- Handled entirely inline (not via the generic ok/err fall-through below,
        -- see the bug note there): start_build's OWN failure is reported
        -- immediately (queues.start_build never queues anything in that case, so
        -- there is no later "building" state to catch it) -- fail_task here or the
        -- task would sit stuck in "acting" forever with active_step never cleared.
        local pos = step_target_pos(t, step)
        -- the explicit step.dir (simple 0-3) translated to the engine's direction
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
            goto continue
          end
          place_dir = rail_parts.direction(step.dir16)
        end
        -- candidates (2026-07-07, live-caught): a SINGLE precomputed {x,y,dir}
        -- position (e.g. an inserter placed 1 tile from a chest read via
        -- read_drop_position) can intermittently collide -- observed twice
        -- across separate live runs with the EXACT same code on different maps
        -- (sub-tile snap variance at that specific spot, not a logic bug). An
        -- optional list of {x=,y=,dir=} alternatives lets the caller offer a
        -- few nearby fallback spots; the FIRST one that passes can_place_entity
        -- is used instead of committing to one fixed spot with no recourse.
        if step.candidates then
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
          if not chosen and not active.candidates_cleared then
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
            local reach = c.entity.build_distance or 10
            active.cand_clear = active.cand_clear or { idx = 1, st = {} }
            local cc = active.cand_clear
            while cc.idx <= #step.candidates do
              local cand = step.candidates[cc.idx]
              if
                u.distance(c.entity.position, cand) <= reach
                and clearing.step(
                    cid,
                    c,
                    cc.st,
                    step.entity,
                    { x = cand.x, y = cand.y },
                    u.dir_map[cand.dir or 0]
                  )
                  == "busy"
              then
                goto continue
              end
              cc.idx, cc.st = cc.idx + 1, {}
            end
            active.candidates_cleared = true
            goto continue
          end
          if not chosen then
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
            active.candidate_retry_deadline = active.candidate_retry_deadline or (game.tick + 60)
            if game.tick < active.candidate_retry_deadline then
              goto continue
            end
            ledger.step_failed(
              active.task_id,
              "no candidate position free for " .. step.entity,
              active.step_start_tick,
              active.step_start_walked
            )
            storage.active_step[cid] = nil
            goto continue
          end
          pos, place_dir = { x = chosen.x, y = chosen.y }, chosen.dir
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
      elseif step.type == "ensure_item" then
        -- Handled entirely inline, like "place" above (see this step type's own
        -- header comment, in task_pool_ensure_item.lua, for the full design). Genuinely
        -- async (gather/craft/chop can each take many ticks) -- excluded from the
        -- generic ok/err fall-through below the same way "place" is.
        -- (no_pull / raw: the step's options, task_pool_ensure_item.lua; more = N: the
        -- count is what she holds of the item when the step starts plus N -- review: a
        -- count the controller read earlier made her get what she burned meanwhile too)
        if not t.ctx.ensure_stack then
          local count = step.count
          if type(step.more) == "number" then
            count = c.entity.get_main_inventory().get_item_count(step.item) + step.more
          end
          t.ctx.ensure_stack = {
            {
              item = step.item,
              count = count,
              no_pull = step.no_pull,
              raw = step.raw,
              no_mine = step.no_mine,
            },
          }
        end
        local kind, err2 = ensure_item.start_ensure_item_action(c, cid, t)
        if kind == "satisfied" then
          table.remove(t.ctx.ensure_stack)
          if #t.ctx.ensure_stack == 0 then
            -- the step's shared ctx state cleared (ledger.clear_ensure_ctx): its
            -- ensure stack to nil, not just an empty table (2026-07-17, live-caught
            -- crash: t.ctx is shared across ALL steps of this task, and a task can have
            -- MULTIPLE ensure_item steps in a row -- an empty table is truthy in Lua, so
            -- the next step ran on a permanently empty stack, crashing every tick), its
            -- smelt wait (2026-07-27: a stale deadline let a later step for the same
            -- item skip its own wait) and its fetch books (task_pool_fetch.lua)
            ledger.clear_ensure_ctx(t)
            -- step_ticks (2026-07-28, action-timing instrumentation): recorded at
            -- every cursor advance, keyed by the PRE-increment cursor (the step
            -- that just finished) -- active.step_start_tick was stamped once when
            -- this step first entered active_step (see the 2 creation sites below),
            -- and survives the walking->acting sub-state transition untouched, so
            -- this captures the full wall-to-wall duration, not just the final
            -- sub-phase.
            ledger.step_record(t, step, active.step_start_tick, active.step_start_walked)
            t.cursor = t.cursor + 1
            storage.active_step[cid] = nil
            if t.cursor > #t.steps then
              ledger.complete_task(active.task_id)
            end
          end
          -- else: stay in "acting" this same tick's next pass (goto continue below
          -- falls through to end-of-loop; re-entering "acting" next tick reassesses
          -- the now-shorter stack) -- no state change needed, active.state is
          -- already "acting".
        elseif kind == "push" then
          -- A deeper ingredient need was pushed -- reassess next tick against the
          -- new top of stack, same as "satisfied"'s implicit re-entry above.
        elseif kind == "wait" then
          -- Waiting on an already-running furnace to top up a smelted ingredient
          -- (2026-07-27, see task_pool_ensure_item.lua's own SMELT_WAIT_TICKS
          -- docstring), or on the drills' chests for a raw one (RAW_WAIT_TICKS) -- no
          -- state change, same as "push": reassess next tick until either the stock
          -- arrives (kind flips to "satisfied") or the bounded wait deadline passes
          -- (kind flips to a genuine failure). Any other ready step with a position takes
          -- the wait over (wait_preempted -- review: a 14400-tick wait held her while a
          -- hand-fed boiler ran dry); the task keeps its cursor and its ctx (the
          -- wait's deadline), the next pick starts the other one.
          if game.tick % PREEMPT_CHECK_TICKS == 0 and wait_preempted(cid, c, active) then
            storage.active_step[cid] = nil
            -- (held out of the picks WAIT_YIELD_TICKS: else its full priority picked it
            -- again at once and the other step never started)
            t.wait_held_until = game.tick + WAIT_YIELD_TICKS
            storage.wait_yields = storage.wait_yields or {}
            storage.wait_yields[cid] = (storage.wait_yields[cid] or 0) + 1
          end
        elseif kind == "gather" or kind == "craft" then
          active.state = "ensuring"
          active.ensuring_kind = kind
        elseif kind == "fetch" then
          -- a walk to the place holding the item (task_pool_fetch.lua)
          fetch.begin_walk(c, cid, active, t)
        elseif kind == "chop" then
          -- she walks to the tree and fells it with real mining time (clearing.step_target)
          active.state = "ensuring"
          active.ensuring_kind = "chop"
          active.chop_st = {}
          active.chop_wood_before = c.entity.get_main_inventory().get_item_count("wood")
          active.chop_tree = nearest_tree(c.entity.surface, t.ctx.wood_target)
        else
          ledger.step_failed(
            active.task_id,
            err2 or "ensure_item failed",
            active.step_start_tick,
            active.step_start_walked
          )
          storage.active_step[cid] = nil
        end
      elseif step.type == "remove" then
        -- Pick up an existing entity (2026-07-07, coal_pair upgrade task: reuses
        -- the 2 ALREADY-BUILT coal_pair drills rather than crafting new ones --
        -- Zdendys: "zvedne obe vrtacky, nemusi je vyrabet"). She mines it with real
        -- mining time (task_pool_remove.lua, the "removing" state above): the item and
        -- a chest's contents go into her inventory; it stands on when her inventory
        -- cannot hold it. The entity is the one the position means (entity_at.find:
        -- the nearest of that name and force, on it -- a neighbour of the same name
        -- must not be mined). An unresolved position fails the step cleanly (the fuel
        -- step's nil-pos wedge below).
        if active.remove_result then
          ok, err = active.remove_result.ok, active.remove_result.err
          active.remove_result = nil
        else
          local pos = step_target_pos(t, step)
          local want_dir = rail_parts.valid_index(step.dir16) and rail_parts.direction(step.dir16) or nil
          local target = pos and entity_at.find(c.entity.surface, step.entity, pos, c.entity.force, want_dir)
          if step.dir16 ~= nil and not want_dir then
            ok, err = false, "remove: dir16 must be 0-15"
          elseif not pos then
            ok, err = false, "remove: no target position resolved"
          elseif not target then
            -- "Not found" first: a caller tells a part already gone from a real
            -- failure by it (CompanionAPI.pick_up)
            ok, err = false, "Not found: no " .. step.entity .. " at the target"
          elseif entity_at.player_built(target) then
            -- (a player's build: judged by its function, never taken down for its shape;
            -- "Kept" is no "Not found": the caller must not take it for gone)
            ok, err =
              false,
              "Kept: the " .. step.entity .. " at the target was built by a " .. "player -- not taken down"
          else
            pickup.begin(c, active, target)
          end
        end
      elseif step.type == "fuel" then
        local pos = step_target_pos(t, step)
        local inv = c.entity.get_main_inventory()
        -- what she holds free: her task's own reservation and what no other task
        -- reserved (ledger.free_count -- an optional fuel step runs without its full
        -- reservation since 0.16.173, review)
        local have = ledger.free_count(t, step.item, inv.get_item_count(step.item))
        -- NIL-POS CRASH (2026-07-28, live-caught: this exact step permanently wedged
        -- storage.active_step[cid] for the rest of a live episode -- `pos` reaching
        -- here nil, then flowing unguarded into the table.sort comparator added by
        -- THIS SAME NIGHT's nearest-first fix a few hours earlier, crashed every ~5
        -- ticks forever with "attempt to index local 'b' (a nil value)" inside
        -- init.lua's M.distance -- the crash happened BEFORE ok/err was ever
        -- assigned, so the cursor-advance/active_step-release cleanup below never
        -- ran, and go_to()/move_to() (companion.py) reject EVERY subsequent walk
        -- request while active_step[cid] stays set -- explaining why "could not
        -- reach drill" then appeared at many UNRELATED iron/copper positions: the
        -- failure had nothing to do with any specific target, the companion was
        -- simply locked. step_target_pos() legitimately returns nil (see its own
        -- docstring, task_pool_targeting.lua) whenever a step's ctx position isn't
        -- resolved yet -- pick_next() (this file, ~line 190) already guards this
        -- exact case (`pos and u.distance(...) or 0`); this step never got the same
        -- guard. Fail the step cleanly instead of touching pos at all -- matches
        -- this function's own established "ok, err = false, ..." convention used
        -- for every other unresolvable-step case just below.
        if not pos then
          ok, err = false, "fuel: no target position resolved"
        elseif have <= 0 then
          ok, err = false, "no " .. step.item .. " free in inventory"
        else
          -- TYPE-FILTER BUG (2026-07-28, live-caught: belt-row-tap iron-output-
          -- inserter refuel stuck at "still starved" for 790+ consecutive cycles
          -- despite "topped up unit" logging success every time): "burner-inserter"
          -- is an entity NAME, not a `type` -- Factorio 2.0's real `type` value for
          -- every inserter (burner/fast/long-handed/etc) is "inserter". Using the
          -- name here in a `type=` filter matched ZERO inserters, always, silently
          -- -- live-reproduced via RCON: the identical query at the iron-output-
          -- inserter's own position (radius=3) returned only nearby furnaces/drills,
          -- never the inserter itself even at distance 0. Fixed to the real type;
          -- the `if fi then` check right below already skips non-burner inserters
          -- (no fuel_inventory), so widening to all "inserter"-type entities is safe.
          local es = c.entity.surface.find_entities_filtered {
            position = pos,
            radius = FUEL_REACH,
            type = { "furnace", "boiler", "inserter", "mining-drill" },
          }
          -- NEAREST-FIRST BUG (2026-07-28, live-caught during coal-row-refuel discard-
          -- pause investigation, episode 69): find_entities_filtered's return order is
          -- NOT distance-sorted (engine-internal order, observed live: a burner-inserter
          -- 1.58 tiles away was returned BEFORE the actual target burner-mining-drill
          -- sitting AT `pos`, distance 0). The delivery loop below spends `remaining`
          -- (the whole step.count budget) on whichever entity it reaches FIRST -- live-
          -- confirmed at (-55,-7): every refuel call handed its entire 10-coal budget to
          -- the row's own local fuel-inserter (room for 45 more, so it absorbed all 10
          -- every time) and the drill AT the query position never received any, despite
          -- the caller (_build_coal_row_refuel, belt_connect_ops.py) walking the
          -- companion to the drill's own exact position and issuing the fuel step
          -- targeted there -- 29+ consecutive low-fuel reads on the drill while its own
          -- neighbor inserter looked "fed". Same root class the mod's OTHER fuel queue
          -- (queues_fuel.lua's find_next_burner) already guards against via its own
          -- explicit table.sort by distance -- this step never got that same sort.
          -- Sorting nearest-to-`pos` first guarantees the entity the caller actually
          -- meant to target gets first claim on the budget; any leftover still spills
          -- over to a genuinely-nearby neighbor exactly as before.
          table.sort(es, function(a, b)
            return u.distance(a.position, pos) < u.distance(b.position, pos)
          end)
          if #es == 0 then
            ok, err = false, "no burner near target"
          else
            local remaining = step.count or 1
            local delivered = 0
            -- swap: the target's other fuel (wood) into her inventory first, so the
            -- item fits it (task_pool_steps.swap_at_target) -- only at her own burner AT
            -- the position; one she cannot empty fails the step, no item handed to
            -- its neighbours (review: they took the whole budget, the step "done")
            local swap_err = steps.swap_at_target(c, step, es[1], pos, have)
            if swap_err then
              es = {}
            end
            for _, e in ipairs(es) do
              if remaining <= 0 then
                break
              end
              local fi = e.get_fuel_inventory()
              if fi then
                local n = math.min(remaining, have)
                local inserted = fi.insert({ name = step.item, count = n })
                if inserted > 0 then
                  c.entity.remove_item({ name = step.item, count = inserted })
                  remaining = remaining - inserted
                  have = have - inserted
                  delivered = delivered + inserted
                end
              end
            end
            -- FALSE-SUCCESS BUG (2026-07-28, same live incident): `ok` was never
            -- set in this branch once `es` was non-empty, so a cycle where every
            -- nearby burner already had a full fuel inventory (confirmed live: all
            -- 4 furnaces/drills sat at fuel=50/50 the whole stall) silently
            -- "succeeded" with delivered=0 -- the caller (_build_coal_row_refuel,
            -- belt_connect_ops.py) logged "topped up unit" every single attempt
            -- while the real fuel count never moved, hiding the failure completely.
            if swap_err then
              ok, err = false, swap_err
            elseif delivered == 0 then
              ok, err = false, "no burner nearby had room for " .. step.item
            else
              ledger.consume(t, step.item, delivered) -- used up: out of the reservations
              if step.item == "coal" then -- (the early coal wait's trace: where her coal goes)
                log(
                  string.format(
                    "[ai-companion] [COALPUT] fuel step: %d coal into burners at "
                      .. "(%.1f,%.1f) (task %s kind %s)",
                    delivered,
                    pos.x,
                    pos.y,
                    tostring(t.id),
                    tostring(t.kind)
                  )
                )
              end
              result = { inserted = delivered, item = step.item } -- (reported in step_results)
            end
          end
        end
      elseif step.type == "insert" then
        ok, err = run_insert(c, t, step)
      elseif step.type == "set_recipe" then
        ok, err = run_set_recipe(c, t, step)
      elseif step.type == "replace" then
        ok, err = run_replace(c, t, step)
      elseif step.type == "fill" then
        ok, err, result = machine_steps.run_fill(c, t, step)
      elseif step.type == "take_out" then
        ok, err, result = machine_steps.run_take_out(c, t, step)
      elseif step.type == "take_belt" then
        ok, err, result = machine_steps.run_take_belt(c, t, step)
      elseif step.type == "take" then
        ok, err = run_take(c, t, step)
      elseif step.type == "find_patch" then
        ok, err = run_find_patch(c, t, step)
      elseif step.type == "find_existing" then
        ok, err = run_find_existing(c, t, step)
      elseif step.type == "set_position" then
        ok, err = run_set_position(c, t, step)
      elseif step.type == "verify_tile" then
        ok, err = run_verify_tile(c, t, step)
      elseif step.type == "read_drop_position" then
        ok, err = run_read_drop_position(c, t, step)
      else
        ok, err = false, "unknown step type " .. tostring(step.type)
      end

      -- "place"/"ensure_item" are fully handled above (either resolved inline, or
      -- transitioned to their own separate polling state) -- every OTHER step
      -- type completes synchronously within this same tick, so their ok/err is
      -- resolved here.
      if
        step.type ~= "place"
        and step.type ~= "ensure_item"
        and step.type ~= "lay"
        and active.state == "acting"
      then
        if ok then
          -- step_ticks: see the "ensure_item" cursor-advance site above for the
          -- full rationale (same capture, same pre-increment cursor key).
          ledger.step_record(t, step, active.step_start_tick, active.step_start_walked)
          if result then
            -- what the step moved (a fill's {inserted, item, into}, a take_out's
            -- {extracted, item}), reported back:
            -- [{step = index, ...}] in fac_task_status step_results
            result.step = t.cursor
            t.step_results = t.step_results or {}
            t.step_results[#t.step_results + 1] = result
          end
          t.cursor = t.cursor + 1
          -- (a fuel / insert step's item: the need recomputed for the steps ahead)
          ledger.step_passed(t, step)
          storage.active_step[cid] = nil
          if t.cursor > #t.steps then
            ledger.complete_task(active.task_id)
          end
        else
          ledger.step_failed(active.task_id, err, active.step_start_tick, active.step_start_walked)
          storage.active_step[cid] = nil
        end
      end
    end

    if active.state == "laying" then
      local res, why = lay.tick(cid, c, t, step, active)
      if res == "done" then
        ledger.step_record(t, step, active.step_start_tick, active.step_start_walked)
        t.cursor = t.cursor + 1
        storage.active_step[cid] = nil
        if t.cursor > #t.steps then
          ledger.complete_task(active.task_id)
        end
      elseif not res then
        ledger.step_failed(active.task_id, why, active.step_start_tick, active.step_start_walked)
        storage.active_step[cid] = nil
      end
      goto continue
    end

    if active.state == "building" then
      local st = queues.get_build_status(cid)
      if st.active then
        goto continue -- still building, check again next tick
      elseif st.placed then
        -- Sync ctx to the REAL placed position (2026-07-07, live-caught): create_entity
        -- can snap a 2x2 entity to a different grid alignment than the 1x1 ore tile
        -- position find_patch recorded (observed: requested (46.5,-185.5), actually
        -- landed at (47,-185)). Fuel steps use step_target_pos too, so this must happen
        -- before a later step's target position is read.
        if step.which == "primary" and st.position then
          t.ctx.px, t.ctx.py = st.position.x, st.position.y
        elseif step.which == "secondary" and st.position then
          t.ctx.sx, t.ctx.sy = st.position.x, st.position.y
        end
        -- the placed entity's item is used up: out of the shared reservations (ledger;
        -- a rail's placing item, rail_parts.item_of)
        ledger.consume(t, rail_parts.item_of(step.entity))
        -- what the task put down, at its REAL position (build_plan.placed: what to pick
        -- up again after a task that did not finish -- for any task, a candidate's place too)
        if st.position then
          t.placed = t.placed or {}
          t.placed[#t.placed + 1] = rail_parts.record(step.entity, st.position, st.direction)
        end
        -- step_ticks: see the "ensure_item" cursor-advance site (near line 404) for
        -- the full rationale. This is the "place" step's own completion point.
        ledger.step_record(t, step, active.step_start_tick, active.step_start_walked)
        t.cursor = t.cursor + 1
        storage.active_step[cid] = nil
        if t.cursor > #t.steps then
          ledger.complete_task(active.task_id)
        end
      else
        ledger.step_failed(
          active.task_id,
          st.error or "build failed",
          active.step_start_tick,
          active.step_start_walked
        )
        storage.active_step[cid] = nil
      end
    end

    if active.state == "ensuring" then
      -- Polls whichever underlying queue/walk start_ensure_item_action started,
      -- to completion, then falls back to "acting" so the NEXT "acting" pass
      -- reassesses t.ctx.ensure_stack fresh (real inventory counts, not a
      -- remembered target) -- exactly like ensure_item's own Python recursion,
      -- one incremental step of progress per round trip through this state.
      if active.ensuring_kind == "gather" then
        local st = queues.get_gather_status(cid)
        if st.active then
          goto continue
        end
        active.state = "acting"
      elseif active.ensuring_kind == "craft" then
        local st = queues.get_craft_status(cid)
        -- (and her own crafting queue empty: the craft queue ends with its last
        -- begin_crafting, the product comes a craft's time later -- live: the step saw
        -- 4 of 5 gears and crafted 5 more; bounded: crafts the controller queued too
        -- count there -- after CRAFT_QUEUE_WAIT_TICKS the step judges her stock anyway)
        if st.active then
          goto continue
        end
        if c.entity.crafting_queue_size > 0 then
          active.craft_queue_until = active.craft_queue_until or game.tick + CRAFT_QUEUE_WAIT_TICKS
          if game.tick < active.craft_queue_until then
            goto continue
          end
        end
        active.craft_queue_until = nil
        active.state = "acting"
      elseif active.ensuring_kind == "fetch_walk" then
        if fetch.poll(c, cid, active, t) then
          goto continue
        end
      elseif active.ensuring_kind == "chop_walk" or active.ensuring_kind == "chop_mine" then
        -- (a chop a save of an older mod left half done: it starts again as the timed chop)
        storage.walking_queues[cid] = nil
        active.ensuring_kind = "chop"
        active.chop_st = {}
        active.chop_wood_before = c.entity.get_main_inventory().get_item_count("wood")
        active.chop_tree = nearest_tree(c.entity.surface, t.ctx.wood_target)
      elseif active.ensuring_kind == "chop" then
        local tree = active.chop_tree
        if tree and clearing.step_target(cid, c, active.chop_st, tree) == "busy" then
          goto continue
        end
        -- (the tree is down, or left standing: not reached, not mined in time, or gone
        -- to another before she came -- a tree that gave no wood is not tried again)
        local inv = c.entity.get_main_inventory()
        if inv.get_item_count("wood") > active.chop_wood_before then
          t.ctx.wood_chop_count = (t.ctx.wood_chop_count or 0) + 1
        else
          local key = math.floor(t.ctx.wood_target.x) .. "," .. math.floor(t.ctx.wood_target.y)
          t.ctx.wood_tried[key] = true
        end
        active.chop_tree, active.chop_st, active.chop_wood_before = nil, nil, nil
        active.state = "acting"
      end
    end
    ::continue::
  end

  -- Companion(s) currently idle -> pick the next (task, step) to start.
  -- MUST also check storage.walking_queues[cid] is empty, not just active_step[cid]
  -- (2026-07-08, Zdendys live-caught via a movement/distance statistics review: "could
  -- not reach furnace" firing even at trivial distances like 12-18 tiles, proving this
  -- was never about map layout). active_step[cid] only tracks whether the TASK POOL
  -- itself is driving this companion -- it says nothing about an UNRELATED walk Python
  -- may have just started via /fac_move_to (e.g. spatial_bc.py's go_to() for furnace
  -- servicing, iron_drill upgrade, etc.), which sets storage.walking_queues[cid]
  -- directly without ever touching active_step[cid]. Without this guard, THIS loop
  -- runs every tick and, the moment a task-pool task is ready to walk somewhere, freely
  -- overwrites storage.walking_queues[cid] mid-flight -- silently discarding whatever
  -- unrelated destination Python had just set, so the companion walks toward the
  -- task-pool's target instead while Python's wait_arrive() keeps blocking on a
  -- destination she was never actually walking to anymore. Confirmed live: coal_pair's
  -- task-pool build was active in the SAME window as a failed "could not reach furnace"
  -- iron_drill-upgrade go_to(), at a distance (12-18 tiles) trivially walkable otherwise.
  -- Extended (2026-07-08, task #42, same session as the walking_queues fix above):
  -- walking_queues[cid] alone only protects the WALKING phase of gather/fuel/build/
  -- belt_queues -- once one of those arrives and moves on to its own "acting" phase
  -- (mining, fueling, placing), walking_queues[cid] clears (arrival) while the
  -- companion is STILL busy for that subsystem's purposes. Without also checking
  -- these, the task pool could grab a companion mid-mine/mid-fuel/mid-build from a
  -- direct (non-task-pool) command and redirect her walking_queues[cid] to its own
  -- target, corrupting that other queue's in-progress state. The pool's own steps DO
  -- start some of these (a place step's start_build, ensure_item's start_gather) --
  -- their entries are covered by active_step[cid] while those steps run. A finished
  -- entry holds the pool ENDED_GRACE_TICKS more (holds_pool), so a pool step's
  -- start_build / start_gather cannot overwrite a result its other caller has not
  -- read yet.
  for cid, c in pairs(storage.companions or {}) do
    note_controller_hold(cid, false)
    if
      c.entity
      and c.entity.valid
      and not storage.active_step[cid]
      and not storage.walking_queues[cid]
      and not busy_elsewhere(cid)
    then
      local task_id = pick_next(cid, c, true)
      -- (the pool had its turn: an unbroken hold of the controller's walks starts anew)
      note_controller_hold(cid, true)
      if task_id == M.CONTROLLER then
        -- the controller's queued command starts now; its own queue holds the pool
        -- from here (busy_elsewhere / walking_queues)
        requests.run(cid)
      elseif task_id then
        local t = storage.tasks[task_id]
        local step = t.steps[t.cursor]
        local pos = step_target_pos(t, step)
        if pos and u.distance(c.entity.position, pos) > targeting.step_reach(c.entity, step) then
          storage.walking_queues[cid] = { target = pos }
          -- approach_deadline (2026-07-08/09, live-caught: run_reactive's own new
          -- async-pending stale-exemption -- added specifically to stop penalizing
          -- LEGITIMATE in-flight task-pool work -- immediately started firing its
          -- "task-pool work pending for 40 actions with no resolution" backstop
          -- repeatedly, live, meaning this "walking" state genuinely never resolves
          -- on its own sometimes). Root cause: unlike EVERY OTHER queue type in this
          -- codebase (queues.lua's tick_gather_queues/tick_fuel_queues/
          -- tick_build_queues, pathfind.lua's belt_connect walk), this generic
          -- task-pool "walking" state (tick()'s own handler right above) had NO
          -- deadline at all -- if storage.walking_queues[cid] never clears (a
          -- persistently blocked approach, or some other queue silently claiming the
          -- companion mid-walk), active.state just sits at "walking" forever, the
          -- task never transitions to done/failed, and Python's own task_status()
          -- poll waits indefinitely. Distance-scaled exactly like
          -- tick_gather_queues' own q.approach_deadline (25 ticks/tile, floor 1800)
          -- for consistency with the rest of the codebase's convention.
          local walk_deadline = u.approach_deadline(c.entity.position, pos)
          -- step_start_tick (2026-07-28, action-timing instrumentation): stamped
          -- once here, when the step FIRST enters active_step -- covers the
          -- walking phase too, so the eventual step_ticks entry (see M.tick's own
          -- cursor-advance sites) reflects the full wall-to-wall duration, not
          -- just the "acting" sub-phase. Never reset by the later
          -- walking->acting transition (M.tick just flips active.state in place).
          -- route_extend: the walk's first route may extend the deadline to its length
          -- (control.lua on_script_path_request_finished)
          storage.active_step[cid] = {
            task_id = task_id,
            state = "walking",
            approach_deadline = walk_deadline,
            step_start_tick = game.tick,
            route_extend = true,
            step_start_walked = activity.walked(cid),
          }
        else
          storage.active_step[cid] = {
            task_id = task_id,
            state = "acting",
            step_start_tick = game.tick,
            step_start_walked = activity.walked(cid),
          }
        end
      end
    end
  end
end

-- Diagnostic (2026-07-09, task pool investigation): dumps everything relevant to WHY a
-- companion's task-pool work might be stuck -- active_step state/deadline, the task's
-- own status/cursor/needs, walking_queues entry, and the busy_elsewhere flags -- in one
-- call, so a live stall can be root-caused without guessing from static code reading.
-- Read-only, no side effects.
function M.get_diag(cid)
  local active = storage.active_step and storage.active_step[cid]
  local out = {
    active_step = active and {
      task_id = active.task_id,
      state = active.state,
      approach_deadline = active.approach_deadline,
      ticks_until_deadline = active.approach_deadline and (active.approach_deadline - game.tick) or nil,
      candidate_retry_deadline = active.candidate_retry_deadline,
      candidates_cleared = active.candidates_cleared,
      ensuring_kind = active.ensuring_kind,
      fetch_deadline = active.fetch_deadline,
      craft_queue_until = active.craft_queue_until,
      fetch_target = (function()
        local t = storage.tasks[active.task_id]
        return t and t.ctx and t.ctx.fetch or nil
      end)(),
    } or nil,
    walk_preempts = storage.walk_preempts and storage.walk_preempts[cid] or 0,
    walking_queue = storage.walking_queues and storage.walking_queues[cid] and {
      target = storage.walking_queues[cid].target,
    } or nil,
    busy_gather = (storage.gather_queues and storage.gather_queues[cid]) and true or false,
    busy_fuel = (storage.fuel_queues and storage.fuel_queues[cid]) and true or false,
    busy_build = (storage.build_queues and storage.build_queues[cid]) and true or false,
    busy_belt = (storage.belt_queues and storage.belt_queues[cid]) and true or false,
    -- 3 queue types added 2026-07-09 (task #46, "faster error diagnosis"): get_diag
    -- otherwise silently omitted these 3 of the 7 async queue types that
    -- companion_queue_status (init.lua) already knows about, so a companion stuck
    -- specifically on a harvest/craft/combat queue looked indistinguishable from
    -- "not busy at all" through this diagnostic.
    busy_harvest = (storage.harvest_queues and storage.harvest_queues[cid]) and true or false,
    busy_craft = (storage.craft_queues and storage.craft_queues[cid]) and true or false,
    busy_combat = (storage.combat_queues and storage.combat_queues[cid]) and true or false,
    -- which of the busy_* entries actually hold the pool (busy_elsewhere / holds_pool:
    -- running, or a gather / build ended within its read window) -- busy_* alone is
    -- true for any entry, also a long-finished one
    holds_pool = {
      gather = holds_pool(storage.gather_queues and storage.gather_queues[cid], true),
      fuel = holds_pool(storage.fuel_queues and storage.fuel_queues[cid], false),
      build = holds_pool(storage.build_queues and storage.build_queues[cid], true),
      belt = holds_pool(storage.belt_queues and storage.belt_queues[cid], false),
      -- the controller's walk just ended (controller_walk_held)
      controller_walk = controller_walk_held(cid),
    },
  }
  -- the build queue's own state (where a place step stands: approaching, clearing,
  -- building, stepping_away, escaping -- and its bounded counters)
  local bq = storage.build_queues and storage.build_queues[cid]
  if bq then
    out.build = {
      state = bq.state,
      entity = bq.entity,
      position = bq.position,
      step_away_count = bq.self_collision_step_away_count,
      escape_moves = bq.escape_moves,
      reapproach_count = bq.reapproach_count,
      step_away_target = bq.step_away_target,
      approach = bq.approach,
      approach_deadline = bq.approach_deadline,
      step_away_deadline = bq.step_away_deadline,
      collision_retry_deadline = bq.collision_retry_deadline,
      collision_clear_until = bq.collision_clear_until,
      clearing = bq.clear ~= nil,
      failed = bq.failed,
    }
  end
  if active and active.task_id then
    local t = storage.tasks[active.task_id]
    if t then
      out.task = {
        status = t.status,
        cursor = t.cursor,
        total_steps = #t.steps,
        needs = t.needs,
        step_type = t.steps[t.cursor] and t.steps[t.cursor].type,
      }
    end
  end
  -- Merge in gather's own richer engine-level diagnostics (state/selected/
  -- mining_state_mining/entity_pos, added 2026-07-09 for the #41 stall investigation)
  -- so a stuck-on-gather companion doesn't need a SEPARATE /fac_gather_status round
  -- trip on top of this call (task #46). peek=true (2026-07-11): this function is
  -- explicitly documented as read-only/no-side-effects -- must NOT consume+clear a
  -- gather queue's terminal "done" state (see get_gather_status's own "peek" comment
  -- for why that would silently discard the final gathered count).
  if out.busy_gather then
    out.gather = queues.get_gather_status(cid, true)
  end
  -- Last few entries of the errors ring buffer (task #46): surfaces recent silent
  -- pcall failures (u.error_response/u.log_error, storage.errors, capped 50 total)
  -- right alongside the queue/task state that was active when they happened, instead
  -- of needing a separate /fac_get_errors call and manually correlating timestamps.
  -- Capped at 5 here (not all 50) to keep this diagnostic response focused on what's
  -- actionable RIGHT NOW rather than dumping the whole history every time.
  local errs = storage.errors or {}
  local recent = {}
  for i = math.max(1, #errs - 4), #errs do
    recent[#recent + 1] = errs[i]
  end
  out.recent_errors = recent
  return out
end

return M

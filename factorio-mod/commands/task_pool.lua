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
--   {type="module_swap", x=, y=, item=NAME, count=N, replace={NAME, ...}}
--                                                       -> up to N lower modules (named in
--                                                          replace) in the machine nearest
--                                                          (x, y) exchanged for `item` she
--                                                          holds (module_swap.run) --
--                                                          {swapped, item, into, out}
--   {type="take_out", x=, y=, item=NAME, count=N}        -> up to N out of the entity
--                                                          closest to (x, y): chest,
--                                                          crafter output, fuel
--                                                          (fac_building_empty's take;
--                                                          run_take_out) -- {extracted,
--                                                          item} in step_results
--   {type="walk", x=, y=, reach=R}                    -> she walks to within R of (x, y),
--                                                          nothing more ({x, y} where she
--                                                          stands; task_pool_reach_steps)
--   {type="wire", x=, y=, tx=, ty=, signal=NAME, comparator=OP, constant=N}
--                                                       -> the inserter at (x, y) wired to
--                                                          the entity at (tx, ty), enabled
--                                                          while signal OP N holds
--                                                          (inserter_circuit.wire)
--   {type="wire_chain", x=, y=, reach=R, links={...}} -> she walks to within R of (x, y)
--                                                          and lays that part of the mall's
--                                                          circuit chain (inserter_circuit.chain)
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
--     to mine, the step fails "would mine NAME ...": the controller mines itself;
--     no_mine="never": the same, and nobody mines it -- the furnace feed's, a clearing kit's;
--     carried down to a crafted item's ingredients); no_wait=true
--     (a raw material only from what the stores hold now: where it would wait for the
--     drills, the step fails "no store of NAME ..." at once -- the controller's coal rescue);
--     arms=true (no wait for it or its ingredients -- a furnace, the drills, room: where it
--     would wait, the step fails "arms: no wait for NAME (it would wait: N short)" at once --
--     the carry upkeep's arms); keep=true (her own arms keep, bounded by it: crafted though
--     the hand-craft rule's verdict is "waits" -- P28, the carry upkeep's); carried=true (from
--     what she carries alone, its ingredients too: nothing from places -- the scout away)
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
--   {type="swap_belt", x=, y=, belt=NAME, dir=0..3}     (a mall side chest picked up and the
--                                                        belt's last tile put on its spot; the
--                                                        chest put back when the belt cannot
--                                                        stand -- task_pool_swap_belt.lua)
--                                                       -> the recipe of the machine of that
--                                                          name (a plan's piece's "recipe";
--                                                          task_pool_steps.run_set_recipe)
-- The hand steps (remove, fuel, insert, set_recipe, take, fill, take_out, replace, swap_belt, wire) act
-- only within her reach (replace: her build distance); a walk ends within its own reach.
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
local queues = require("commands.queues")
local clearing = require("commands.clearing")
local ledger = require("commands.task_pool_ledger")
local rail_parts = require("commands.rail_parts")
local pick = require("commands.task_pool_pick")
local common = require("commands.task_pool_tick_common")
local needs = require("commands.task_pool_needs")
local dispatch = require("commands.task_pool_dispatch")
local walk_step = require("commands.task_pool_walk_step")
local act = require("commands.task_pool_act")
local ensure_step = require("commands.task_pool_ensure_step")
local diag = require("commands.task_pool_diag")
local combat_loop = require("commands.combat_loop")
local wave_guard = require("commands.wave_guard")
local targeting = require("commands.task_pool_targeting")
local hold_refusal = require("commands.task_pool_hold_refusal")
local nest_clear = require("commands.nest_clear")
local gathered = require("commands.task_pool_ensure_gathered")
local walks = require("commands.walk")

local M = {}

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
-- A task's status (ledger.get_task_status) with "turn_taken": it waits only for its turn while
-- her time goes to other work, and "turn_holder": what holds her (dispatch.turn_holder; both
-- nil otherwise).
function M.get_task_status(task_id)
  local status = ledger.get_task_status(task_id)
  local holder = dispatch.turn_holder(task_id, storage.tasks[task_id])
  status.turn_taken = holder ~= nil or nil
  status.turn_holder = holder
  return status
end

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
-- (the hand gather an ensuring step started: task_pool_tick_common.end_step_gather)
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
    local own_walk = active.state == "building" or common.walks_own(active)
    if active.state == "building" then
      storage.build_queues[t.cid] = nil
    end
    common.end_own_gather(t.cid, active)
    if common.holds_mining(active) then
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
        walks.stop(t.cid)
      end
    end
  end
  ledger.cancel_task(task_id, "cancelled by its submitter")
  return { cancelled = true }
end

-- the controller's queued direct command as a pick (task_pool_pick.lua)
M.CONTROLLER = pick.CONTROLLER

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

-- The active step dropped -- its task no longer active (failed or cancelled through the
-- ledger), or held by a fight: what it left running stops.
local function drop_step(cid, c, active, t)
  -- (a walk of the step's own stops with it -- review: a task failed or cancelled
  -- through the ledger left her walking to its target, the idle pick blocked)
  if common.holds_mining(active) then
    clearing.release(cid, c) -- (mid-clearing: her mining and steps stop)
  end
  if common.walks_own(active) then
    clearing.release(cid, c) -- (the walk's obstacle mining stops with it)
  end
  common.end_own_gather(cid, active) -- (as M.cancel_task)
  -- (a build it started ends too -- as M.cancel_task: no entity placed after it;
  -- one that finished in this same tick before the task ended -- the needs
  -- give-up runs after the build tick -- is still recorded as placed, review)
  if active.state == "building" then
    local st = queues.get_build_status(cid)
    if t and st.placed and st.position then
      local s = t.steps[t.cursor]
      local rec = rail_parts.record(s and s.entity, st.position, st.direction)
      rec.adopted = st.adopted or nil -- (it stood before: a pick-up leaves it)
      t.placed = t.placed or {}
      t.placed[#t.placed + 1] = rec
    end
    storage.build_queues[cid] = nil
  end
  storage.active_step[cid] = nil
end

-- A fight of hers (commands/combat_loop.lua; docs/combat.md 3.7) holds her step: it stops, the
-- task keeps its cursor and the step starts afresh once she is idle again, before any other
-- (the dispatch waits for that: task_pool_dispatch.busy_elsewhere, then .hold's resume) -- its
-- ensure state cleared, so no wait or attempt bound of it counts the fight, but the step's own
-- deadline (ensure_since) kept: a step
-- held again and again still ends (P8); her flight's walk is kept. A build that already ended
-- is booked by its own poll first (placed: consumed and the step done -- never placed twice).
-- A step whose place lies in a seen nest's danger, or one fights held HOLD_LIMIT times, is
-- refused with that cause (commands/task_pool_hold_refusal.lua; a clearing order's hold not counted).
local function hold_for_fight(cid, c, active, t, step)
  if active.state == "building" and not queues.get_build_status(cid).active then
    act.poll_building(cid, active, t, step)
    return
  end
  drop_step(cid, c, active, t)
  local ordered = nest_clear.owns(cid) ~= nil -- (a clearing order's hold: not counted)
  local place = targeting.step_target_pos(t, step)
  local refused = hold_refusal.why(c.entity, t, place, ordered, hold_refusal.flight_cause(cid))
  if refused then
    local why = "a fight holds the step: " .. refused
    log("[ai-companion] [combat] #" .. cid .. " refuses task " .. active.task_id .. ": " .. why)
    common.fail_step(cid, active, why)
    return
  end
  if t.ctx then
    local since = t.ctx.ensure_since
    ledger.clear_ensure_ctx(t)
    t.ctx.ensure_since = since
  end
  combat_loop.keep_flight(cid)
  dispatch.hold(cid, active.task_id)
  log(string.format("[ai-companion] [combat] #%d holds task %d at step %d", cid, active.task_id, t.cursor))
end

-- Whether her walk to the step's place runs into a wave at the base (looked at every
-- wave_guard.RECHECK ticks, the companions spread over them): the step is held as in a fight.
local function into_wave(cid, c, active, t, step)
  if active.state ~= "walking" or not wave_guard.looks_now(cid) then
    return false
  end
  local pos, q = targeting.step_target_pos(t, step), walks.get(cid)
  return wave_guard.blocks(cid, c.entity, pos, pos and targeting.step_reach(c.entity, step), q) ~= nil
end

-- Whether her step is held now: she fights, or its walk runs into a wave.
local function held(cid, c, active, t, step)
  return combat_loop.busy(cid) or into_wave(cid, c, active, t, step)
end

-- One tick of companion `cid`'s active step, by its state; a state that hands over to the
-- next (walking -> acting, acting -> laying / building / ensuring) goes on this same tick.
local function tick_one(cid, active)
  local c = u.get_companion(cid)
  if not c then
    storage.active_step[cid] = nil
    return
  end
  local t = storage.tasks[active.task_id]
  if not t or t.status ~= "active" then
    drop_step(cid, c, active, t)
    return
  end
  local step = t.steps[t.cursor]
  if held(cid, c, active, t, step) then
    hold_for_fight(cid, c, active, t, step)
    return
  end
  if ensure_step.timed_out(cid, c, active, t, step) then
    return
  end
  if active.state == "walking" and not walk_step.tick(cid, c, active, t, step) then
    return
  end
  if active.state == "removing" and act.poll_removing(cid, c, active) then
    return
  end
  if active.state == "acting" and act.act(cid, c, active, t, step) then
    return
  end
  if active.state == "laying" then
    act.poll_laying(cid, c, active, t, step)
    return
  end
  if active.state == "building" then
    act.poll_building(cid, active, t, step)
  end
  if active.state == "ensuring" then
    ensure_step.poll(cid, c, active, t)
  end
end

-- ---- main scheduler tick ----
function M.tick()
  fail_orphans()
  gathered.sweep() -- (what a step gathers is its own before anyone reads her inventory)
  needs.refresh()
  for cid, active in pairs(storage.active_step) do
    tick_one(cid, active)
  end
  -- (companions idle: the next step picked and started -- task_pool_dispatch.lua)
  dispatch.dispatch_idle()
end

M.get_diag = diag.get_diag

return M

-- AI Companion -- GATHER queue (2026-07-19 size-refactor split out of queues.lua): the
-- queue's start, its tick by state and its status. Its states: queues_gather_find.lua,
-- queues_gather_approach.lua, queues_gather_mine.lua; its body respawn:
-- queues_gather_respawn.lua; its mining trace: queues_gather_diag.lua.

local core = require("commands.queues_core")
local requests = require("commands.controller_requests")
local mine_diag = require("commands.queues_gather_diag")
local respawn = require("commands.queues_gather_respawn")
local find = require("commands.queues_gather_find")
local approach = require("commands.queues_gather_approach")
local mine = require("commands.queues_gather_mine")

local _tile_key = core.tile_key
local valid_companion = core.valid_companion
local process_queue = core.process_queue

local M = {}

M.get_mine_diag = mine_diag.get

-- ============ GATHER (autonomous: find reachable patch -> walk -> mine to target) ============
-- Self-contained composite: the mod finds the nearest REACHABLE + SAFE patch of `resource`, walks the
-- companion within reach, and mines it NATIVELY via character.mining_state (same speed/animation/
-- extraction as a real player holding the mine button; amount--, game removes depleted tile), moving
-- to the next patch until the inventory holds `count` of the mined product (or no reachable patch
-- remains). Replaces the Python go_to + start_harvest + poll glue.

function M.start_gather(cid, resource, count, exclude, from_task_pool)
  local c = valid_companion(cid)
  if not c then
    return { error = "Invalid companion" }
  end
  -- Don't steal this companion from an ACTIVE task-pool step (2026-07-08, task #42,
  -- generalizing move.lua's fac_move_to guard from earlier tonight to the other
  -- storage.walking_queues[cid] writers): task_pool.lua's tick() drives a companion
  -- toward its own step targets independently of whatever Python is doing right now:
  -- an unguarded gather() call here would silently overwrite that in-progress walk the
  -- same way direct move_to() used to. Queued instead (controller_requests.lua: never
  -- refused, started by the scheduler).
  --
  -- from_task_pool (2026-07-17, "ensure_item" step type): task_pool.lua's OWN
  -- "acting"/"ensuring" state machine calls this function AS THE IMPLEMENTATION of
  -- an ensure_item step, while storage.active_step[cid] is necessarily already set
  -- (that's how tick() got here in the first place) -- the guard above would
  -- otherwise reject task_pool.lua's own internal call with the exact error message
  -- meant for a DIFFERENT, external caller trying to steal the companion. This flag
  -- is set ONLY by task_pool.lua's own internal call site; every other caller
  -- (Python's /fac_gather, the opening's own gather() helpers) omits it and goes
  -- through the gate.
  if not from_task_pool then
    local queued = requests.gate(cid, "gather", { resource = resource, count = count, exclude = exclude })
    if queued then
      return queued
    end
  end
  -- exclude (2026-07-07, Zdendys/Claude: replacing the Python-side manual
  -- goto_resource()+mine_and_wait() flow, which needed its OWN distance-vs-
  -- MINE_DIST guessing purely to know "did I arrive" -- a guessed threshold
  -- that kept landing on the wrong side of the mod's real MINE_ADJACENT_RANGE
  -- boundary across 3 separate live-caught bugs today. gather() already does
  -- the whole walk+adjacency+mine cycle server-side with no Python distance
  -- math at all; the ONE thing it was missing to fully replace goto_resource
  -- was a way for the CALLER to say "skip these positions, already proven
  -- unreachable/exhausted this episode" -- goto_resource's own persistent
  -- per-resource exclude list (spatial_bc.py's resource_exclude). Optional
  -- list of {x=,y=} tables, seeded into q.blacklist UPFRONT using the SAME
  -- tile-key format find_reachable_resource/tick_gather_queues already use
  -- internally for patches THIS queue discovers unreachable on its own.
  local blacklist = {}
  if exclude then
    for _, p in ipairs(exclude) do
      blacklist[_tile_key(p)] = true
    end
  end
  storage.gather_queues[cid] = {
    resource = resource,
    target = count,
    state = "find",
    last_mine_tick = 0,
    blacklist = blacklist,
    -- run_start_tick/run_end_tick (2026-07-28, action-timing instrumentation,
    -- batch 2): unlike harvest_queues, this domain already has a "done"-freeze
    -- grace period (see get_gather_status's own TERMINAL comment below) -- so
    -- run_end_tick, set at each q.state="done" transition, IS reliably readable
    -- by the next status poll before the entry is actually deleted.
    run_start_tick = game.tick,
  }
  return { started = true, resource = resource, target = count }
end

local STATES = { find = find.tick, approach = approach.tick, mine = mine.tick }

function M.tick_gather_queues()
  process_queue("gather_queues", function(cid, q, c)
    -- TERMINAL: freeze here until get_gather_status consumes+clears this entry -- same fix
    -- already applied to build_queues/fuel_queues (see those functions' own "TERMINAL"
    -- comments above). Returning true immediately on completion used to delete the queue
    -- in the SAME tick completion was detected, so a Python status poll a moment later saw
    -- plain "active:false" with NO "gathered" field at all -- gather()'s on_poll callback
    -- in companion.py then kept reporting whatever "gathered" value it had last observed
    -- WHILE still active, which is systematically short of the real total whenever the
    -- final unit(s) are credited to inventory by the engine between one process_queue tick
    -- and the next, and this very completion sweep removes the queue before any poll can
    -- ever observe "active:true, gathered:target". Root-caused 2026-07-11 from a
    -- reproducibly exact target-1 result (never target) across 5 independent live attempts,
    -- scripts/live_investigate_mode_a_preposition.py, /tmp/preposition.log -- see
    -- game_progress.md's "gather()-returns-(target-1)" entry for the full trace.
    if q.state == "done" then
      return false
    end
    local state = STATES[q.state]
    if not state then
      return true
    end
    state(cid, q, c, c.entity.surface, c.entity.get_main_inventory())
    return false
  end)
end

-- Manual/test-triggerable entry point for the SAME respawn mechanism the automatic
-- SELECT_FAIL_RESPAWN_STREAK trigger above uses (2026-07-11). Exposed as its own command
-- (commands/companion.lua's /fac_respawn_entity) both as a genuine manual escape hatch --
-- Phase 2 of the mode-a-select-fail investigation recommended exactly this ("destroying and
-- respawning the affected companion onto a fresh entity... is a verified, working recovery")
-- as an operator action for a companion that looks permanently stuck for any reason -- and so
-- this exact code path (entity destroy+recreate+inventory transfer) can be exercised directly
-- in a live test without waiting for the rare, real select-fail trigger to occur naturally.
function M.debug_respawn_entity(cid)
  local c = valid_companion(cid)
  if not c then
    return { error = "Invalid companion" }
  end
  local ok = respawn.respawn(cid, c)
  return { respawned = ok }
end

function M.get_gather_status(cid, peek)
  local q = storage.gather_queues[cid]
  if not q then
    return { active = false }
  end
  local c = valid_companion(cid)
  local have = (c and q.product)
      and c.entity.get_main_inventory().get_item_count(q.product) - (q.start_count or 0)
    or 0
  -- blacklist tile-keys (2026-07-07): lets the Python caller fold any patch THIS
  -- run discovered unreachable into its OWN persistent exclude list, so a LATER
  -- gather() call (this queue is per-call, not per-episode) doesn't waste an
  -- approach_deadline cycle re-discovering the same dead patch.
  local bl = {}
  if q.blacklist then
    for k in pairs(q.blacklist) do
      bl[#bl + 1] = k
    end
  end
  -- ENGINE-level mining diagnostics (2026-07-09, iron-ore gather-stall investigation):
  -- q.state="mine" alone doesn't reveal whether the ENGINE actually has a valid
  -- selected/mining_state -- exposing the real character.selected/mining_state lets a
  -- live poll catch the exact tick things diverge (e.g. selected pointing at something
  -- other than the intended resource, or mining_state.mining reading false/true
  -- unexpectedly) instead of only learning about a stall after the fact via the
  -- generic force-stop backstop.
  local selected_name, mining = nil, nil
  if c then
    selected_name = c.entity.selected and c.entity.selected.name or nil
    mining = c.entity.mining_state and c.entity.mining_state.mining or false
  end
  -- Terminal state consumed HERE (not by tick_gather_queues) -- same fix as
  -- get_build_status/get_fuel_status: the final "gathered" count (computed live above from
  -- the still-intact q.product/q.start_count) must survive at least until a Python poll
  -- actually reads it, instead of being deleted the same tick completion was detected and
  -- forcing the caller to fall back on a stale pre-completion value (see the "TERMINAL"
  -- comment in tick_gather_queues for the full root-cause trace).
  --
  -- peek (2026-07-11): task_pool.lua's get_diag() merges this call's result into its own
  -- explicitly-documented "read-only, no side effects" diagnostic snapshot -- calling this
  -- in normal (consuming) mode from there would let a mere DIAGNOSTIC read silently clear a
  -- gather queue's one-and-only terminal "done" read, discarding the final gathered count
  -- before /fac_gather_status ever got a chance to see it -- the exact same class of bug
  -- this whole TERMINAL mechanism exists to prevent, just via a different call path. When
  -- peek is truthy, report the terminal state without consuming it, leaving the real
  -- /fac_gather_status poll (companion.py's gather()) as the only consumer.
  if q.state == "done" then
    if not peek then
      storage.gather_queues[cid] = nil
    end
    return {
      active = false,
      resource = q.resource,
      target = q.target,
      gathered = have,
      blacklist = bl,
      entity_pos = q.entity_pos,
      selected = selected_name,
      mining_state_mining = mining,
      run_start_tick = q.run_start_tick,
      run_end_tick = q.run_end_tick,
      none_why = q.none_why, -- (why the search found no usable tile, when it ended so)
    }
  end
  return {
    active = true,
    resource = q.resource,
    target = q.target,
    gathered = have,
    state = q.state,
    blacklist = bl,
    entity_pos = q.entity_pos,
    selected = selected_name,
    mining_state_mining = mining,
    run_start_tick = q.run_start_tick,
    run_end_tick = q.run_end_tick,
  }
end

-- the controller's queued gather, started by the scheduler (controller_requests.lua)
requests.register("gather", function(cid, a)
  return M.start_gather(cid, a.resource, a.count, a.exclude)
end)

return M

-- The gather queue's MINE state (queues_gather.lua): she mines the ore tile natively (its
-- entity selected, mining_state held) until the target is met; a tile that cannot be
-- selected, or yields nothing for MINE_STUCK_TICKS, is blacklisted (her body respawned
-- once) and the next candidate is found.
local u = require("commands.init")
local core = require("commands.queues_core")
local inv_watch = require("commands.inventory_watch")
local obstruction = require("commands.gather_obstruction")
local clearing_release = require("commands.clearing").release
local mine_diag = require("commands.queues_gather_diag")
local respawn = require("commands.queues_gather_respawn")
local find = require("commands.queues_gather_find")

local _tile_key = core.tile_key
local TICK_INTERVAL = core.TICK_INTERVAL
local MINE_ADJACENT_RANGE = core.MINE_ADJACENT_RANGE

local M = {}

-- SELECT_FAIL_TICKS (2026-07-11, live-reproduced iron-ore-gather-returns-0 bootstrap
-- stall, scripts/test_gather_select_fail.py -- see that test + queues.lua's "mine" state
-- comment below for the full mechanism): `character.selected = <entity>` is documented
-- (Factorio runtime API, LuaControl::selected) to SILENTLY CLEAR the selection instead of
-- erroring when the target isn't currently selectable -- confirmed live to happen
-- INTERMITTENTLY for an otherwise perfectly valid, in-range (well under both
-- MINE_ADJACENT_RANGE and the character's own 2.7-tile reach_resource_distance),
-- amount>0 resource tile, with no code-visible cause pinned down (same distance/tile
-- shape succeeds most of the time). A short, tick-count-based (not distance-scaled)
-- retry budget before giving up on THIS tile and trying the next candidate -- small
-- enough to recover fast (a few real seconds even at normal game speed), bounded so it
-- can never itself hang.
-- KNOWN LIMITATION (live-verified 2026-07-11, scripts/test_gather_select_fail.py,
-- select_fail_verify.log): this only self-heals the "selected didn't stick for THIS
-- one tile" shape. A live repro (scratchpad/r8a.log) also caught a SECOND, structurally
-- different failure where `selected` sticks correctly and mining_state.mining stays
-- true continuously for 2500+ ticks at a fine distance, yet gathered stays 0 the whole
-- time -- this guard does nothing there (selected == res, so the branch below never
-- fires). Also, in roughly half of live test runs the "didn't stick" failure recurs on
-- EVERY candidate tried in the session, not just one bad tile -- the blacklist-and-
-- retry below then burns through the entire reachable field before giving up (fast,
-- loud failure instead of a silent hang -- real but modest value), which suggests the
-- true defect may be session-wide rather than per-tile. Root cause of both NOT yet
-- pinned down; see scripts/test_gather_select_fail.py's docstring for the full status.
local SELECT_FAIL_TICKS = 120

-- MINE_STUCK_TICKS (2026-07-27, live-caught RE-CONFIRMATION of this file's own
-- 2026-07-11 "KNOWN LIMITATION" documented above SELECT_FAIL_TICKS: "a live repro...
-- also caught a SECOND, structurally different failure where selected sticks
-- correctly and mining_state.mining stays true continuously for 2500+ ticks at a
-- fine distance, yet gathered stays 0 the whole time -- this guard does nothing
-- there (selected == res, so the branch below never fires)... Root cause of both
-- NOT yet pinned down". Live-caught again today, gathering coal: companion only
-- ~1.1 tiles from the target entity (well within MINE_ADJACENT_RANGE), stuck in
-- "mine" state with ZERO inventory/position change for 605 ticks -- past every
-- existing self-heal in this function (SELECT_FAIL_TICKS never fired, meaning
-- selection genuinely stuck) -- until process_queue's own generic
-- UNIVERSAL_STALE_TICKS=600 backstop force-stopped the WHOLE gather queue,
-- which the caller (resource_search.acquire()/reactive_loop_ops.py's own
-- no-progress guard) escalated into a full EPISODE ABORT.
--
-- This constant does NOT attempt to root-cause the underlying engine mystery
-- (multiple dedicated past investigation rounds already tried and left it open
-- by deliberate choice, see the STATUS comment below) -- it is a SYMPTOM-level
-- mitigation, mirroring this file's own already-proven select-fail recovery
-- (blacklist this one tile, try the next candidate) but triggered by lack of
-- PRODUCT progress instead of lack of selection. Set safely below
-- UNIVERSAL_STALE_TICKS=600 so this queue-local, single-tile recovery fires
-- BEFORE the generic backstop would tear down the whole queue (and hence abort
-- the episode) over what turns out to be one bad candidate.
local MINE_STUCK_TICKS = 300

-- MINE_STUCK_TICKS bookkeeping (2026-07-27, see that constant's own docstring):
-- tracks ticks spent in "mine" state with NO actual product gain -- reset the
-- instant `gathered` actually increases (real progress happened). Deliberately
-- NOT reset on a candidate/tile switch (e.g. a select-fail blacklist moving to
-- the next tile): this mirrors process_queue's own generic UNIVERSAL_STALE_TICKS
-- backstop, which is likewise scoped to the WHOLE queue's total inactivity, not
-- any one candidate -- a gather() call that keeps switching candidates while
-- NEVER actually gaining product is exactly the case this guard exists to catch.
local function track_progress(q, gathered)
  if q.mine_gathered_at_entry == nil or gathered ~= q.mine_gathered_at_entry then
    q.mine_gathered_at_entry = gathered
    q.mine_stuck_ticks = 0
    q.mine_stuck_streak = 0 -- real progress -- any prior stuck-escalation streak no longer matters
  else
    q.mine_stuck_ticks = (q.mine_stuck_ticks or 0) + TICK_INTERVAL
  end
end

-- DIAGNOSTIC (Mode A/B gather-select-fail investigation, see MINE_DIAG_CAP comment above): fresh
-- read BEFORE this cycle's own logic touches anything, so a sample can reveal
-- whether the ENGINE itself flipped mining_state off between our last write and
-- now (as opposed to only ever seeing what WE last wrote). Also captures the SAME
-- two inputs process_queue's own generic UNIVERSAL_STALE_TICKS backstop uses
-- (total inventory count + position) -- tests the hypothesis that some UNRELATED
-- inventory/position change could be resetting that backstop's own counter while
-- the gather-specific product count stays stuck at 0 (which would explain how a
-- Mode-B-shaped stall could run past 600 ticks without the generic backstop
-- catching it).
local function read_before(c, q, inv)
  return {
    mining = c.entity.mining_state and c.entity.mining_state.mining or false,
    total_inv = inv.get_item_count(), -- same call process_queue's own staleness backstop uses
    -- 2026-07-11 Mode A/B research pass: `ti` above sums ALL item types, so it can't answer
    -- "is there room for THIS product" -- can_insert() is the direct engine answer, needed to
    -- confirm/rule out the 2.0.67 "full inventory silently discards mined output" engine change
    -- as a Mode B cause. `mining_progress` is the authoritative countdown value itself -- strictly
    -- better than inferring real accrual from mining_state.mining==true, which only proves the
    -- engine is ATTEMPTING to mine, not that progress is actually advancing.
    can_insert = inv.can_insert({ name = q.product, count = 1 }),
    pos = { x = c.entity.position.x, y = c.entity.position.y },
  }
end

-- Whether the resource entity `e` may be mined (valid, not mined out, not built over).
local function minable(surf, e)
  return e.valid and (e.amount or 0) > 0 and not find.building_covers_tile(surf, e.position)
end

-- HYSTERESIS (2026-07-24, Zdendys's own insight: in normal play, mining follows
-- wherever the player's CURSOR points -- a target only changes when the PLAYER
-- moves the cursor, never spontaneously while it stays still). This code used to
-- re-derive "nearest resource entity to my current position" from scratch on
-- EVERY tick, even while already mid-mine on a perfectly good tile -- so two
-- near-tied neighbor entities (resource entities sit on a 1-unit grid, so
-- immediate neighbors are exactly 1 tile apart) could trade places as "nearest"
-- on a hair of the companion's own position jitter, or an exact floating-point
-- tie in the `d < best_d` comparison below -- silently interrupting
-- mining_progress every time `selected` got reassigned to the new identity (see
-- gather_mid_mine_target_flip_live_evidence_2026_07_18.md: 4 live occurrences,
-- best_d 0.58-1.74 -- exactly this shape, and this exact hypothesis was already
-- flagged as suspected but not yet fixed by the 2026-07-09 diagnostic trace
-- above). FIX: keep mining the SAME entity as last tick for as long as it stays
-- valid, unexhausted, in range, and not newly covered by a building -- the
-- "pick nearest candidate" search only runs on the first tick of a mine attempt,
-- or once the kept tile is actually gone. This also folds in the same
-- building_covers_tile check find_reachable_resource already applies at initial
-- patch selection (2026-07-24, Zdendys: "netezit suroviny pod postavenymi
-- budovami" -- don't mine resources under built buildings) -- a candidate
-- covered by a building (any type, not just mining-drill) is never picked here
-- either, and a KEPT tile that gets built over mid-mine (e.g. a task-pool job
-- places a drill on it) is dropped immediately, forcing a fresh search.
local function pick_resource(c, q, surf)
  local kept = q.last_res
  if kept and minable(surf, kept) then
    local d = u.distance(c.entity.position, kept.position)
    if d <= MINE_ADJACENT_RANGE then
      return kept, d
    end
  end
  -- Pick the NEAREST resource entity to the companion's ACTUAL position, not just any
  -- entity within radius=1 of the originally-recorded q.entity_pos: a resource patch is
  -- many individually-tiled entities ~1 tile apart, so a radius=1 query around q.entity_pos
  -- can catch 2+ neighboring tiles, and an unsorted [1] pick can be the WRONG (slightly
  -- farther) one -- close enough to have satisfied the "approach" exit check against
  -- q.entity_pos, yet just over MINE_ADJACENT_RANGE from where the companion is actually
  -- standing. Live-caught 2026-07-03: state flipped mine->find within one tick, mining_state
  -- never even attempted (selected stayed nil), even though the companion visibly reached
  -- and stopped right next to the coal.
  local candidates = surf.find_entities_filtered { name = q.resource, position = q.entity_pos, radius = 2 }
  local res, best_d = nil, 1e18
  for _, e in ipairs(candidates) do
    if minable(surf, e) then
      local d = u.distance(c.entity.position, e.position)
      if d < best_d then
        best_d, res = d, e
      end
    end
  end
  return res, best_d
end

-- She stops mining this tile and the next candidate is found.
local function leave_tile(c, q)
  c.entity.mining_state = { mining = false }
  q.select_fail_ticks = nil -- leaving "mine" -- don't let a stale count leak into the next tile
  q.last_res = nil
  q.last_res_key = nil
  q.state = "find"
end

-- DIAGNOSTIC TRACE (2026-07-09, task #41 investigation -- purely additive, NOT a
-- behavior change): tests the hypothesis that `res` (re-derived from scratch every
-- tick, see the loop above) could flip between near-tied candidates on consecutive
-- ticks, re-triggering the `selected` reassignment below in a way that might
-- interrupt the engine's mining swing -- the same failure SHAPE as the already-fixed
-- "re-setting mining_state every tick" bug documented below, but for `selected`
-- instead. Logs ONLY on the tick `res` actually changes identity while still mining
-- the same patch (not the first tick, not real patch-exhaustion/find transitions
-- above, which already returned) -- should stay rare/bounded even if the hypothesis
-- is correct, safe to leave in for live investigation of the #41 stall.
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
  q.last_res = res -- hysteresis anchor for next tick, see the HYSTERESIS comment above
  return res_key
end

-- The sample of this mine cycle (mine_diag).
local function record(cid, c, q, inv, at, before, sft)
  mine_diag.record(cid, {
    t = game.tick,
    st = "mine",
    r = at.key,
    d = at.d,
    mb = before.mining,
    ma = c.entity.mining_state and c.entity.mining_state.mining or false,
    sel = c.entity.selected and c.entity.selected.name or false,
    selm = (c.entity.selected == at.res),
    w = c.entity.walking_state and c.entity.walking_state.walking or false,
    g = inv.get_item_count(q.product) - (q.start_count or 0),
    sft = sft,
    ti = before.total_inv,
    ci = before.can_insert,
    mp = c.entity.mining_progress,
    pos = before.pos,
  })
end

-- The selection's retry budget ran out: an obstacle's clearing started (true), else the
-- tile blacklisted, the next candidate found, and her body respawned on the first such
-- episode (the tile cleared again). Returns whether a clearing started, and her inventory
-- (after a respawn: the new one).
local function select_gave_up(cid, c, q, at, inv)
  -- OBSTRUCTION-CLEAR: a tree or rock on or beside the ore tile blocks its
  -- selection for every body alike (the respawn below cannot help); she clears it
  -- in real time (gather_obstruction.lua, driven from the top of this state) and
  -- selects the tile again. Tried once per tile: a tile that still fails after that
  -- falls through to the blacklist.
  if not (q.obs_tried and q.obs_tried[at.key]) and obstruction.start(c, q, at.res, at.key) then
    return true, inv
  end
  u.log_error(
    string.format(
      "gather mine-state: %s at %s never became selectable after %d ticks "
        .. "(best_d=%.2f) -- blacklisting, trying next patch",
      q.resource,
      at.key,
      q.select_fail_ticks,
      at.d
    ),
    "gather_queue"
  )
  q.blacklist = q.blacklist or {}
  -- NARROWED to the single tile that actually failed to select (2026-07-21,
  -- Zdendys's own explicit decision, same live discussion as the
  -- approach_deadline sweep above): the original radius=15 sweep here was
  -- built on the theory that select-fail victims cluster regionally, but
  -- this exact function's own comment history already flagged doubt about
  -- that ("in roughly half of live test runs the 'didn't stick' failure
  -- recurs on EVERY candidate tried in the session, not just one bad
  -- tile" -- SESSION-WIDE, not regional) -- sweeping 15 perfectly good
  -- neighboring tiles over a per-entity/per-session engine glitch is a
  -- second, independent suspected contributor to the recurring
  -- "mass-coal-blacklist" bug, alongside the approach_deadline sweep.
  -- Blacklist exactly `res` (the specific entity that just failed to
  -- select), not q.entity_pos (the original approach target, which can
  -- differ once "mine" has re-derived a closer candidate) or a radius
  -- sweep around it. just_blacklisted kept as a single-element list so
  -- the respawn-undo logic below (which iterates it) needs no other
  -- change.
  local just_blacklisted = { _tile_key(at.res.position) }
  q.blacklist[just_blacklisted[1]] = true
  q.select_fail_ticks = nil
  q.last_res = nil
  q.last_res_key = nil
  q.state = "find"
  -- ENTITY RESPAWN TRIGGER (2026-07-11, see respawn.respawn's own
  -- comment above for the full evidence chain, including the same-day
  -- streak=3 -> streak=1 revision): count consecutive blacklist events with
  -- NO successful select in between -- reset to 0 the instant a select
  -- actually sticks below. Live regression testing found this failure is
  -- strictly bimodal (a candidate either selects every time or fails every
  -- time for the whole SELECT_FAIL_TICKS budget, never partially), so even
  -- ONE full lockout episode (SELECT_FAIL_RESPAWN_STREAK=1) is already a
  -- reliable signal, not noise worth waiting out.
  q.select_fail_streak = (q.select_fail_streak or 0) + 1
  if q.select_fail_streak >= respawn.STREAK then
    if respawn.respawn(cid, c) then
      -- Only undo THIS sweep's own additions (victims of the broken entity) --
      -- leave any other pre-existing blacklist entries (approach_deadline
      -- exclusions, caller-seeded excludes) untouched, see comment above.
      for _, key in ipairs(just_blacklisted) do
        q.blacklist[key] = nil
      end
      -- STALE INVENTORY FIX (2026-07-17, live-caught: "LuaInventory API call
      -- when LuaInventory was invalid" logged with context "gather" in the SAME
      -- tick as this respawn): `inv` (captured at the top of this whole
      -- tick_gather_queues callback, line ~880, BEFORE this respawn could ever
      -- run) still references the OLD character's now-destroyed inventory --
      -- respawn.respawn() calls old.destroy() and reassigns
      -- `c.entity` to the NEW character, but does nothing about THIS function's
      -- own local `inv` variable. The very next use of `inv` below
      -- (record's `g = inv.get_item_count(...)`) then crashed on the
      -- invalid LuaInventory object. Refresh it here so every later use in this
      -- same tick sees the new character's real inventory.
      inv = c.entity.get_main_inventory()
    end
    q.select_fail_streak = 0
  end
  return false, inv
end

-- SELECTION-DID-NOT-STICK GUARD (2026-07-11, live-reproduced via
-- scripts/test_gather_select_fail.py -- root cause of the "gather(iron-ore,N)
-- got only 0 (done, ...)" 12x-in-a-row bootstrap-stall bug, live-caught in
-- test_stage_b_wiring_recheck1.log): Factorio's own docs (LuaControl::selected)
-- say assigning an entity "will select it if it is selectable, otherwise the
-- selection is cleared" -- confirmed live that an entirely valid, in-range,
-- amount>0 resource tile can INTERMITTENTLY fail to become selected (reads back
-- nil) for reasons not pinned down at the script level (the SAME tile/distance
-- succeeds most of the time). The OLD code below set mining_state=true
-- UNCONDITIONALLY whenever the engine wasn't already mining, regardless of
-- whether `selected` actually took -- creating an inert "mining_state.mining=true
-- + selected=nil" zombie that silently mines NOTHING (game.speed=8: ~1.2s) until
-- process_queue's generic UNIVERSAL_STALE_TICKS=600 backstop finally force-stops
-- the WHOLE queue with zero resource-specific diagnostic, reporting
-- {gathered=0, done=true} indistinguishable from "nothing left to mine". Gate
-- mining_state=true on selection having ACTUALLY stuck, and self-heal exactly
-- like the approach_deadline reachability failure above: a short, tick-count
-- retry budget (not distance-scaled -- this isn't a walking failure), then
-- blacklist this tile's whole neighborhood and try the next candidate.
local function select_failed(cid, c, q, at, inv, before)
  q.select_fail_ticks = (q.select_fail_ticks or 0) + TICK_INTERVAL
  if q.select_fail_ticks > SELECT_FAIL_TICKS then
    local clearing
    clearing, inv = select_gave_up(cid, c, q, at, inv)
    if clearing then
      return
    end
  end
  record(cid, c, q, inv, at, before, q.select_fail_ticks or 0)
end

-- MINE_STUCK_TICKS escalation (2026-07-27, see that constant's own docstring):
-- reached ONLY once selection is confirmed fine (selected==res, this whole
-- branch) -- so this is exactly the "selected sticks, mining_state.mining
-- stays true, gathered never advances" mystery this file's own 2026-07-11
-- comment already flagged as a KNOWN, not-yet-root-caused limitation. Escalate
-- the SAME way the select-fail path above does (blacklist this one tile, try
-- the next candidate) rather than let process_queue's generic
-- UNIVERSAL_STALE_TICKS=600 backstop kill the whole queue/episode over it.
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
  c.entity.mining_state = { mining = false }
  q.blacklist = q.blacklist or {}
  local just_blacklisted = { _tile_key(at.res.position) }
  q.blacklist[just_blacklisted[1]] = true
  q.mine_stuck_ticks = 0
  q.mine_gathered_at_entry = nil
  q.last_res = nil
  q.last_res_key = nil
  q.state = "find"
  -- Separate streak counter from select_fail_streak (2026-07-27): that field is
  -- unconditionally reset to 0 a few lines above, every tick selection succeeds
  -- -- including this one -- so reusing it here would never accumulate across
  -- repeated stuck-escalations. SELECT_FAIL_RESPAWN_STREAK=1 reused as the same
  -- threshold, same reasoning as the sibling mechanism: one full stuck-episode is
  -- already a reliable signal.
  q.mine_stuck_streak = (q.mine_stuck_streak or 0) + 1
  if q.mine_stuck_streak >= respawn.STREAK then
    if respawn.respawn(cid, c) then
      for _, key in ipairs(just_blacklisted) do
        q.blacklist[key] = nil
      end
    end
    q.mine_stuck_streak = 0
  end
end

-- The target met: she stops mining (an obstacle's clearing ends too) and the gather is done.
local function target_met(cid, c, q)
  c.entity.mining_state = { mining = false }
  q.run_end_tick = game.tick
  if q.obs_clear then
    clearing_release(cid, c)
    q.obs_clear = nil
  end
  q.state = "done"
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
    target_met(cid, c, q)
    return
  end
  if q.obs_clear then
    clear_obstacle(cid, c, q)
    return
  end
  track_progress(q, gathered)
  local before = read_before(c, q, inv)
  local res, best_d = pick_resource(c, q, surf)
  if not res or best_d > MINE_ADJACENT_RANGE then
    leave_tile(c, q) -- depleted -> next patch
    return
  end
  local at = { res = res, d = best_d, key = note_resource(q, res, best_d) }
  -- NATIVE mining (Zdendys 2026-07-03: "pouzit proste nativni schopnosti postavy"):
  -- setting mining_state lets the GAME ENGINE run the whole cycle -- same speed,
  -- animation, and extraction as a real player holding the mine button. No more manual
  -- res.mine{} timer call; just let the engine run its own mining_time countdown.
  -- `selected` must be set too: mining_state.position only applies to TILE mining
  -- (landfill/cliffs) -- an ore ENTITY is only mined via the currently `selected` entity,
  -- else mining_state=true silently mines nothing (live-caught 2026-07-03: "0/N harvested"
  -- forever, no error).
  --
  -- CRITICAL: do NOT reassign mining_state every tick once it's already active. Live-caught
  -- 2026-07-03 (test_gather_diag.py): re-setting mining_state = {mining=true,...} on EVERY
  -- tick (as the old comment here claimed was "harmless") restarts the engine's per-resource
  -- mining_time countdown each time, so the swing NEVER completes -- state sat at "mine" with
  -- gathered=0 for 36s+ straight, companion stationary the whole time. A real player only
  -- sends the mine-button-down event ONCE and holds it; we now do the same -- only assign
  -- when the engine reports it isn't already mining (a fresh read of mining_state.mining
  -- each tick, not a cached value, so this correctly resumes if the engine ever stops it,
  -- e.g. after the target changes).
  if c.entity.selected ~= res then
    c.entity.selected = res
  end
  if c.entity.selected ~= res then
    select_failed(cid, c, q, at, inv, before)
    return
  end
  q.select_fail_ticks = nil
  q.select_fail_streak = 0
  if not c.entity.mining_state.mining then
    c.entity.mining_state = { mining = true, position = res.position }
  end
  if q.mine_stuck_ticks > MINE_STUCK_TICKS then
    stuck(cid, c, q, at, gathered)
    return
  end
  record(cid, c, q, inv, at, before, 0)
end

return M

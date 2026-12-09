-- The gather queue's mining trace (queues_gather.lua; /fac_mine_diag): a bounded ring of
-- per-cycle samples of one walk-then-mine attempt.
local M = {}

-- DIAGNOSTIC (2026-07-11, Mode A/B gather-select-fail investigation -- see
-- scripts/live_investigate_mode_b.py, scripts/live_investigate_selected_distance.py,
-- scripts/live_investigate_mode_a_preposition.py, scripts/live_investigate_mode_a_
-- nearby_obstacles.py). Records a per-cycle (every TICK_INTERVAL=5 ticks -- finer than
-- any Python-side poll can afford over RCON) sample of mining_state.mining/selected/
-- walking_state/total-inventory/position while in the "mine" state, fetchable via the
-- new /fac_mine_diag <cid> command.
--
-- EXTENSION (2026-07-11, same day, follow-up round): the sampling window now ALSO
-- covers the preceding "approach" (walking) state, not only "mine" -- previously the
-- buffer was reset (wiped) only once "mine" began, so every walking-phase tick was
-- silently discarded before it could ever be observed. This was the completeness
-- critic's own concrete recommendation from the prior round, aimed specifically at the
-- still-open question of what differs between a WALKED arrival and a TELEPORTED one
-- (see the "remains OPEN" paragraph below) -- that transition boundary was entirely
-- unobserved until now. Samples are tagged `st = "approach"` or `st = "mine"` so a
-- consumer can split or filter the two phases of one continuous attempt; the buffer
-- now resets at the START of "approach" (not at the "approach"->"mine" handoff), so one
-- reset covers one whole continuous walk-then-mine attempt at a single candidate tile.
-- Purely additive/observational -- no change to any actual mine-state decision logic.
-- This round did NOT use the extended data to chase the mystery further (by design --
-- see game_progress.md's 2026-07-11 entry for why); that is left to a dedicated future
-- session with fresh capacity.
--
-- STATUS as of 2026-07-11 (KEPT DELIBERATELY, not temporary -- the investigation below
-- used this instrumentation to make real progress and will likely need it again):
-- a 20-attempt live batch found best_d<~1.0 tile reliably fails `selected` (0% stick)
-- while best_d in [1.3,2.0] reliably succeeds (~100% stick) -- but a SURGICAL follow-up
-- (raw teleport+assign, no queue machinery) showed `selected` sticks fine at EVERY
-- distance 0.2-2.2 in isolation, and a PRE-TELEPORT follow-up (teleport to the SAME
-- close distances 0.5-1.9, THEN start the real gather() queue) recorded `selm`=true on
-- 100% of sampled cycles in all 5 attempts (scripts/live_investigate_mode_a_
-- preposition.py, /tmp/preposition.log) -- a clean contrast with the near-0% stick rate
-- typical of a genuine walking-triggered failure -- supporting that the failure is NOT
-- caused by final distance itself, only by arriving there via the natural multi-tick
-- WALKING approach. HONEST CAVEAT (adversarial review caught this before commit): all 5
-- of those attempts nonetheless gathered exactly 14 of the requested 15 (never 15,
-- across 5 independent random maps) -- a separate, oddly consistent off-by-one
-- discrepancy, NOT yet investigated, that is almost certainly unrelated to the
-- selection-stick mechanism (selm stayed 100% throughout) but should not be quietly
-- read as "5/5 clean passes". A nearby-clearable-obstacle (tree/rock) check
-- also found NO correlation (fails with 0 obstacles nearby, passes with 0 or 1). Root
-- cause of what specifically differs between "walked there" and "teleported there"
-- remains OPEN -- one live-confirmed contributing detail: tick_gather_queues runs
-- BEFORE process_walking_queues in the same on_nth_tick(5) dispatch (control.lua),
-- and walking_state is only re-evaluated every TICK_INTERVAL=5 ticks while the ENGINE
-- keeps applying the last-set walking_state continuously in between -- so natural
-- arrival can overshoot the intended stopping point by up to ~1 tile of travel per
-- cycle, which explains the VARIABLE landing distances but not yet the selection
-- failure mechanism itself. Do not remove this instrumentation without re-reading this
-- comment; it is cheap (bounded 4000-entry ring buffer, reset every new mine attempt).
local MINE_DIAG_CAP = 4000
function M.record(cid, sample)
  storage.mine_diag = storage.mine_diag or {}
  local buf = storage.mine_diag[cid]
  if not buf then
    buf = {}
    storage.mine_diag[cid] = buf
  end
  buf[#buf + 1] = sample
  if #buf > MINE_DIAG_CAP then
    table.remove(buf, 1)
  end
end

-- A fresh buffer for companion `cid`: a new attempt at a candidate tile begins.
function M.reset(cid)
  storage.mine_diag = storage.mine_diag or {}
  storage.mine_diag[cid] = {}
end

-- Diagnostic accessor (Mode A/B gather-select-fail investigation) -- returns the
-- per-cycle "mine" state trace buffer for `cid` (empty list if none recorded yet, e.g.
-- never entered "mine").
function M.get(cid)
  storage.mine_diag = storage.mine_diag or {}
  return storage.mine_diag[cid] or {}
end

return M

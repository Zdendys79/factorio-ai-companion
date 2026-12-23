-- AI Companion -- queue-processing shared core (2026-07-19 size-refactor split out of
-- queues.lua). Owns the generic process_queue() tick-driver every tick_*_queues function
-- calls, valid_companion(), the one no-progress clock of a job (advance_stale, its limit
-- UNIVERSAL_STALE_TICKS), and the 2 constants genuinely shared across more than one
-- queue-domain file (TICK_INTERVAL: harvest/gather/combat; MINE_ADJACENT_RANGE: harvest/
-- gather). Everything section-specific (HARVEST/GATHER/CRAFT/BUILD) stays in its own file;
-- queues.lua is the facade over them.

local u = require("commands.init")
local activity = require("commands.activity")
local hand_mining = require("commands.hand_mining")
local events = require("commands.events")
local walks = require("commands.walk")

local M = {}

M.TICK_INTERVAL = 5

-- Real mining requires standing basically ON/adjacent to the resource -- confirmed live
-- 2026-07-03 (Zdendys, watching: "The character is standing right on the coal! Nothing can
-- be mined from a distance."):
-- unlike build/reach_distance (~10) or MINING_RANGE (5, used elsewhere as a generous "still
-- close enough to keep going" bound), native mining_state silently does nothing at a genuine
-- multi-tile distance even with `selected` correctly set -- it only actually starts once the
-- companion is essentially touching the resource tile.
M.MINE_ADJACENT_RANGE = 2

-- The key of the tile at `pos` in a gather's blacklist: one format for the gather's states, the
-- backstop below and the walker's skipped obstacles.
function M.tile_key(pos)
  return math.floor(pos.x) .. "," .. math.floor(pos.y)
end

-- The one no-progress limit of every job of hers (Zdendys: "we could do that as a generic
-- fallback for all actions", "if there's already 600 ticks somewhere, let's use 600 too!"): the
-- queues below and the task pool's lay step (task_pool_lay.lua).
M.UNIVERSAL_STALE_TICKS = 600
-- tiles she must have moved to count as progress (Zdendys: "zmena pozice znamena alespon o 5"):
-- the walker's bypass shuffles her sideways in small steps while she is stuck
local STALE_MOVE = 5

-- Registration indirection (2026-07-19, size-refactor fix): process_queue's own
-- APPROACH-STALL-RESPAWN recovery (see below) needs to call GATHER's own
-- respawn_companion_entity, which stays defined in queues.lua (not yet split out to its
-- own file -- see this repo's own refactor plan) -- and even once it does move to its
-- own file, this module is loaded BEFORE it. A bare forward-declared local (the
-- original single-file pattern) cannot cross a file boundary like that. Instead,
-- whichever file defines the real respawn_companion_entity calls
-- M.register_respawn_fn(respawn_companion_entity) once at its own module load time (a
-- single added line, right after that function's own definition); process_queue below
-- calls through try_respawn(...), which is nil-safe (returns false if nothing has
-- registered yet) -- behaviorally identical to the original single-file forward-
-- declaration, since nothing could call it before its own definition ran there either.
local _respawn_fn = nil
function M.register_respawn_fn(fn)
  _respawn_fn = fn
end
local function try_respawn(cid, c)
  if not _respawn_fn then
    return false
  end
  return _respawn_fn(cid, c)
end

-- Validate companion exists and is valid
function M.valid_companion(id)
  local c = u.get_companion(id)
  return c and c.entity and c.entity.valid and c
end

-- Generic queue processor - eliminates repetition across all tick functions
-- the queues whose job ends are job-end events (commands/events.lua), by their event
-- kind -- id: the companion's
local EVENT_KINDS = { gather_queues = "gather", build_queues = "build" }

-- A queue job's end as its job-end event, once (q.event_sent); `why` when the
-- backstop ended it.
function M.emit_end(queue_name, cid, q, why)
  local kind = EVENT_KINDS[queue_name]
  if not kind or q.event_sent then
    return
  end
  q.event_sent = true
  events.emit({
    kind = kind,
    id = cid,
    cid = cid,
    status = q.state,
    error = why or (q.failed and tostring(q.failed)) or nil,
  })
end

-- The no-progress clock of the record `rec` (rec._stale_*) starts again from `total` and `pos`.
local function reset_stale(rec, total, pos)
  rec._stale_total = total
  rec._stale_pos = { x = pos.x, y = pos.y }
  rec._stale_ticks = 0
end

-- The no-progress clock of a job advanced by one pass (TICK_INTERVAL): rec._stale_ticks counts
-- while NEITHER `total` (what the job changes: her inventory count, or a key holding it and more)
-- NOR her position changed, whatever the job's own checks say. Both together, so a long walk --
-- it changes no item -- is not taken for a stall. The record is the job's own, so jobs that run
-- beside each other keep their own clocks. Its reader compares it to UNIVERSAL_STALE_TICKS.
-- @param rec table the job's record (a queue entry, the lay step's sample)
-- @param total number|string compared for equality
-- @param pos MapPosition
function M.advance_stale(rec, total, pos)
  local moved = rec._stale_pos and u.distance(rec._stale_pos, pos) > STALE_MOVE
  if rec._stale_total == total and rec._stale_pos and not moved then
    rec._stale_ticks = (rec._stale_ticks or 0) + M.TICK_INTERVAL
  else
    reset_stale(rec, total, pos)
  end
end

-- Whether a build is in a state that bounds itself and may show no progress for longer than the
-- backstop allows: she steps off the footprint or keeps her way out (each its own deadline of
-- 1800 ticks or more and a count of its rounds), or she mines an obstacle she reached (a huge
-- rock takes 360 ticks after her walk to it; clearing.lua's MINE_TICKS bounds each).
local function bounds_itself(q)
  return q.state == "stepping_away" or q.state == "escaping" or (q.clear ~= nil and q.clear.mining == true)
end

-- The no-progress clock of one queue entry advanced from her inventory count `total` and her
-- position `pos`; it stands still for a build that bounds itself, and counts afresh once it left
-- that state.
local function update_stale(queue_name, q, total, pos)
  if queue_name == "build_queues" and bounds_itself(q) then
    reset_stale(q, total, pos)
  else
    M.advance_stale(q, total, pos)
  end
end

-- Diagnostic (2026-07-09, live-caught: gather("iron-ore") force-stopped this
-- way intermittently with NO further clue why -- this generic backstop is
-- shared across every queue type, so it never recorded WHERE the companion
-- actually got stuck or what she was walking toward. q.state/q.entity_pos/
-- q.target are nil-safe reads: present on SOME queue types, absent (and
-- harmlessly omitted) on others -- but their TYPE also varies by queue type
-- (e.g. gather_queues' own q.target is the target ITEM COUNT, a plain number,
-- NOT a position -- unlike walking-style queues where target IS a position
-- table). Live-caught the FIRST time this fired: an unguarded string.format
-- assuming q.target.x/.y crashed with "attempt to index field 'target' (a
-- number value)", silently swallowed by guard_tick's own pcall every tick
-- thereafter -- which ALSO meant the mining_state/walking_state reset and
-- to_remove cleanup below NEVER RAN, since the crash happened before reaching
-- them, leaving the stuck queue entry (and the crash) recurring every tick
-- indefinitely instead of actually force-stopping anything. fmt_maybe_pos
-- checks the real type before formatting, so this can never crash regardless
-- of what shape a given queue type's field happens to be.
local function fmt_maybe_pos(v)
  if type(v) == "table" and v.x and v.y then
    return string.format("(%.1f,%.1f)", v.x, v.y)
  end
  return tostring(v)
end

-- The gather approach's recovery before the backstop stops it: a respawn and one more try
-- at the same target the first time (true: the queue goes on), else its tile blacklisted.
-- APPROACH-DEADLINE-VS-UNIVERSAL-STALE GAP (2026-07-12, live-caught: a gather
-- queue got force-stopped by THIS generic backstop while stuck ~2.1 tiles from
-- an ore tile only 0.71 tiles from an iron_furnace_solo the companion had JUST
-- built -- q.state=="approach", q.entity_pos set, blacklist still empty
-- afterward). Root cause: "approach" states compute their OWN specific
-- reachability timeout (gather_queues' approach_deadline = max(1800,
-- distance*25)) -- its floor sits ABOVE
-- UNIVERSAL_STALE_TICKS=600, so for any real, genuinely-motionless companion
-- this generic backstop ALWAYS wins the race first, meaning the specific,
-- blacklist-aware recovery below (the actual "approach" state handler for each
-- queue type) never gets a chance to run -- this generic path used to just
-- delete the queue with NOTHING blacklisted, so a later attempt could walk
-- right back into the exact same obstruction. See
-- approach_deadline_vs_universal_stale_gap.md for the full analysis. Deliberately
-- NOT touching either timeout constant (that tuning may have other reasons not
-- fully understood) -- only mirroring each queue type's OWN existing blacklist
-- blacklist here, before the queue is frozen/deleted below. Keys come from
-- M.tile_key (defined at the top of this file), the exact function behind
-- queues_gather.lua's _tile_key, so both blacklist the same key format.
local function recover_gather_approach(cid, c, q)
  -- APPROACH-STALL-RESPAWN (2026-07-13, live-caught: a FRESH episode's very first
  -- gather("coal",5) call hit "no usable coal within 400 tiles -- blacklisted=667"
  -- almost immediately, tick ~19510 -- ALL 667 reachable coal tiles condemned via
  -- this exact radius=15 sweep, repeated over and over across many gather() calls
  -- this same episode, each one folded into Python's PERSISTENT per-episode
  -- exclude list by resource_search.fold_gather_blacklist). Root cause: this sweep
  -- unconditionally condemns an entire ~radius-15 neighborhood (dozens to 100+
  -- tiles of one contiguous patch) the VERY FIRST time a companion fails to make
  -- real progress for UNIVERSAL_STALE_TICKS -- with NO distinction between "this
  -- neighborhood really is unreachable" and "this ONE companion session currently
  -- can't progress for an unrelated reason". The mode-A/B select-fail
  -- investigation elsewhere in this file already documents a near-identical,
  -- still-not-fully-understood per-entity engine defect that can make EVERY
  -- candidate fail identically for a whole session, walking-triggered specifically --
  -- and the "mine"-state sibling of
  -- this exact bug (SELECT_FAIL_RESPAWN_STREAK below) was already fixed by
  -- respawning the companion's entity BEFORE condemning anything, confirmed live to
  -- resolve the identical symptom. Apply the SAME already-validated mitigation
  -- here: the FIRST time this specific approach attempt stalls, respawn the
  -- companion entity and give it ONE more shot at the SAME target (no blacklist,
  -- no freeze) instead of immediately condemning the whole neighborhood -- q.
  -- _approach_stall_respawned (scoped to this one queue/target, not persisted
  -- across separate gather() calls) guarantees this fires at most once per target,
  -- so a genuinely permanent obstruction still gets blacklisted if the SAME target
  -- stalls again after the respawn (single tile since 2026-10-23, see below).
  if not q._approach_stall_respawned and try_respawn(cid, c) then
    q._approach_stall_respawned = true
    q.approach_deadline = u.approach_deadline(c.entity.position, q.entity_pos)
    q._stale_total, q._stale_pos, q._stale_ticks = nil, nil, 0
    u.log_error(
      string.format(
        "gather_queues generic-backstop: approach toward '%s' at (%.1f,%.1f) stalled "
          .. "for companion %d -- respawned its entity and retrying the SAME target once "
          .. "before blacklisting that tile",
        q.resource,
        q.entity_pos.x,
        q.entity_pos.y,
        cid
      ),
      "gather_queue"
    )
    return true
  else
    -- Same single-tile rule as the "approach" state's own approach_deadline
    -- handler, which was NARROWED to the one candidate tile on 2026-07-21
    -- (Zdendys's own decision, see queues_gather.lua); this backstop copy kept the
    -- old radius=15 "whole neighborhood" sweep until 2026-10-23 (Zdendys: unify on
    -- 1 tile), so a backstop stall still mass-condemned reachable tiles. One
    -- difference stays: the handler goes straight back to "find" in the same
    -- gather() call, while this backstop freezes the queue as "done" -- so each
    -- unreachable tile it hits costs a whole gather() round trip (accepted
    -- tradeoff of the 1-tile rule; Python's exclude folding carries the tile).
    q.blacklist = q.blacklist or {}
    local key = M.tile_key(q.entity_pos)
    local added = q.blacklist[key] and 0 or 1
    q.blacklist[key] = true
    -- Logged (2026-07-12, per this project's "log every silent failure" standing
    -- principle): this recovery would otherwise be entirely invisible.
    u.log_error(
      string.format(
        "gather_queues generic-backstop recovery: blacklisted %d tile(s) of '%s' "
          .. "at entity_pos (%.1f,%.1f) before force-stop -- its own approach_deadline "
          .. "(tick %s) never got a chance to run (this generic backstop fires at "
          .. "%d ticks, always sooner)%s",
        added,
        q.resource,
        q.entity_pos.x,
        q.entity_pos.y,
        tostring(q.approach_deadline),
        M.UNIVERSAL_STALE_TICKS,
        q._approach_stall_respawned and " (after an earlier respawn-retry also stalled)" or ""
      ),
      "gather_queue"
    )
  end
  return false
end

-- The gather mine state's recovery before the backstop stops it: its tile blacklisted.
local function recover_gather_mine(q)
  -- MINE-STATE UNIVERSAL-STALE GAP (2026-07-29, ep129 discard investigation,
  -- live-caught: gather("iron-ore",20) force-stopped repeatedly at the exact
  -- SAME stuck_at/entity_pos across MANY consecutive gather() calls, blacklist
  -- always empty -- live RCON confirmed no obstruction/unwalkable terrain
  -- anywhere nearby, so the companion should have been able to reach and mine
  -- normally). Root cause: this generic backstop's own recovery-blacklist
  -- logic only ever handled q.state=="approach" (added 2026-07-12/13, see that
  -- branch's own APPROACH-DEADLINE-VS-UNIVERSAL-STALE-GAP comment for the full
  -- analysis) -- the sibling "mine" state (character already close enough,
  -- actively trying to select/extract) had NO equivalent recovery at all, so a
  -- stall here just tore the queue down with mining_state/walking_state reset
  -- and an EMPTY blacklist, guaranteeing the very next gather() call for this
  -- resource would walk right back into the identical doomed target. This
  -- codebase's own MINE_STUCK_TICKS=300 (queues_gather.lua) is deliberately
  -- BELOW UNIVERSAL_STALE_TICKS=600 specifically so its own more-specific
  -- recovery should win this race first -- but that mechanism only counts
  -- ticks where mining_state.mining is actually true; if selection itself never
  -- sticks in a way SELECT_FAIL_TICKS's own check doesn't catch either, NEITHER
  -- specific mechanism ever engages, and this generic 600-tick catch-all is the
  -- only thing left to recover at all. Blacklists the single stalled tile only
  -- (2026-10-23, Zdendys: unify on 1 tile -- was a radius=15 "whole patch" sweep,
  -- the same mass-condemnation risk the gather handlers dropped on 2026-07-21;
  -- see the "approach" branch above) -- deliberately NOT adding the
  -- "approach" branch's own respawn-first step here too: that mitigation was
  -- validated for a DIFFERENTLY-diagnosed, walking-specific engine defect
  -- (Mode A/B select-fail), not this mining-adjacent stall, so it is not
  -- assumed to apply here without its own live confirmation.
  -- WHICH tile (2026-10-23, independent-review finding): in "mine" state the tile
  -- actually being mined is the re-derived `res` (q.last_res_key), which can differ
  -- from the original approach target q.entity_pos -- the gather handlers key on
  -- res for exactly that reason (queues_gather.lua). The old radius-15 sweep
  -- covered res by accident; a single tile must be the right one.
  q.blacklist = q.blacklist or {}
  local key = q.last_res_key or M.tile_key(q.entity_pos)
  local added = q.blacklist[key] and 0 or 1
  q.blacklist[key] = true
  u.log_error(
    string.format(
      "gather_queues generic-backstop recovery (mine state): blacklisted %d "
        .. "tile(s) of '%s' (key %s, approach target (%.1f,%.1f)) before force-stop -- "
        .. "queues_gather.lua's own MINE_STUCK_TICKS never got a chance to recover "
        .. "this stall (MINE_STUCK_TICKS is a queues_gather.lua-local, not visible "
        .. "here -- this module loads before it, see this file's own Registration "
        .. "indirection comment above)",
      added,
      q.resource,
      key,
      q.entity_pos.x,
      q.entity_pos.y
    ),
    "gather_queue"
  )
end

-- Each queue type's own recovery before the backstop stops it; true when the gather
-- approach was respawned and goes on (the queue is not stopped this tick).
local function recover(queue_name, cid, c, q)
  if queue_name == "gather_queues" and q.state == "approach" and q.entity_pos and q.resource then
    return recover_gather_approach(cid, c, q)
  elseif queue_name == "gather_queues" and q.state == "mine" and q.entity_pos and q.resource then
    recover_gather_mine(q)
  end
  return false
end

-- (clearing: what she was after -- the stall's diagnosis, smoke 2026-11-20: she
-- stood 605 ticks at the same spot, "state clearing", nothing said which obstacle)
local function clearing_what(q, pos)
  local what = ""
  local ct = q.clear and q.clear.target
  if q.state == "clearing" and ct and ct.valid then
    what = string.format(
      ", clearing %s at (%.1f,%.1f) %.1f tiles off, mining=%s, path=%s, " .. "making room=%s",
      ct.name,
      ct.position.x,
      ct.position.y,
      u.distance(pos, ct.position),
      tostring(q.clear.mining),
      tostring(q.clear.path_mode),
      tostring(q.clear.relief ~= nil)
    )
  end
  return what
end

-- A build stopped by the backstop: failed with the reason, its end event sent.
local function stop_build(cid, q, pos)
  -- a build ends FAILED with the reason, its status poll reads it (factorio-ai
  -- live_verify_place_walks_2026_11_08 B: a chest inside a ring of walls --
  -- she stood at the wall, this backstop deleted the queue, the status read a
  -- bare {active=false}, "no result", and the place was tried again). Stuck on
  -- its approach (her walk to it stops with it), the reason starts as the
  -- approach deadline's, so the caller reads it as unreachable and does not
  -- retry; stuck in another state (stepping_away holds this clock at 0 above),
  -- a plain "no progress" (review: a build wait is no unreachable target).
  local tp = q.position or {}
  local head = "build at (%s,%s) made no progress"
  if q.state == "approaching" then
    walks.stop(cid)
    head = "cannot reach build target (%s,%s)"
  end
  local what = clearing_what(q, pos)
  q.failed = string.format(
    head .. " (no progress for %d ticks: she stands at " .. "(%.1f,%.1f), state %s%s)",
    tostring(tp.x),
    tostring(tp.y),
    q._stale_ticks,
    pos.x,
    pos.y,
    tostring(q.state),
    what
  )
  u.log_error(q.failed .. " (the queues' backstop)", "build_queue")
  q.state = "failed"
  M.emit_end("build_queues", cid, q)
end

-- The backstop stops a queue that made no progress: her mining and walking end; a gather is frozen
-- as done, a route or build fails, any other is removed.
local function stop_stalled(queue_name, cid, c, q, pos, to_remove)
  c.entity.mining_state = { mining = false }
  walks.still(c.entity)
  -- run_end_tick (2026-07-28, action-timing instrumentation, batch 2): this
  -- generic backstop force-stops a queue WITHOUT ever calling its domain's own
  -- tick_*_queues processor (so none of THOSE functions' own run_end_tick=
  -- game.tick writes execute for this path) -- stamped once here, shared
  -- across every queue domain, so a force-stopped run still gets an end tick
  -- instead of leaving run_end_tick nil forever.
  q.run_end_tick = game.tick
  -- (a gather waits as "done" for its status poll, get_gather_status, which reads the blacklist
  -- the recovery above filled; the queues with no such reader are removed at once)
  if queue_name == "gather_queues" then
    -- (a gather's own walk stops with it -- only its own: queues_gather q.walk)
    walks.drop(cid, q.walk)
    q.state = "done"
    M.emit_end(queue_name, cid, q, "the queues' no-progress backstop")
  elseif queue_name == "build_queues" then
    stop_build(cid, q, pos)
  else
    M.emit_end(queue_name, cid, { state = "failed" }, "the queues' no-progress backstop")
    to_remove[#to_remove + 1] = cid
  end
end

-- Whether the running job `q` rests this pass: a fight holds her, so her walk and her hands are the
-- fight's -- the job, going on, would pull her off it, or end as stalled for the time it took. It
-- stops her mining, its no-progress clock stands, and once the fight is over it starts its way
-- `afresh` from where she then stands. A job without `afresh` (a hand craft, a harvest) never rests.
local function rests(cid, q, c, afresh)
  if not afresh or not activity.running(q) then
    return false
  end
  local fighting = activity.fighting(cid)
  if fighting and not q.rests then
    hand_mining.stop(cid, c.entity)
  elseif q.rests and not fighting then
    q._stale_total, q._stale_pos, q._stale_ticks = nil, nil, 0
    afresh(cid, q, c)
  end
  q.rests = fighting or nil
  if fighting then
    q._stale_ticks = 0
  end
  return fighting
end

-- One queue entry's tick: rested for a fight, else the backstop's no-progress check, else its own
-- processor.
local function process_one(queue_name, processor, afresh, cid, q, c, to_remove)
  if rests(cid, q, c, afresh) then
    return
  end
  local total = c.entity.get_inventory(defines.inventory.character_main).get_item_count()
  local pos = c.entity.position
  update_stale(queue_name, q, total, pos)
  if
    q._stale_ticks > M.UNIVERSAL_STALE_TICKS
    and (
      q.state == "done"
      or (q.state == "failed" and queue_name == "build_queues")
    )
  then
    -- (an ended queue waits for the status poll that reads and clears it: she still stands, so its
    -- clock runs on, and stopping it again each tick would only repeat the log)
    return
  end
  if q._stale_ticks > M.UNIVERSAL_STALE_TICKS then
    u.log_error(
      string.format(
        "%s queue for companion %d force-stopped: neither inventory count nor "
          .. "position changed in %d ticks -- no real progress regardless of queue-"
          .. "specific state -- stuck_at=(%.1f,%.1f) queue_state=%s entity_pos=%s target=%s",
        queue_name,
        cid,
        q._stale_ticks,
        pos.x,
        pos.y,
        tostring(q.state),
        fmt_maybe_pos(q.entity_pos),
        fmt_maybe_pos(q.target)
      ),
      queue_name
    )
    -- APPROACH-STALL-RESPAWN (continued, see recover_gather_approach): if the gather
    -- approach chose to respawn+retry instead of condemning the neighborhood,
    -- do NOT touch mining_state/walking_state or freeze/delete the queue this tick --
    -- let it keep running normally with its freshly reset approach_deadline and
    -- staleness counters, exactly as an ordinary in-progress "approach" would.
    if not recover(queue_name, cid, c, q) then
      stop_stalled(queue_name, cid, c, q, pos, to_remove)
    end
    return
  end
  local should_remove = processor(cid, q, c)
  if q.state == "done" or q.state == "failed" then
    M.emit_end(queue_name, cid, q)
  end
  if should_remove then
    to_remove[#to_remove + 1] = cid
  end
end

-- Every entry of the queue `queue_name` one pass on by its `processor` (cid, q, c); a job with
-- `afresh` (cid, q, c) rests while she fights and starts its way again by it (rests).
function M.process_queue(queue_name, processor, afresh)
  local queues = storage[queue_name]
  if not queues then
    return
  end

  local to_remove = {}
  for cid, q in pairs(queues) do
    local c = M.valid_companion(cid)
    if not c then
      to_remove[#to_remove + 1] = cid
    else
      process_one(queue_name, processor, afresh, cid, q, c, to_remove)
    end
  end

  for _, cid in ipairs(to_remove) do
    queues[cid] = nil
  end
end

return M

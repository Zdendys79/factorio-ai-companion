-- Nyara's own fuel upkeep (Zdendys's architecture, factorio-ai docs/architecture_roles.md):
-- the routine upkeep is the mod's, never the controller's. Python never says "this
-- furnace is hungry, put coal in" -- the mod knows it, and such a task rises in her
-- queue the less fuel the burner has left.
--
-- Every SCAN_TICKS, for each companion with upkeep on (/fac_upkeep <id> on), the player
-- burners (furnace, mining drill, boiler, burner inserter) of her surface (one another
-- companion's upkeep task serves left to her) -- the boilers at every scan, the others
-- BURNERS_PER_SCAN at a time in turn (upkeep_scan_burners); the plant's fuel (a boiler's
-- need, a fuel chest's that feeds a boiler) ranks by its urgency (P15, upkeep_need.PLANT_P):
-- a dark plant before every other need, a top-up by its own time left and in at most
-- PLANT_MAX_TASKS of her task slots:
-- - a burner inserter: one that picks up a fuel feeds itself (live: it keeps ~1 item)
--   and is left alone until it stands without fuel at two scans in a row (a drained
--   one never restarts by itself) -- then served by hand, named underfed; any other one
--   is served by its fuel time like an unfed burner (the rules below are the others');
-- - Zdendys 2026-11-09 (docs/architecture_roles.md Decided 5): a burner is fuelled by
--   hand once its fuel is low -- its slot at half a stack or less (upkeep_need
--   FUEL_SKIP_SHARE) or its fuel lasting under 5 minutes (FUEL_LOW_S), whichever comes
--   first -- and then filled to full, the whole room of its slot;
-- - t = the seconds its fuel lasts at its full consumption (the burning fuel's energy
--   left + its fuel slot's); its target = min(TARGET_S, what a full slot lasts) (a
--   boiler's full slot lasts ~111 s); p = log2(target / max(1, t)) -- a production's
--   shortage in TIME left, the priority by its reciprocal (Zdendys), at least MIN_P
--   (a half slot can last far longer than the target -- a task still, the lowest);
-- - its output's fill lowers the part above 1: p' = 1 + (p - 1) x (1 - 0.9 x fill)
--   (products piling up need the supply less; a full output still leaves a little);
-- - a mined-out drill or a furnace with nothing to smelt needs no fuel now -- skipped;
-- - a burner an active task of hers still has a fuel fill of to do (a build plan's
--   fills come after all its pieces) is that task's -- skipped (upkeep_scan_burners);
-- - what feeds it (commands/upkeep_feeds.lua): a supply line of its own (an inserter
--   from a belt or a chest a fuel line fills, a fuel-mining drill -- a coal pair's
--   drills feed each other; an inserter from an ore belt or a plate buffer is none)
--   means it is not hers to serve by hand while one of its sources supplies it
--   (working, at low power too, or waiting for room in it -- an inserter keeps a
--   burner at 5 fuel items, a boiler's ~12 s, so its seconds left tell nothing) and its
--   fuel slot holds at least LINE_MIN_ITEMS (4); a supply line delivering nothing at
--   two scans in a row (an empty belt, a partner drill without fuel, a slot under 4)
--   is named underfed, logged once per UNDERFED_LOG_TICKS; it makes hers, like an unfed
--   one once its fuel lasts under LINE_DRY_S (a sparse belt is slow, not dead), only a
--   boiler of a plant no belt has fed yet and a burner drill on its ore before the
--   electric drill's research (upkeep_scan_burners.belt_reached, keeps_production) -- a
--   drill of a coal pair not while the pair lives: the two feed each other (P4);
-- - a fuel chest an inserter feeds it from, supplied by nothing (Zdendys: she supplies
--   a production or a chest no belt with that material reaches yet), is what she fills
--   (Zdendys 2026-11-09: kept at 4 stacks at least, a task now and then -- found through
--   its burners, kept in a book and judged at every scan: commands/upkeep_chests.lua,
--   upkeep_need.chest_need); a burner of it under FED_DRY_S with no inserter from its
--   chest supplying it at two scans in a row is served by hand too (underfed when the
--   chest has fuel: its inserter does not deliver; one waiting only for the slot to
--   empty -- the chest's wood does not fit the slot's coal -- counts as supplying);
-- - a burner's or a fuel chest's need makes an upkeep task: one fuel step at the
--   burner (an insert step at a fuel chest) with the fuel and the amount
--   upkeep_batch.choose picks (a burner's coal to full, a fuel chest's up to 4 stacks,
--   capped by her free coal above COAL_FLOOR; none she has free coal for are "short" --
--   upkeep_batch.short_entry: what the fetch is to get), priority p' (kept up to date
--   each scan; the task pool's scheduler ranks it with every other task's step by
--   p' ^ (1 / (distance + 1)) -- it may come between a
--   build's steps). A burner given less than its room is marked filling (FILLING_KEEP_
--   TICKS at most): fuelled on past the low mark until full. What feeds a burner whose
--   fuel is not urgent (TARGET_S / 2 or more left) is read again only after
--   FEEDS_RECHECK_TICKS (every line-fed burner passes the low gate; a chest-fed one's
--   chest is kept with it and judged at every scan).
-- At most MAX_TASKS upkeep tasks per companion, the highest p' (nearer first on a tie;
-- one is replaced only by a need REPLACE_MARGIN higher, so ties do not churn). While
-- another task's required steps wait for coal (task_pool_claims.short_of: a dead plate's
-- restart -- P25, the broken production first) a burner with fuel left gets no coal and
-- its open top-up yields its coal; the plant's fuel (P15) and a burner about to go dry
-- (upkeep_scan_tasks.first) still get coal, lent from what the waiting tasks hold reserved.
-- A task
-- no longer needed (and not being acted on) is cancelled quietly; ended upkeep tasks
-- are removed from storage.tasks (nothing polls them). Coal comes from her inventory;
-- burners she has no free coal for are listed as "short" in the status and logged, and
-- getting the coal is an action of its own (commands/upkeep_fetch.lua: a coal store --
-- a coal drill's chest too -- or, while no drill with a chest can be had, mining).
local u = require("commands.init")
local step_cause = require("commands.step_cause")
local task_book = require("commands.task_book")
local Books = require("commands.upkeep_books")
local Claims = require("commands.task_pool_claims")
local Fetch = require("commands.upkeep_fetch")
local Part = require("commands.upkeep_part")
local hold_refusal = require("commands.task_pool_hold_refusal")
local N = require("commands.upkeep_need")
local Feed = require("commands.upkeep_feed")
local Stock = require("commands.upkeep_stock")
local Surplus = require("commands.upkeep_surplus")
local Relief = require("commands.upkeep_relief")
local SideFeed = require("commands.upkeep_side_feed")
local Carry = require("commands.upkeep_carry")
local Turret = require("commands.upkeep_turret")
local LabFill = require("commands.upkeep_lab_fill")
local Regs = require("commands.upkeep_feed_regs")
local Logs = require("commands.upkeep_logs")
local Hand = require("commands.upkeep_hand")
local ScanBurners = require("commands.upkeep_scan_burners")
local DarkFuel = require("commands.upkeep_dark_fuel")
local ScanTasks = require("commands.upkeep_scan_tasks")
local StandIn = require("commands.upkeep_stand_in")
local ScoutSurplus = require("commands.scout_surplus")
local scout_builds = require("commands.scout_builds")

local M = {}

-- the parts with task records of their own, each by the name of its storage.upkeep record, in the
-- order the scan runs them after the burners' tasks: the packs she holds into a lab, feeding the
-- productions no belt feeds, keeping her stock, putting her surplus into the stores, topping up the
-- mall's side-feed chests, keeping what she carries beyond her plates, filling the gun turrets,
-- emptying full outputs
local PARTS = {
  { "lab_fill", LabFill },
  { "feed", Feed },
  { "stock", Stock },
  { "surplus", Surplus },
  { "side_feed", SideFeed },
  { "carry", Carry },
  { "turret", Turret },
  { "relief", Relief },
}

M.SCAN_TICKS = 120
Turret.configure(M) -- (the turrets' dry span is counted in these scan intervals)
M.TARGET_S = N.TARGET_S -- the target stock, in seconds of a burner's consumption
M.MAX_TASKS = 3
-- the task slots a plant need that is not dark may hold (a dark one takes any slot): the
-- plant's top-ups never crowd the other burners out of her slots
M.PLANT_MAX_TASKS = 1
M.FUEL = "coal"
M.MIN_BATCH = 5 -- coal per upkeep task at least (unless the room is less)
M.COAL_FLOOR = 10 -- free coal she keeps for the other tasks
M.WOOD = "wood"
-- a chest-fed burner under this many seconds of fuel, no inserter from its chest
-- supplying it, is served by hand (a scan plus a walk to a far burner take that long --
-- review: 10 s let it run dry before she arrived)
M.FED_DRY_S = 30
-- a burner on a supply line delivering nothing is hers only under this many seconds of
-- fuel (upkeep_need.lua; a near build's steps still outrank a far upkeep task)
M.LINE_DRY_S = N.LINE_DRY_S
M.REPLACE_MARGIN = 0.5 -- a kept task is replaced only by a need this much higher
local UNDERFED_LOG_TICKS = N.UNDERFED_LOG_TICKS
-- (also how long upkeep_status.lua lists a burner as short)
M.SHORT_LOG_TICKS = 18000
local SHORT_LOG_TICKS = M.SHORT_LOG_TICKS
-- what feeds a burner whose fuel is not urgent (TARGET_S / 2 or more left) is read
-- again after this many ticks (review of 0.16.177: since the half-slot rule every
-- line-fed burner -- 5 items -- passes the scan's gate; feeds() is area searches)
M.FEEDS_RECHECK_TICKS = 600

function M.init()
  -- storage.upkeep = {enabled = {[cid] = true}, arms_only = {[cid] = true}: off but for her
  --   arms (set_arms_only), tasks = {[cid] = {[key] = task_id}},
  --   last_scan = {[cid] = tick},
  --   backoff = {[cid] = {[key] = her hold of a burner (upkeep_part.hold_off)}},
  --   down = {[cid] = {[key] = {first, last, path}: scan ticks its supply delivered
  --   nothing}} (made by the scan), fetch (commands/upkeep_fetch.lua), fetched (upkeep_fetched.lua),
  --   logs = {[book] = {[cid] = {[key] = tick logged}}} -- the books underfed, short,
  --   blocked (key "coal": another task waited for coal), noroom; under one table so a
  --   book's name can never be a state field's (review: a "fetch" book's pruning
  --   deleted the fetch task's id),
  --   filling = {[cid] = {[key] = tick}}: a burner (a fuel chest) a task filled less
  --   than full (than 4 stacks; her coal or wood ran short) -- fuelled on past the low
  --   mark until full,
  --   chests = {[cid] = {[chest key] = {chest, burners, tick}}}: the fuel chests she
  --   supplies (found through their burners), their burners read at tick,
  --   feeds_seen = {[cid] = {[key] = {tick, kind, chest}}}: what feeds a burner whose
  --   fuel is not urgent ("other" / "chest" -- its nearest fuel chest -- / "none"), kept
  --   FEEDS_RECHECK_TICKS (a "chest" record whose chest is gone is dropped),
  --   hand_served (commands/upkeep_hand.lua),
  --   belt_fed = {["surface|place"] = {si, x, y}}: the boiler places a belt has fed (made by
  --   the scan)}
  storage.upkeep = storage.upkeep or {}
  storage.upkeep.enabled = storage.upkeep.enabled or {}
  storage.upkeep.arms_only = storage.upkeep.arms_only or {}
  storage.upkeep.tasks = storage.upkeep.tasks or {}
  storage.upkeep.last_scan = storage.upkeep.last_scan or {}
  storage.upkeep.backoff = storage.upkeep.backoff or {}
  storage.upkeep.logs = storage.upkeep.logs or {}
  storage.upkeep.filling = storage.upkeep.filling or {}
  storage.upkeep.feeds_seen = storage.upkeep.feeds_seen or {}
  storage.upkeep.chests = storage.upkeep.chests or {}
  -- (the parts' records set up with it, before any status read)
  for _, part in ipairs(PARTS) do
    part[2].init()
  end
  Regs.init()
end

-- A burner's upkeep need -- its own slot filled (upkeep_need.burner_need); `filling`:
-- a fill that brought less than full goes on past the low mark.
function M.burner_need(e, filling)
  return N.burner_need(e, M.TARGET_S, M.FUEL, filling)
end

-- Whether a task of the controller's stands at an ensure_item step for the fuel itself
-- (a build's coal): the ledger counts that step as a SUPPLY, never a
-- need, so coal_wanted_elsewhere misses it -- yet she is short of coal, and the upkeep would
-- put the coal she just fetched for it into a fuel chest.
-- A SOFT block: a need that is not urgent (more than URGENT_FUEL_S of fuel left) gets no
-- coal from her meanwhile; an urgent one (a boiler about to die) still does
-- (URGENT_FUEL_S: commands/upkeep_need.lua).
local function coal_awaited_by_step(cid)
  for _, t in task_book.open_of(cid) do
    if t.kind ~= "upkeep" then
      local step = t.steps and t.steps[t.cursor]
      if step and step.type == "ensure_item" and step.item == M.FUEL then
        return true
      end
    end
  end
  return false
end

-- (the log books: commands/upkeep_logs.lua -- the feed's, the stock's and the fetch's
-- books pruned too: their LOG_BOOKS -- review: they were never pruned)
local log_once = Logs.log_once
local LOG_BOOKS = {
  underfed = UNDERFED_LOG_TICKS,
  short = SHORT_LOG_TICKS,
  blocked = SHORT_LOG_TICKS,
  noroom = SHORT_LOG_TICKS,
}
local function add_log_books(part)
  for name, every in pairs(part.LOG_BOOKS or {}) do
    LOG_BOOKS[name] = every
  end
end
add_log_books(Fetch)
add_log_books(ScoutSurplus)
for _, part in ipairs(PARTS) do
  add_log_books(part[2])
end

-- Whether task `t` failed because she could not get to its burner: never within its reach, or a fight or a
-- danger refused its step.
local function unreachable(t)
  return step_cause.is_unreached(t.cause) or step_cause.fight_held(t.cause)
end

-- A task that failed because she could not reach its burner: the burner held off
-- (upkeep_part.hold_off), and the hold logged.
local function hold_off(cid, off, key, t)
  -- (where she stands now: a walk that timed out is diagnosed from it -- the
  -- slow-line smoke's 28 timeouts at two furnaces could not be replayed)
  local c = u.get_companion(cid)
  local e = c and c.entity and c.entity.valid and c.entity or nil
  local ticks = Part.hold_off(off, key, t.cause, e)
  local at = e and string.format("; she is at %.1f,%.1f", e.position.x, e.position.y) or ""
  log(
    "[ai-companion] upkeep: the task at "
      .. key
      .. " failed ("
      .. tostring(t.error)
      .. ") -- held off "
      .. ticks
      .. " ticks"
      .. at
  )
end

-- Whether companion `cid` serves the base's upkeep now: hers is on, or she stands in for it
-- (upkeep_stand_in).
local function serving(cid)
  return storage.upkeep.enabled[cid] or StandIn.on(cid)
end

-- Forget the ended tasks: their keys freed, removed from the pool (nothing polls them); one
-- that failed because she could not reach its burner, or a fight refused its step (a camp or a
-- nest bars it), holds that burner off (hold_off) so the next scan does not send her straight back to
-- it; any other failure -- her coal taken meanwhile, the slot filled by someone else -- holds
-- nothing off: the next scan judges it afresh.
local function prune(cid, mine)
  local serves = serving(cid)
  storage.upkeep.backoff = storage.upkeep.backoff or {}
  local off = Part.per(storage.upkeep.backoff, cid)
  local c = u.get_companion(cid)
  local si = c and c.entity and c.entity.valid and c.entity.surface.index
  Part.ended_all(mine, function(key, t)
    if si then
      DarkFuel.note_end(si, t)
    end
    if t.status == "failed" and unreachable(t) then
      hold_off(cid, off, key, t)
    elseif t.status == "done" then
      off[key] = nil -- served again: the back-off ends
      Hand.note(cid, key, t, serves) -- (what the base's hand feeds)
    end
  end)
end

-- One part of the scan run on its own: an error of one part (a read the game refuses) is
-- logged under "upkeep/<name>" and never stops the others -- the fuel, the feeds and the
-- put-away of her surplus each go on (P8, rule C). Returns the part's results, nil on an error.
local function guarded(name, fn, ...)
  local ok, first, second = u.guarded("upkeep/" .. name, fn, ...)
  if not ok then
    return nil
  end
  return first, second
end

-- The burners' tasks kept / created / cancelled from the needs the burner scan found
-- (commands/upkeep_scan_tasks.lua).
local function burner_tasks(cid, c, needs, fill, acting)
  local mine = storage.upkeep.tasks[cid]
  -- the coal her other tasks' required steps still miss comes first: no upkeep task with
  -- coal for a burner with fuel left meanwhile, its open top-ups yield to it (logged once;
  -- review: wood takes it no coal) -- task_pool_claims.short_of, P25
  local claimed, claimers = Claims.short_of(cid, M.FUEL)
  if claimed > 0 and #needs > 0 then
    log_once(
      "blocked",
      cid,
      "coal",
      SHORT_LOG_TICKS,
      "upkeep: another task waits for "
        .. claimed
        .. " coal -- no coal for a burner with fuel left meanwhile"
    )
  end
  ScanTasks.run(M, {
    cid = cid,
    c = c,
    needs = needs,
    fill = fill,
    mine = mine,
    acting = acting,
    claimed = claimed,
    claimers = claimers,
    awaited = coal_awaited_by_step(cid),
  })
end

-- Whether a task id is the one her active step acts on (fixed at the call).
local function acting_of(cid)
  local active = storage.active_step and storage.active_step[cid]
  return function(task_id)
    return active and active.task_id == task_id
  end
end

-- One companion's scan: the needs ranked, tasks kept / created / cancelled
-- (commands/upkeep_scan_burners.lua finds the needs); a burner scan that failed leaves the
-- burners' tasks as they stand this pass -- its empty needs would cancel every open one.
local function scan(cid, c)
  prune(cid, Part.per(storage.upkeep.tasks, cid))
  Logs.prune(cid, LOG_BOOKS)
  local off = storage.upkeep.backoff[cid]
  local acting = acting_of(cid)
  local needs, fill = guarded("burners", ScanBurners.collect, M, cid, c, off)
  if needs then
    guarded("tasks", burner_tasks, cid, c, needs, fill or {}, acting)
  end
  for _, part in ipairs(PARTS) do
    guarded(part[1], part[2].scan, cid, c, acting, log_once)
  end
end

-- What an arms-only upkeep keeps besides a scout's put-away (scan_arms), by the parts' names.
local ARMS_ONLY_PARTS = { carry = true, lab_fill = true }

-- The tasks of the part `name` stopped for every companion whose upkeep is off -- her arms'
-- top-ups and her packs' fill kept while her upkeep keeps only her arms (set_arms_only).
local function stop_part(name, part)
  local book = storage.upkeep[name]
  for cid in pairs((book and book.tasks) or {}) do
    local kept = ARMS_ONLY_PARTS[name] and storage.upkeep.arms_only[cid]
    if not serving(cid) and not kept and part.has_tasks(cid) then
      part.stop(cid, acting_of(cid))
    end
  end
end

-- Whether `cid` is a scout her upkeep keeps only the arms of: her yield is put away by
-- scout_surplus.lua; a stand-in's by the surplus part.
local function scouts(cid)
  local c = storage.upkeep.arms_only[cid] and not StandIn.on(cid) and u.get_companion(cid)
  return c and c.role == "scout" or false
end

-- The records of the companions whose upkeep is off cleared: the ended tasks forgotten,
-- the parts' tasks and the fetch stopped (those being acted on kept).
local function stop_disabled()
  -- switched off while one of its tasks was being acted on: that task's record is
  -- cleared once it ended (review: it stayed until upkeep came on again)
  for cid, mine in pairs(storage.upkeep.tasks) do
    if not serving(cid) and next(mine) then
      prune(cid, mine)
    end
  end
  -- (the parts' records likewise)
  for _, part in ipairs(PARTS) do
    stop_part(part[1], part[2])
  end
  ScoutSurplus.stop_others(scouts, acting_of)
  for cid, b in pairs(storage.upkeep.fetch or {}) do
    if not serving(cid) and b.task_id then
      Fetch.cancel(cid, acting_of(cid))
    end
  end
end

-- The back-off books of the burners and of every part, tidied before a scan at the surface `si`
-- (upkeep_part.tidy_holds): the holds of a danger that is gone end.
local function tidy_holds(si)
  Part.tidy_holds(storage.upkeep.backoff, si, hold_refusal.refusal_stands)
  local function tidy(name)
    local record = storage.upkeep[name]
    Part.tidy_holds(record and record.backoff or {}, si, hold_refusal.refusal_stands)
  end
  for _, part in ipairs(PARTS) do
    tidy(part[1])
  end
  tidy("scout_surplus")
end

-- A companion's scan (`run`: the whole one, or her arms' alone), when SCAN_TICKS passed since
-- her last one; false when she is gone (no valid body).
local function scan_due(cid, now, run)
  local c = u.get_companion(cid)
  if not (c and c.entity and c.entity.valid) then
    return false
  end
  local last = storage.upkeep.last_scan[cid] or -M.SCAN_TICKS
  if now - last >= M.SCAN_TICKS then
    storage.upkeep.last_scan[cid] = now
    guarded("holds", tidy_holds, c.entity.surface.index)
    run(cid, c)
  end
  return true
end

-- The scan of a companion whose upkeep keeps only her arms (set_arms_only): the carry part's
-- urgent arms alone, the packs she made brought into a lab -- they count as had, so nobody makes
-- them again -- but not during a look an attack waits for, and what a scout gathered on her way put away.
local function scan_arms(cid, c)
  if scout_builds.undisturbed(cid) then
    LabFill.stop(cid, acting_of(cid))
  else
    guarded("lab_fill", LabFill.scan, cid, c, acting_of(cid), log_once)
  end
  guarded("carry", Carry.scan, cid, c, acting_of(cid), log_once, true)
  if scouts(cid) then
    guarded("scout_surplus", ScoutSurplus.scan, cid, c, log_once)
  end
end

-- Her upkeep's tasks stopped (those being acted on kept) and its books dropped: her upkeep
-- switched off (set_enabled), or her stand-in ended (upkeep_stand_in).
local function switch_off(cid)
  -- (its books are not left to grow while it is off -- review)
  if storage.upkeep.down then
    storage.upkeep.down[cid] = nil
  end
  -- (the burner cursor's kept needs, judged afresh when it is on again)
  if storage.upkeep.cursor then
    storage.upkeep.cursor[cid] = nil
  end
  Logs.prune(cid, LOG_BOOKS)
  local acting = acting_of(cid)
  Fetch.cancel(cid, acting)
  for _, part in ipairs(PARTS) do
    part[2].stop(cid, acting)
  end
  Part.stop(storage.upkeep.tasks[cid] or {}, acting)
end

-- The scan of a companion whose upkeep keeps only her arms: the whole one while she stands in for
-- the companions with upkeep on (upkeep_stand_in), else her arms' alone -- her stand-in's tasks
-- stopped once it ends.
local function scan_kept(cid, c)
  if StandIn.due(cid) then
    scan(cid, c)
    return
  end
  if StandIn.ended(cid) then
    switch_off(cid)
  end
  scan_arms(cid, c)
end

-- The tick handler (control.lua's on_nth_tick(5), after the task pool's own tick so
-- its reservations come first): each enabled companion's scan every SCAN_TICKS.
-- Reads game.tick itself (guard_tick calls it with no argument).
function M.tick()
  if not storage.upkeep then
    return
  end
  local now = game.tick
  stop_disabled()
  for cid, on in pairs(storage.upkeep.enabled) do
    if on then
      scan_due(cid, now, scan)
    end
  end
  -- (an arms-only companion gone: a new one under the id starts without)
  local arms_only = storage.upkeep.arms_only
  for cid in pairs(arms_only) do
    if not scan_due(cid, now, scan_kept) then
      Books.forget(cid)
    end
  end
end

-- Switch a companion's upkeep on or off (off cancels its open upkeep tasks not being
-- acted on and forgets the ended ones).
function M.set_enabled(cid, on)
  M.init()
  storage.upkeep.enabled[cid] = on or nil
  storage.upkeep.arms_only[cid] = nil
  if not on then
    switch_off(cid)
  end
end

-- Why: P28 -- every companion carries her gun, ammo and armour before the first nest, the scout
-- too, whose upkeep is off (she fuels and feeds nothing of the base). What: her upkeep switched
-- off (set_enabled) but for her arms -- the carry part's urgent ARMS top-ups (upkeep_carry.scan
-- with arms_only), scanned as an enabled companion's --, the fill of the labs with the packs she
-- holds (upkeep_lab_fill) and a scout's put-away of what she gathers (scout_surplus); switching
-- it on or off ends that.
function M.set_arms_only(cid)
  M.set_enabled(cid, false)
  storage.upkeep.arms_only[cid] = true
end

-- (its state for a reply: commands/upkeep_status.lua)
return M

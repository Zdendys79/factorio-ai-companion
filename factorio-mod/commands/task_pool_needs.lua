-- The task pool's needs (task_pool.lua tick): every active task's outstanding needs
-- reserved from her inventory once it changed (or a reservation was released anywhere),
-- and a task whose needs stay unmet too long failed.
local u = require("commands.init")
local R = require("commands.reservations")
local ArmsKept = require("commands.arms_kept")
local ledger = require("commands.task_pool_ledger")
local targeting = require("commands.task_pool_targeting")
local priority = require("commands.priority")

local M = {}

local task_ready = targeting.task_ready

-- Re-check every active task's outstanding `needs` against CURRENT inventory
-- (2026-07-07, live-caught in scripts/test_task_pool.py: a task submitted before
-- its coal arrived stayed stuck on cursor 1 forever -- `needs` was computed ONCE
-- at submit_task time and nothing ever refreshed it afterward, even though the
-- whole point of submitting ahead of having materials is that something else
-- -- gather_queues, another task's own by-product, a later delivery -- can supply
-- them in the meantime). Iterates tasks by rank, then task_id (oldest first), so a
-- higher-ranked task, then an older one, claims newly-available stock first,
-- consistent with the pool's own priority and task_id tiebreak elsewhere.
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
M.UNMET_GIVEUP_TICKS = TASK_NEEDS_UNMET_GIVEUP_TICKS -- (the bound of a claim on her upkeep too)

local rank_of = priority.task_rank

-- The active tasks with outstanding needs, the highest rank first, the older on a tie (what she
-- holds goes to the task that ranks first: when plates are short, a defence's parts first).
local function needy_tasks()
  local ids = {}
  for task_id, t in pairs(storage.tasks) do
    if t.status == "active" and next(t.needs) ~= nil then
      ids[#ids + 1] = task_id
    end
  end
  table.sort(ids, function(a, b)
    local ra, rb = rank_of(storage.tasks[a]), rank_of(storage.tasks[b])
    if ra ~= rb then
      return ra > rb
    end
    return a < b
  end)
  return ids
end

-- A task unready TASK_NEEDS_UNMET_GIVEUP_TICKS fails with what it still misses.
local function fail_if_stalled(task_id, t)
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

-- The tasks of `ids` still active.
local function still_active(ids)
  local ids2 = {}
  for _, task_id in ipairs(ids) do
    local t = storage.tasks[task_id]
    if t.status == "active" then
      ids2[#ids2 + 1] = task_id
    end
  end
  return ids2
end

-- The task's needs reserved from what her inventory holds free.
local function reserve(t, c, inv)
  for item, deficit in pairs(t.needs) do
    local have = inv.get_item_count(item)
    local already_reserved = R.get(t.cid, item)
    -- (her own arms are no task's: arms_kept.givable)
    local available = ArmsKept.givable(c, item, math.max(0, have - already_reserved), t.steps)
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

-- (per companion, decided once per call: the cache updated on her first task left
-- every later task of hers unrefreshed after an inventory change -- independent
-- review: a feed task's insert never got the ore its ensure_item had mined)
local function reserve_all(ids, epoch_changed)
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
        reserve(t, c, inv)
      end
    end
  end
end

function M.refresh()
  local ids = needy_tasks()
  if #ids == 0 then
    return
  end
  for _, task_id in ipairs(ids) do
    fail_if_stalled(task_id, storage.tasks[task_id])
  end
  -- Re-fetch: any task failed just above must be excluded from the reservation
  -- work below (release_reservations already cleared its t.reserved/t.needs,
  -- but it may still be in `ids` from the snapshot taken above).
  ids = still_active(ids)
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
  reserve_all(ids, epoch_changed)
end

return M

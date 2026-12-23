-- The task pool's needs (task_pool.lua tick): every active task's outstanding needs
-- reserved from her inventory once it changed (or a reservation was released anywhere),
-- and an upkeep task whose needs stay unmet too long failed.
local u = require("commands.init")
local task_book = require("commands.task_book")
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
--
-- UNMET_GIVEUP_TICKS: how long an upkeep task may stay unready before it fails (her upkeep judges
-- its need afresh at the next scan), and the bound of a claim on her upkeep (task_pool_claims). A
-- task Python submitted never ends for its age (factorio-ai P2): it keeps its place, its status
-- says what it lacks and since when (needs, ctx.unready_since), and Python ends it (its
-- build_queue_cancel.cancel_stale, or the caller that waits on it).
M.UNMET_GIVEUP_TICKS = 6000 -- 100 game-seconds @ 60 ticks/s

local rank_of = priority.task_rank

-- The active tasks with outstanding needs, the highest rank first, the older on a tie (what she
-- holds goes to the task that ranks first: when plates are short, a defence's parts first).
local function needy_tasks()
  local ids = {}
  for task_id, t in task_book.open_of() do
    if next(t.needs) ~= nil then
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

-- Since when the task's current step lacks its items, kept in its ctx (nil: it can go on) -- a task
-- whose own ensure_item step is getting what a later step needs is working on it. Its status shows
-- it to its submitter: cancelled so, the task waited, its spot is not to blame (build_blame.waited).
local function note_unready(t)
  t.ctx = t.ctx or {}
  if task_ready(t) then
    t.ctx.unready_since = nil
  else
    t.ctx.unready_since = t.ctx.unready_since or game.tick
  end
end

-- An upkeep task unready UNMET_GIVEUP_TICKS fails with what it still misses.
local function fail_if_stalled(task_id, t)
  note_unready(t)
  local since = t.ctx.unready_since
  if t.kind ~= priority.UPKEEP_KIND or not since or game.tick - since < M.UNMET_GIVEUP_TICKS then
    return
  end
  local missing = {}
  for item, deficit in pairs(t.needs) do
    missing[#missing + 1] = item .. "x" .. deficit
  end
  ledger.fail_task(
    task_id,
    "needs never satisfied within " .. M.UNMET_GIVEUP_TICKS .. " ticks: " .. table.concat(missing, ",")
  )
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
local function reserve(t, c)
  local reserved, still_needed = ledger.reserve_needs(t.cid, c, t.needs, t.steps)
  for item, count in pairs(reserved) do
    t.reserved[item] = (t.reserved[item] or 0) + count
  end
  t.needs = still_needed
  note_unready(t) -- (one with nothing left to reserve is not looked at again)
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
        reserve(t, c)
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

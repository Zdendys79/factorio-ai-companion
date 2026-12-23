-- What an ensure_item step gathers itself -- the trees it fells, the ore, stone or coal it mines,
-- the pieces it crafts (a gear crafted for a pack's craft) -- is that step's task's until its steps
-- have used it (factorio-ai P8: she takes for the whole build, not for a part of it).
--
-- Why: the pool reserves for a task only what its steps place, insert or fuel
-- (task_pool_ledger), so what a step gathered lay free in her inventory: every needy task
-- reserved it as it came (task_pool_needs.refresh, run when her inventory changed), and the
-- upkeep's put-away and wood-chest top-up counted it as hers to give.
-- What: while a gather, a craft or a chop runs, every rise of its item is booked -- each tick,
-- before the refresh and the upkeep read her inventory (task_pool.tick) -- in her inventory's
-- reserve (commands/reservations.lua, the one every reader subtracts: the refresh, the put-away, the
-- top-up, the claims, the turret groups' reach) on the task (t.gathered), counted as the task's
-- own by its ensure step (own). When the step ends (done: task_pool_ensure_step; an optional one
-- failed: task_pool_ledger.step_failed) it is handed to what the task's steps ahead still need of
-- it, the rest given back; a step a fight only holds keeps it (its bound: the step's own); when
-- the task ends (release_reservations) all of it is given back.
local R = require("commands.reservations")

local M = {}

-- Helper `cid`'s inventory, nil while her character is gone (a read only: her death is recorded
-- by init.get_companion, not by a booking; and so this module loads without commands.init).
local function inventory_of(cid)
  local c = (storage.companions or {})[cid]
  local e = c and c.entity
  return e and e.valid and e.get_main_inventory() or nil
end

-- The rise of the action's item since it was last seen booked as task `t`'s own.
local function book(t, active, inv)
  local count = inv.get_item_count(active.gather_item)
  local rise = count - active.gather_seen
  active.gather_seen = count
  -- (a task ended -- its active step not yet dropped -- books nothing: its release is past)
  if rise <= 0 or t.status ~= "active" then
    return
  end
  t.gathered = t.gathered or {}
  t.gathered[active.gather_item] = (t.gathered[active.gather_item] or 0) + rise
  R.add(t.cid, active.gather_item, rise)
end

-- A gather, a craft or a chop of `item` begins on the active step `active`: its rises are booked
-- from now on.
function M.start(active, item, inv)
  active.gather_item, active.gather_seen = item, inv.get_item_count(item)
end

-- The action ended: its last rise booked, its booking stopped.
function M.finish(active, t, inv)
  if active.gather_item and t then
    book(t, active, inv)
  end
  active.gather_item, active.gather_seen = nil, nil
end

-- Every running gather's, craft's and chop's rise booked (task_pool.tick, before the refresh).
function M.sweep()
  for cid, active in pairs(storage.active_step or {}) do
    local t = active.gather_item and storage.tasks[active.task_id]
    local inv = t and inventory_of(cid)
    if inv then
      book(t, active, inv)
    end
  end
end

-- What task `t`'s step gathered of `item` and holds booked.
function M.own(t, item)
  return (t.gathered or {})[item] or 0
end

-- The booking of `item` (`n`) handed to what task `t`'s steps ahead still need of it (as much as
-- she still holds), the rest given back; true when some was given back.
local function hand_one(t, item, n, inv)
  local need = (t.needs or {})[item] or 0
  local keep = math.min(n, need, inv and inv.get_item_count(item) or 0)
  if keep > 0 then
    t.reserved[item] = (t.reserved[item] or 0) + keep
    t.needs[item] = need > keep and need - keep or nil
  end
  R.add(t.cid, item, keep - n)
  return keep < n
end

-- The step ended: what it gathered handed to the task's steps ahead, the rest given back (the
-- reservation epoch moved on: the needy tasks look again, task_pool_needs.refresh).
function M.hand_over(t)
  local inv = t.gathered and inventory_of(t.cid)
  local freed = false
  for item, n in pairs(t.gathered or {}) do
    freed = hand_one(t, item, n, inv) or freed
  end
  t.gathered = nil
  if freed then
    storage.reservation_epoch = (storage.reservation_epoch or 0) + 1
  end
end

-- The task ended: every booking of it given back (its caller moves the epoch on).
function M.release(t)
  for item, n in pairs(t.gathered or {}) do
    R.add(t.cid, item, -n)
  end
  t.gathered = nil
end

return M

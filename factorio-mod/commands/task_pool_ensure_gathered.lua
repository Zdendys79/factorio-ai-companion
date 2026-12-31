-- What an ensure_item step gets itself -- the trees it fells, the ore, stone or coal it mines, the
-- pieces it crafts (a gear crafted for a pack's craft), what it fetches from the stores (the plates of
-- that gear) -- is that step's task's until its steps have used it (factorio-ai P8: she takes for the
-- whole build, not for a part of it).
--
-- Why: the pool reserves for a task only what its steps place, insert or fuel
-- (task_pool_ledger), so what a step gathered lay free in her inventory: every needy task
-- reserved it as it came (task_pool_needs.refresh, run when her inventory changed), and the
-- upkeep's put-away and wood-chest top-up counted it as hers to give.
-- What: while a gather, a craft or a chop runs, every rise of its item is booked -- each tick,
-- before the refresh and the upkeep read her inventory (task_pool.tick) --, and every take of a fetch
-- as it is made (add: task_pool_fetch), in her inventory's
-- reserve (commands/reservations.lua, the one every reader subtracts: the refresh, the put-away, the
-- top-up, the claims, the turret groups' reach) on the task (t.gathered), counted as the task's
-- own by its ensure step (own); what a craft of the step uses up leaves the booking with it (spend:
-- task_pool_ensure_item). When the step ends (done: task_pool_ensure_step; an optional one
-- failed: task_pool_ledger.step_failed) it is handed to what the task's steps ahead still need of
-- it, the rest given back -- kept booked where the next step gathers on (`goes_on`: the raw items of
-- all the parts of a build are got at once, task_pool_ensure_ahead); a step a fight only holds keeps it
-- (its bound: the step's own); when the task ends (release_reservations) all of it is given back.
local R = require("commands.reservations")

local M = {}

-- Helper `cid`'s inventory, nil while her character is gone (a read only: her death is recorded
-- by init.get_companion, not by a booking; and so this module loads without commands.init).
local function inventory_of(cid)
  local c = (storage.companions or {})[cid]
  local e = c and c.entity
  return e and e.valid and e.get_main_inventory() or nil
end

-- `n` of `item` that came into her inventory for task `t`'s step booked as the task's own.
function M.add(t, item, n)
  -- (a task ended -- its active step not yet dropped -- books nothing: its release is past)
  if n <= 0 or t.status ~= "active" then
    return
  end
  t.gathered = t.gathered or {}
  t.gathered[item] = (t.gathered[item] or 0) + n
  R.add(t.cid, item, n)
end

-- The ingredients of `crafts` crafts the step of task `t` queued: they left her inventory, so what of
-- them the step had got itself is booked no more (else it would hold back as many that come later).
function M.spend(t, ingredients, crafts)
  for _, ingredient in ipairs(ingredients) do
    M.give_back(t, ingredient.name, ingredient.amount * crafts)
  end
end

-- The rise of the action's item since it was last seen booked as task `t`'s own.
local function book(t, active, inv)
  local count = inv.get_item_count(active.gather_item)
  local rise = count - active.gather_seen
  active.gather_seen = count
  M.add(t, active.gather_item, rise)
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

-- What task `t`'s step got of `item` itself and holds booked.
function M.own(t, item)
  return (t.gathered or {})[item] or 0
end

-- The end of a stock's top-up of `item` by task `t` that no place and no craft gives more of now (`why`,
-- `cause`). Why: it takes what there is; one that brought a part of its count has done its work and is no
-- failure, neither an error nor in the end a fault of the play. What: "satisfied" once the step got any,
-- noted on the task as ended short when it is the item asked for, no ingredient of it (t.stock_short:
-- upkeep_carry waits before it asks again), else the failure.
-- @return string|nil kind, string|nil err, table|nil cause
function M.top_up_over(t, item, why, cause)
  if M.own(t, item) > 0 then
    t.stock_short = t.stock_short or #t.ctx.ensure_stack == 1 or nil
    return "satisfied"
  end
  return nil, why, cause
end

-- Whether task `t`'s step holds anything it got itself.
function M.holds_any(t)
  for _, n in pairs(t.gathered or {}) do
    if n > 0 then
      return true
    end
  end
  return false
end

-- What task `t` still lacks, item -> count: its needs less what its step has got of them already --
-- the open need for the reservation, the put-aways and the submitter (t.needs itself counts the
-- booked part until the hand-over).
function M.open_needs(t)
  local open = {}
  for item, count in pairs(t.needs or {}) do
    local left = count - M.own(t, item)
    if left > 0 then
      open[item] = left
    end
  end
  return open
end

-- Up to `n` of what task `t`'s step got of `item` given back to her free stock (its need of it is
-- open again by that much; its caller moves the epoch on). Returns how many.
function M.give_back(t, item, n)
  local back = math.min(M.own(t, item), math.max(0, n))
  if back > 0 then
    t.gathered[item] = t.gathered[item] - back
    R.add(t.cid, item, -back)
  end
  return back
end

-- The booking of `item` (`n`) handed to what task `t`'s steps ahead still need of it (as much as
-- she still holds), of the rest that much more given back as `goes_on` does not keep booked. Returns what
-- stays booked and whether some was given back.
local function hand_one(t, item, n, inv, goes_on)
  local holds = inv and inv.get_item_count(item) or 0
  local need = (t.needs or {})[item] or 0
  local keep = math.min(n, need, holds)
  if keep > 0 then
    t.reserved[item] = (t.reserved[item] or 0) + keep
    t.needs[item] = need > keep and need - keep or nil
  end
  local booked = goes_on and math.min(n, holds) - keep or 0
  R.add(t.cid, item, keep + booked - n)
  return booked, keep + booked < n
end

-- The step ended: what it gathered handed to the task's steps ahead, the rest given back (the
-- reservation epoch moved on: the needy tasks look again, task_pool_needs.refresh), or left booked for the
-- gathers that follow (`goes_on`).
function M.hand_over(t, goes_on)
  local inv = t.gathered and inventory_of(t.cid)
  local freed, booked = false, {}
  for item, n in pairs(t.gathered or {}) do
    local left, back = hand_one(t, item, n, inv, goes_on)
    booked[item] = left > 0 and left or nil
    freed = back or freed
  end
  t.gathered = next(booked) and booked or nil
  if freed then
    R.look_again()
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

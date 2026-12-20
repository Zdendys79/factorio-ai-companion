-- Her open put-away tasks kept to what may go now (factorio-ai docs/stores_and_buffers.md,
-- "Holds"): Python's hold of what the queue's builds committed and what a live stock fetch needs
-- (controller_hold.lua, /fac_upkeep_hold) may come after a deposit was planned -- an insert
-- planned on the old count would put away what a build needs. Every scan each open surplus,
-- room or emergency deposit -- one she is walking to or acting on too -- is checked against
-- what may go of its item now by its kind's current keep (never by a count this scan did not
-- judge): its insert capped at it, the reservation it no longer needs released, the task
-- cancelled when nothing remains; one still wanted gets its priority kept up to date, one no
-- longer wanted and not acted on is cancelled.
--   refresh(k, acting, building, deposit, aged) -- `k`: the scan's record (mine, into);
--     `acting(task_id)`; `building`: a build of hers is ready; `deposit(item, t)`: whether the
--     deposit is still wanted, what of its item may go now and why none may
--     (upkeep_surplus.deposit_of);
--     `aged(item, t)`: the task's priority kept up to date
--   cap(task_id, t, item, allowed, why) -- whether the task stays open (its insert capped;
--     `why`: what holds the item back, the cancel's reason)
local R = require("commands.reservations")
local ledger = require("commands.task_pool_ledger")

local M = {}

-- The insert step of `item` still ahead in task `t` (at or after its cursor), or nil.
local function insert_ahead(t, item)
  for i = t.cursor or 1, #(t.steps or {}) do
    local step = t.steps[i]
    if step.type == "insert" and step.item == item then
      return step
    end
  end
  return nil
end

-- What the task's own reservation of `item` holds above `allowed` given back (the ledger's
-- reservations and the task's own), its need of it set to what `allowed` still lacks.
local function release_above(t, item, allowed)
  t.reserved = t.reserved or {}
  local own = math.max(0, (t.reserved[item] or 0) - ((t.consumed or {})[item] or 0))
  if own > allowed then
    R.add(t.cid, item, allowed - own)
    t.reserved[item] = (t.reserved[item] or 0) - (own - allowed)
    storage.reservation_epoch = (storage.reservation_epoch or 0) + 1 -- (the others look again)
    own = allowed
  end
  t.needs = t.needs or {}
  t.needs[item] = allowed > own and allowed - own or nil
end

function M.cap(task_id, t, item, allowed, why)
  local step = insert_ahead(t, item)
  if not step then
    return true -- (its insert done: the task ends by itself)
  end
  if allowed <= 0 then
    local reason = string.format("upkeep surplus: nothing of %s may go now (%s)", item, why)
    ledger.cancel_task(task_id, reason)
    return false
  end
  if (step.count or 0) <= allowed then
    return true
  end
  log(
    string.format(
      "[ai-companion] upkeep surplus: the deposit of %s (task %d) capped from %d to %d -- "
        .. "the rest is held now",
      item,
      task_id,
      step.count,
      allowed
    )
  )
  step.count = allowed
  release_above(t, item, allowed)
  return true
end

-- The records of the put-away of `item` dropped (its task ended or cancelled).
local function forget(k, item, task_id)
  storage.tasks[task_id] = nil
  k.mine[item] = nil
  k.into[item] = nil
end

function M.refresh(k, acting, building, deposit, aged)
  for item, task_id in pairs(k.mine) do
    local t = storage.tasks[task_id]
    local wanted, allowed, why = false, 0, nil
    if t then
      wanted, allowed, why = deposit(item, t)
    end
    if t and t.status == "active" and not M.cap(task_id, t, item, allowed, why) then
      forget(k, item, task_id)
    elseif wanted then
      aged(item, t)
    elseif not acting(task_id) then
      local gone = building and "a build is ready" or "no longer needed"
      ledger.cancel_task(task_id, "upkeep surplus: " .. gone)
      forget(k, item, task_id)
    end
  end
end

return M

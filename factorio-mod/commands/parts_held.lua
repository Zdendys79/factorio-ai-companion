-- Whether a helper holds the parts of a step list (P25, P2): what lies free in her inventory for a new task,
-- as its reservation would take it (free_stock.reservable). Read-only.
-- Why: a build taken back from her for another leaves what she gathered for it with her. Given to a helper
-- who holds none of it, the whole gather starts anew, longer than the build it waits for.
local Free = require("commands.free_stock")
local ledger = require("commands.task_pool_ledger")

local M = {}

M.MOST = 0.5 -- the share of the parts from which a gather is no longer the task's main work

-- What `steps` (nil: none) take out of a helper's inventory, item -> count.
function M.needs_of(steps)
  return steps and ledger.derive_needs(steps) or {}
end

-- Whether companion `cid` (record `c`) holds most of `needs` (needs_of) for the task to come: every kind of
-- part weighs alike, so a stack of belts does not stand for the machines. False with no needs: there is
-- nothing to hold. `asks` (nil: not known): what decides the task's right to her stock, as its submit books
-- it (task_pool_ledger.submit_task) -- its rank `priority`, what it `makes`, its `stock_owners`.
function M.holds_most(cid, c, needs, asks)
  local kinds, held = 0, 0
  asks = asks or {}
  local task = {
    cid = cid,
    kind = "build",
    priority = asks.priority,
    makes = asks.makes,
    stock_owners = asks.stock_owners,
  }
  for item, count in pairs(needs) do
    kinds = kinds + 1
    held = held + math.min(Free.reservable(task, c, item), count) / count
  end
  return kinds > 0 and held / kinds >= M.MOST
end

return M

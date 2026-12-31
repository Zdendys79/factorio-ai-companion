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

-- Whether `steps` (nil: none) get an item, so that they wait behind the crafts in a helper's queue: the
-- packs for the labs are such a task, though it takes nothing out of her inventory (needs_of).
function M.gathers(steps)
  for _, step in ipairs(steps or {}) do
    if step.type == "ensure_item" then
      return true
    end
  end
  return false
end

-- What gather_reach.lua answers of the packs for the labs, made known by it (it reads the stores, which stand
-- above this module): whether a helper reaches what a useful part of them is made of, and how many she can
-- make.
local reach = {
  reaches = function()
    return true
  end,
  makeable = function(_, _, most)
    return most
  end,
}

function M.know_reach(answers)
  reach = answers
end

function M.reaches(cid, c, steps, priority)
  return reach.reaches(cid, c, steps, priority)
end

function M.makeable(c, step, most, task)
  return reach.makeable(c, step, most, task)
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

-- What of an item counts as held for an ensure_item step (task_pool_ensure_item.lua,
-- task_pool_ensure_step.lua).
--
-- Why: whether a step lacks its item and how many of it a failed step names must be one count: a count
-- of her whole inventory told "0 short" where she carries enough and another task has its hand on it.
-- What: counter(c, inv, t, need) -- the function held(item) for the need `need` at the top of task
-- `t`'s stack: what of hers the task may take (free_stock.takeable: less what OTHER tasks have reserved,
-- what another build's fetched stock holds -- a build ranked at or above this task's: a lower one's
-- yields; the task's own build's stock, t.stock_owners, left out: a build short of its stock keeps what it
-- gathered for its next try, factorio-ai build_stock_ops -- and what the short tasks ranked above it
-- claim);
-- short(c, t) -- what the need on top of the task's stack lacks by that count, as a cause
-- (step_cause.lua), nil for no such need.
local ArmsKept = require("commands.arms_kept")
local Free = require("commands.free_stock")
local step_cause = require("commands.step_cause")

local M = {}

function M.counter(c, inv, t, need)
  return function(item)
    -- raw (the step's option -- the upkeep's getting material): the item counts as all
    -- she holds of it (review: reservations made while she mined moved the target, and
    -- she mined far more than asked)
    if need.raw and item == need.item then
      return inv.get_item_count(item)
    end
    local has = inv.get_item_count(item)
    if item == need.item and need.own then -- (her arms' own item: worn, wielded and loaded too)
      has = ArmsKept.for_step(c, item, need)
    end
    return Free.takeable(t, c, item, has)
  end
end

function M.short(c, t)
  local stack = t.ctx and t.ctx.ensure_stack
  local need = stack and stack[#stack]
  if not (need and need.item and need.count) then
    return nil
  end
  local held = M.counter(c, c.entity.get_main_inventory(), t, need)
  return step_cause.short(need.item, math.max(need.count - held(need.item), 0))
end

return M

-- What a step that loads a machine or a chest of ours has to give ("insert", "fill"), asked before she
-- walks there and again at the target.
--
-- Why: what a step ahead of it was to bring may not have come (the output it empties was empty by then, her
-- inventory full), a build may have taken it, a fight may have shot the magazines she fetched. She walked
-- the whole way and gave nothing (factorio-ai P4, P25).
-- What: to_give(c, t, step): how many of the step's item she may give now -- what she holds less what other
-- tasks reserved (free_stock.givable: a step may run without its own full reservation and must not take
-- another task's); of a step with `brought` no more than the task's own take brought -- or nil, the reason
-- and its cause (step_cause).
local Free = require("commands.free_stock")
local R = require("commands.reservations")
local step_cause = require("commands.step_cause")

local M = {}

-- Why nothing of the `raw` she holds of the step's item is to give, `others` of it reserved by other tasks.
local function none_to_give(step, raw, others, unbrought)
  if raw == 0 then
    return string.format("%s: no %s in inventory", step.type, step.item)
  elseif unbrought then
    return string.format("%s: no %s to give, the take before it brought none", step.type, step.item)
  end
  local text = "%s: no %s free in inventory (%d held, %d reserved by other tasks, the rest held for a build "
    .. "or her own arms)"
  return string.format(text, step.type, step.item, raw, others)
end

function M.to_give(c, t, step)
  local raw = c.entity.get_main_inventory().get_item_count(step.item)
  local have, others = Free.givable(t, c, step.item, raw)
  local brought = step.brought and R.own_unused(t, step.item) or nil
  have = math.min(have, brought or have)
  if raw > 0 and have > 0 then
    return have
  end
  return nil, none_to_give(step, raw, others, brought == 0), step_cause.short(step.item, step.count or 1)
end

return M

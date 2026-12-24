-- AI Companion -- which open tasks restart an item none of our makers makes any more (factorio-ai P25:
-- the first failing link first).
--
-- Why: while a plate or the coal has no maker, every other work of the base waits for its restart. The
-- order of her chores (priority.chore_below), the fuel upkeep (restart_fires, upkeep_scan_tasks), the
-- stand-in (upkeep_stand_in) and the charting (scout_spiral) must agree on which restart is open.
-- What: whether an item is dead is the controller's verdict alone (factorio-ai
-- build_queue_cancel.dead_items: no second reading here); it names the items a task restarts at the
-- submit ("restarts") and tells each change of it (/fac_task_restarts), kept in t.restarts.
--
--   keep(t, items) -> the dead items task `t` restarts, as its controller names them (none: nil)
--   items() -> the dead items the open tasks restart, each once
local task_book = require("commands.task_book")

local M = {}

function M.keep(t, items)
  t.restarts = #items > 0 and items or nil
end

function M.items()
  local out, seen = {}, {}
  for _, t in task_book.open_of() do
    for _, item in ipairs(t.restarts or {}) do
      if not seen[item] then
        seen[item] = true
        out[#out + 1] = item
      end
    end
  end
  return out
end

return M

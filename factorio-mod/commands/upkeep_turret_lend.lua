-- The magazines that tasks of a lower rank only keep, lent to the fill of a turret that stands empty
-- (factorio-ai docs/game_principles.md P13, P25; docs/combat.md 3.6).
--
-- Why: a clearing kit gathers its magazines for thousands of ticks, and what a task has got is reserved
-- against every other: a turret of the base stood empty beside a companion with a bag full of them.
-- What: lend(cid, magazine, lack, rank) -- up to `lack` of `magazine` that her open builds ranked below
-- `rank` hold given back to her free stock, the lowest rank first; each owes them again as its need
-- (task_pool_claims.lend: never a task past its gather of them, nor one she is at in any other step);
-- lendable(cid, magazine, rank) -- how many that can be.
local Claims = require("commands.task_pool_claims")
local priority = require("commands.priority")
local task_book = require("commands.task_book")

local M = {}

-- Her open tasks that rank below `rank`, the lowest first (an upkeep chore ranks on a scale of its own).
local function lenders(cid, rank)
  local out = {}
  for task_id, t in task_book.open_of(cid) do
    if t.kind ~= priority.UPKEEP_KIND and priority.task_rank(t) < rank then
      out[#out + 1] = { task_id = task_id, rank = priority.task_rank(t) }
    end
  end
  table.sort(out, function(a, b)
    return a.rank < b.rank or (a.rank == b.rank and a.task_id > b.task_id)
  end)
  return out
end

function M.lendable(cid, magazine, rank)
  return Claims.lendable(cid, magazine, lenders(cid, rank), true)
end

function M.lend(cid, magazine, lack, rank)
  local lent = lack > 0 and Claims.lend(cid, magazine, lack, lenders(cid, rank), true) or 0
  if lent > 0 then
    local text = "[ai-companion] upkeep turret: #%d's builds lend %d %s to an empty turret"
    log(string.format(text, cid, lent, magazine))
  end
  return lent
end

return M

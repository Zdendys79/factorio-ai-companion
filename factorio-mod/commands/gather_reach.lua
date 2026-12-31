-- How many of the packs for the labs a helper can make from what she reaches (P2, P23). Read-only.
-- Why: such a task names no part, and its plates may lie in one helper's bag alone, out of the other's
-- reach: given the task, that one waits for them in vain.
-- What:
-- - makeable(c, step, most, task) -- how many more of the item of `step`, at most `most`, the companion of
--   `task` (record `c`) can make of what lies free in her bag for it, or is its own, and in the places she
--   may take from (task_pool_fetch);
-- - reaches(cid, c, steps, priority) -- whether that is the step's `least` (the smallest batch worth its
--   trip, by the controller) for each step of a task of rank `priority` that names one; both made known
--   to the team's pick, its hand-over and the step (parts_held.know_reach).
local Claims = require("commands.task_pool_claims")
local Fetch = require("commands.task_pool_fetch")
local Free = require("commands.free_stock")
local parts_held = require("commands.parts_held")

local M = {}

function M.makeable(c, step, most, task)
  local reach = { [step.item] = 0 } -- (so many more: what she holds of it is none of them)
  local function free_of(item)
    reach[item] = reach[item]
      or Free.own_of(task, item) + Free.reservable(task, c, item) + Fetch.held_in_places(c, item)
    return reach[item]
  end
  for count = most, 1, -1 do
    local _, lacks = Claims.of_free({ { [step.item] = count } }, free_of)
    if next(lacks) == nil then
      return count
    end
  end
  return 0
end

function M.reaches(cid, c, steps, priority)
  local task = { cid = cid, kind = "build", priority = priority }
  for _, step in ipairs(steps or {}) do
    if step.least and M.makeable(c, step, step.least, task) < step.least then
      return false
    end
  end
  return true
end

parts_held.know_reach(M)

return M

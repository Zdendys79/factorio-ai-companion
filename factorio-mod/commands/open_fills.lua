-- Whether the fill of a machine is on its way: a step of an open task still to be done puts it in.
--
-- Why: a build's fills come after all its pieces, a restart's fuel after the gather of it, so the machine
-- stands empty before either. An upkeep that fills it meanwhile walks for nothing, and what it puts in may
-- keep the task's own out (a slot holding wood takes none of the plan's coal).
-- What:
-- - read(): the `insert` and `fuel` steps ahead of the open tasks a submitter gave the pool, whichever
--   companion has them (the upkeep's own tasks are told apart by the part that made them: upkeep_served);
--   a scan reads them once. A task that cannot go on is left out: its companion is called home or
--   stranded, or a wave holds its step -- nobody else would fill the machine for that long;
-- - comes(fills, e, is_wanted): whether one of them puts an item `is_wanted(item)` names into the entity
--   `e` (a step names the middle of its machine; a `fuel` step no name).
local priority = require("commands.priority")
local recall = require("commands.home_recall")
local task_book = require("commands.task_book")

local M = {}

local FILLS = { insert = true, fuel = true }

-- Whether task `t` can go on (module header).
local function goes_on(t)
  return not (recall.away(t.cid) or task_book.held(t) or task_book.passed_over(t))
end

-- The fills ahead of task `t` added to `fills`.
local function add_ahead(fills, t)
  for i = t.cursor, #t.steps do
    local step = t.steps[i]
    if FILLS[step.type] and step.x and step.y and step.item then
      fills[#fills + 1] = step
    end
  end
end

function M.read()
  local fills = {}
  for _, t in task_book.open_of() do
    if t.kind ~= priority.UPKEEP_KIND and goes_on(t) then
      add_ahead(fills, t)
    end
  end
  return fills
end

function M.comes(fills, e, is_wanted)
  local at = e.position
  for _, step in ipairs(fills) do
    if
      math.abs(step.x - at.x) < 1
      and math.abs(step.y - at.y) < 1
      and (step.entity == nil or step.entity == e.name)
      and is_wanted(step.item)
    then
      return true
    end
  end
  return false
end

return M

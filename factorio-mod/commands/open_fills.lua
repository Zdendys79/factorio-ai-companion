-- Whether the fill of a machine is on its way, or the machine is about to go: a step of an open task
-- still to be done puts it in, or picks the machine up.
--
-- Why: a build's fills come after all its pieces, a restart's fuel after the gather of it, so the machine
-- stands empty before either. An upkeep that fills it meanwhile walks for nothing, and what it puts in may
-- keep the task's own out (a slot holding wood takes none of the plan's coal). What it puts into a chest
-- a take-down waits to pick up fills that chest anew, and the take-down needs a new plan for it.
-- What:
-- - read(): the `insert` and `fuel` steps ahead of the open tasks a submitter gave the pool, whichever
--   companion has them (the upkeep's own tasks are told apart by the part that made them: upkeep_served);
--   a scan reads them once. A task that cannot go on is left out: its companion is called home or
--   stranded, or a wave holds its step -- nobody else would fill the machine for that long;
-- - comes(fills, e, is_wanted): whether one of them puts an item `is_wanted(item)` names into the entity
--   `e` (a step names the middle of its machine; a `fuel` step no name);
-- - removals(): the `remove` steps ahead of the open tasks a submitter gave the pool (a held one
--   still comes);
-- - goes(steps, e): whether one of them picks up `e`.
local priority = require("commands.priority")
local recall = require("commands.home_recall")
local task_book = require("commands.task_book")

local M = {}

local FILLS = { insert = true, fuel = true }

-- Whether task `t` can go on (module header).
local function goes_on(t)
  return not (recall.away(t.cid) or task_book.held(t) or task_book.passed_over(t))
end

-- The steps ahead of task `t` that `wanted` takes added to `found`.
local function add_ahead(found, t, wanted)
  for i = t.cursor, #t.steps do
    local step = t.steps[i]
    if step.x and step.y and wanted(step) then
      found[#found + 1] = step
    end
  end
end

local function is_fill(step)
  return FILLS[step.type] and step.item
end

local function is_removal(step)
  return step.type == "remove"
end

-- Whether `step` is done at the entity `e`.
local function at_entity(step, e)
  local at = e.position
  return math.abs(step.x - at.x) < 1
    and math.abs(step.y - at.y) < 1
    and (step.entity == nil or step.entity == e.name)
end

function M.read()
  local fills = {}
  for _, t in task_book.open_of() do
    if t.kind ~= priority.UPKEEP_KIND and goes_on(t) then
      add_ahead(fills, t, is_fill)
    end
  end
  return fills
end

function M.comes(fills, e, is_wanted)
  for _, step in ipairs(fills) do
    if at_entity(step, e) and is_wanted(step.item) then
      return true
    end
  end
  return false
end

function M.removals()
  local steps = {}
  for _, t in task_book.open_of() do
    if t.kind ~= priority.UPKEEP_KIND then
      add_ahead(steps, t, is_removal)
    end
  end
  return steps
end

function M.goes(steps, e)
  for _, step in ipairs(steps) do
    if at_entity(step, e) then
      return true
    end
  end
  return false
end

return M

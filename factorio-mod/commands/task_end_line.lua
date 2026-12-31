-- The line of an ended task in the game's log: how it ended, on which step and why, and which of its
-- optional steps failed (factorio-ai docs/run_timeline.md).
--
-- Why: a task whose optional steps failed ends "done", and a failed one is told by its submitter only
-- when that one looks; with no line of its own the pieces not placed, not filled or not taken down would
-- be known to nobody. One line at the one end of every task needs none in any part that submits them.
-- What: tell(task_id, t) -- the ended task `t` told as an error (commands/faults.lua): a failed one with
-- its step, its reason and the optional steps that failed before; a done one when an optional step failed
-- or a step left something undone (`t.step_notes`, task_pool_ledger.note_step). A cancelled task has its
-- reason in the journal. A failure that is no fault of the task is told as the usual event it is, by its
-- cause alone -- one line for all tasks it ends: a danger or a fight held the step (what stands there is the
-- clearing's; a hold past its bound is told as a fault), her arms' iron not there yet, a burner that burns
-- other fuel, the building her upkeep came to gone since, what her upkeep was to bring used up before she
-- set out (a fight shot it, a build took it, the take before it brought none: its next scan judges the need
-- anew), no chest with room for what a removal took out (the surplus asks for one); a piece to take down
-- gone already is counted alone.
local faults = require("commands.faults")
local priority = require("commands.priority")
local step_cause = require("commands.step_cause")
local u = require("commands.init")

local M = {}

local LOADS = { fill = true, insert = true }
local GROUPS_TOLD = 6 -- the failed steps are told by this many kinds of cause, the rest counted

-- Whether `step`, failed for `why`, was a piece to take down that is not there any more.
local function gone(step, why)
  return step.type == "remove" and why:find("^Not found") ~= nil
end

-- The context of the usual event that ended `step` of the task `t` for `cause`, nil for a failure.
local function usual_context(t, step, cause)
  local kind = cause and cause.kind
  if step_cause.fight_held(cause) then
    return "step_in_danger"
  elseif kind == "short" and cause.waited and step.arms then
    return "arms_wait"
  elseif kind == "fuelled" then
    return "burner_fuelled"
  elseif kind == "no_chest" then
    return "no_chest_room"
  elseif t.kind == priority.UPKEEP_KIND and LOADS[step.type] and step_cause.merely_short(cause) then
    return "upkeep_load_gone"
  elseif kind == "gone" and t.kind == priority.UPKEEP_KIND then
    return "upkeep_target_gone"
  end
  return nil
end

-- Whether `step` of the task `t`, failed for `why` (its `cause`), met a usual event: told as one.
local function told_as_usual(t, step, why, cause)
  if step and gone(step, why) then
    u.log_error(why, "task_piece_gone")
    return true
  end
  local context = step and usual_context(t, step, cause)
  if context then
    faults.usual(step.type .. ": " .. why, context)
  end
  return context ~= nil
end

-- The place of a step (nil: it has none of its own), in words.
local function at(step)
  return step.x and step.y and string.format(" at (%.1f,%.1f)", step.x, step.y) or ""
end

-- The failed optional steps of `t` that are no usual event, as [{step, why, count}]: those of one type and
-- reason (its numbers aside) together, in their order; and how many they are.
local function failed_groups(t)
  local groups, by_key, total = {}, {}, 0
  for _, row in ipairs(t.step_errors or {}) do
    local step = t.steps[row.step]
    if not told_as_usual(t, step, row.error, row.cause) then
      total = total + 1
      local key = step.type .. ":" .. row.error:gsub("%-?%d+%.?%d*", "#")
      if not by_key[key] then
        by_key[key] = { step = step, why = row.error, count = 0 }
        groups[#groups + 1] = by_key[key]
      end
      by_key[key].count = by_key[key].count + 1
    end
  end
  return groups, total
end

-- The failed optional steps of `t` in words, or nil when none is to be told.
local function failed_steps(t)
  local groups, total = failed_groups(t)
  if total == 0 then
    return nil
  end
  local told = {}
  for i = 1, math.min(#groups, GROUPS_TOLD) do
    local group = groups[i]
    local times = group.count > 1 and " x" .. group.count or ""
    told[i] = string.format("%s%s%s (%s)", group.step.type, times, at(group.step), group.why)
  end
  if #groups > GROUPS_TOLD then
    told[#told + 1] = #groups - GROUPS_TOLD .. " more causes"
  end
  return string.format("%d of %d steps failed: %s", total, #t.steps, table.concat(told, "; "))
end

-- The step the failed task `t` ended on, in words.
local function last_step(t)
  local step = t.steps[t.cursor]
  if not step then
    return ""
  end
  return string.format(" on step %d of %d, %s%s", t.cursor, #t.steps, step.type, at(step))
end

function M.tell(task_id, t)
  if t.status == "cancelled" then
    return
  end
  local parts = {}
  if t.status == "failed" and not told_as_usual(t, t.steps[t.cursor], t.error, t.cause) then
    parts[1] = t.error
  end
  parts[#parts + 1] = failed_steps(t)
  for _, note in ipairs(t.step_notes or {}) do
    parts[#parts + 1] = note
  end
  if #parts == 0 then
    return
  end
  local whose = string.format("task %d (%s%s) of #%d", task_id, t.kind, t.name and " " .. t.name or "", t.cid)
  local how = t.status == "failed" and "failed" .. last_step(t) or "done"
  u.log_error(whose .. " " .. how .. ": " .. table.concat(parts, "; "), "task_pool")
end

return M

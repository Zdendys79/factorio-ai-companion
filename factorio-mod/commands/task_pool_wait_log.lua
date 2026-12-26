-- Why a waiting step keeps her (factorio-ai P2, P25): a log line alone, it decides nothing.
--
-- Why: a step that waits for its items gives her away to any task that may take her
-- (task_pool_ensure_step.on_wait); one that keeps her looks the same in the log whether nothing else was
-- open or a task stood ready and was passed by.
-- What: note(cid, active, t) -- of her other open tasks the highest ranked, the older on a tie, and what
-- keeps it from taking her from the waiting task `t`: held by a wave or a camp, an item it lacks, its own
-- wait's rest, or its rank (task_pool_pick.may_go: what is left once the others are ruled out). Told once
-- for each task looked at and reason in one step of `t`.
local Gathered = require("commands.task_pool_ensure_gathered")
local priority = require("commands.priority")
local targeting = require("commands.task_pool_targeting")
local task_book = require("commands.task_book")

local M = {}

-- Of the open tasks of `cid` but `waiting_id` the highest ranked, the older on a tie: its id and record, or
-- nil.
local function best_other(cid, waiting_id)
  local best_id, best = nil, nil
  for task_id, t in task_book.open_of(cid) do
    local rank, most = priority.task_rank(t), best and priority.task_rank(best)
    if task_id ~= waiting_id and (not best or rank > most or (rank == most and task_id < best_id)) then
      best_id, best = task_id, t
    end
  end
  return best_id, best
end

-- What the task `t` lacks for its step, as text: the first of its open needs by name.
local function lacking(t)
  local names = {}
  for item, count in pairs(Gathered.open_needs(t)) do
    names[#names + 1] = item .. " x" .. count
  end
  table.sort(names)
  return "it lacks " .. (names[1] or "what its step takes")
end

-- What keeps the open task `t` from taking her (module header).
local function reason(t)
  if not task_book.look_due(t) then
    return "a wave or a camp holds its step"
  end
  if not targeting.task_ready(t) then
    return lacking(t)
  end
  if task_book.resting(t) then
    return "it rests after a wait of its own"
  end
  return "it ranks below and has no place of its own to work at"
end

function M.note(cid, active, t)
  local other_id, other = best_other(cid, active.task_id)
  local why = other and reason(other) or "none"
  t.ctx.waits_told = t.ctx.waits_told or {}
  -- (the counts of what it lacks change at every delivery: one line an item)
  local key = string.format("%s %s", other_id or "-", why:gsub(" x%d+$", ""))
  if t.ctx.waits_told[key] then
    return
  end
  t.ctx.waits_told[key] = true
  local stack = t.ctx.ensure_stack
  local need = stack and stack[#stack] or t.steps[t.cursor]
  local text = string.format("#%d waits in task %d for %s", cid, active.task_id, need.item)
  if other then
    text = string.format("%s; task %d (%s, rank %g) cannot take her: %s", text, other_id, other.kind,
      priority.task_rank(other), why)
  else
    text = text .. "; no other task of hers is open"
  end
  log("[ai-companion] [WHY] " .. text)
end

return M

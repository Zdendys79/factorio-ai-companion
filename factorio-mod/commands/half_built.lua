-- Which builds are half built, and what alone goes before one (factorio-ai P2: nothing stays half built).
--
-- Why: rank, patience, age and nearness choose between builds that have yet to begin on the ground. One left
-- with a piece standing for another of them serves nobody, however low it ranks.
-- What: is(t) -- a piece of the build or relocation `t` stands -- of its own task, or of an earlier stage it
-- ends (t.goes_on) --, or it took one up for another it still puts down (ground_open); never a chore of her
-- upkeep, which has its own order (priority.chore_below).
-- can_end(t) -- whether it is and nothing it needs is still being made: one that lacks such an item goes by
-- its rank until she has it all, else each few pieces that come would turn her back from a higher build.
-- before(first, t) -- whether `first` goes before `t` because one of them is half built: what goes first of
-- all (goes_first), then the half built (can_end), then the rest; false both ways round where that does not
-- decide. alike(first, t) -- whether both are half built and neither goes first of all.
local priority = require("commands.priority")

local M = {}

-- the steps that put a piece down (a swap_belt takes a chest up and puts its belt down in one)
local PUTS_DOWN = { place = true, replace = true, lay = true, swap_belt = true }

-- Whether task `t` is in the middle of a take-down: past a remove step, with one that puts a piece down
-- still ahead: what it took up lies open until then. A remove at the cursor has taken nothing up yet.
local function ground_open(t)
  local taken = false
  for i = 1, t.cursor - 1 do
    taken = taken or t.steps[i].type == "remove"
  end
  for i = t.cursor, taken and #t.steps or 0 do
    if PUTS_DOWN[t.steps[i].type] then
      return true
    end
  end
  return false
end

function M.is(t)
  return t.kind ~= priority.UPKEEP_KIND and (t.goes_on or next(t.placed or {}) ~= nil or ground_open(t))
end

-- Whether what the gather of task `t` works on now had to wait for its making, and she has not all of it yet
-- (the open waits of task_pool_ensure_waits, by item).
local function awaits_making(t)
  local ctx = t.ctx or {}
  local need = (ctx.ensure_stack or {})[#(ctx.ensure_stack or {})]
  if not need then
    return false
  end
  return (ctx.smelt_wait_deadline or {})[need.item] ~= nil or (ctx.raw_wait_deadline or {})[need.item] ~= nil
end

function M.can_end(t)
  return M.is(t) and not awaits_making(t)
end

-- Whether the build `t` is what alone goes before a half built one: the restart of an item nobody makes
-- (t.restarts: dead_restart), the defence in an attack or the plant's repair (by its rank).
local function goes_first(t)
  local build = (t.kind or priority.DEFAULT_KIND) == priority.DEFAULT_KIND
  return t.restarts ~= nil or (build and priority.task_rank(t) >= priority.FIRST_RANK)
end

-- The place of task `t` in that order, the highest first.
local function place(t)
  if goes_first(t) then
    return 2
  end
  return M.can_end(t) and 1 or 0
end

function M.before(first, t)
  return (M.is(first) or M.is(t)) and place(first) > place(t)
end

function M.alike(first, t)
  return M.can_end(first) and M.can_end(t) and not (goes_first(first) or goes_first(t))
end

return M

-- What of her stock is a task's: its reservations, from its start to its end.
--
-- Why: several tasks and her upkeep take from one inventory, so what a task needs is booked for it, and
-- given back the moment no step of it needs it any more.
-- What: reserve / release -- what is free booked at its start (free_stock.reservable), all of it given back
-- at its end or as it goes to a partner (task_pool_ledger); consume -- what a step used up; step_passed --
-- its need reckoned anew once a fill or a take_out is behind it; unreserve -- a part lent back;
-- required_missing -- what it waits for; sole_owners -- the fetched stocks it alone holds.
-- Every reservation is booked here but what a running step gathers (task_pool_ensure_gathered.lua).
local R = require("commands.reservations")
local step_needs = require("commands.task_step_needs")
local task_book = require("commands.task_book")
local Gathered = require("commands.task_pool_ensure_gathered")
local Free = require("commands.free_stock")

local M = {}

local own_unused = R.own_unused

-- A task's step used up `n` of `item` (a fuel step's coal, a place step's entity): it leaves the shared
-- reservations at once, or the upkeep and the gathers would see less free than she holds. t.reserved stays
-- cumulative -- task_ready compares it with the place / remove steps' needs so far, and a fuel / insert
-- step with its own unused part (t.reserved - t.consumed) -- and t.consumed records what M.release must
-- not release twice.
function M.consume(t, item, n)
  if not item or not n or n <= 0 then
    return
  end
  t.consumed = t.consumed or {}
  local take = math.min(n, own_unused(t, item))
  if take > 0 then
    R.add(t.cid, item, -take)
    t.consumed[item] = (t.consumed[item] or 0) + take
  end
end

-- All that task `t` holds of her stock given back: its reservations and what its step got.
function M.release(t)
  for item in pairs(t.reserved or {}) do
    R.add(t.cid, item, -own_unused(t, item))
  end
  t.needs = Gathered.open_needs(t) -- (an ended task's status names what it still lacked)
  Gathered.release(t)
  t.reserved = {}
  t.consumed = {}
  -- (bumped on every release: what one task frees may be what another waits for, while her
  -- inventory does not change at all -- task_pool_needs.refresh looks at every need again)
  R.look_again()
end

-- The stock owners task `t` (id `task_id`) names that no other open task of its helper names
-- (a build may lend one owner's stock to every task it submits).
function M.sole_owners(task_id, t)
  local out = {}
  for _, owner in ipairs(t.stock_owners or {}) do
    local shared = false
    for other_id, o in task_book.open_of(t.cid) do
      if other_id ~= task_id then
        for _, name in ipairs(o.stock_owners or {}) do
          shared = shared or name == owner
        end
      end
    end
    if not shared then
      out[#out + 1] = owner
    end
  end
  return out
end

-- What task `t` can reserve of `needs` (item -> count) from the inventory of its companion (record
-- `c`), reserved now: (reserved item -> count, still needed item -> count). Only what no other task
-- reserved, no build ranked above it still lacks and no stock of another build holds can be reserved
-- (free_stock.reservable).
function M.reserve(t, c, needs)
  local reserved, remaining = {}, {}
  for item, count in pairs(needs) do
    local take = math.min(Free.reservable(t, c, item), count)
    if take > 0 then
      R.add(t.cid, item, take)
      reserved[item] = take
    end
    if take < count then
      remaining[item] = count - take
    end
  end
  return reserved, remaining
end

-- The steps of `t` from its cursor on (what is still ahead).
local function steps_ahead(t)
  local out = {}
  for i = t.cursor, #t.steps do
    out[#out + 1] = t.steps[i]
  end
  return out
end

-- How much more of `item` the steps still ahead that are NOT optional need than what is
-- the task's own already (free_stock.own_of) -- what it waits for (a fill does not: the upkeep need
-- not hold its coal back for it).
function M.required_missing(t, item)
  local ahead = step_needs.derive(steps_ahead(t), nil, "required")[item] or 0
  return math.max(0, ahead - Free.own_of(t, item))
end

-- What a passed take_out brought (`n` of `item`) is the task's for its steps ahead, at once: no other
-- task's need and no put-away gets it before its insert. What it brought too little of is owed only
-- to a required step ahead -- never made up for an optional one from her other stock.
local function book_taken(t, item, n)
  local ahead = step_needs.derive(steps_ahead(t))[item] or 0
  local mine = math.min(n, math.max(0, ahead - own_unused(t, item)))
  if mine > 0 then
    R.add(t.cid, item, mine)
    t.reserved[item] = (t.reserved[item] or 0) + mine
  end
  local owed = M.required_missing(t, item)
  t.needs[item] = owed > 0 and owed or nil
end

-- A fuel / insert step was passed (done, or an optional one failed; t.cursor already
-- on the next step): the task's need of its item recomputed from the steps still
-- ahead, its own unused reservation covering them first; a reservation the steps ahead
-- no longer need is released: the deficit of an optional insert that ran with what she had
-- would else reserve newly mined items, hold the upkeep's coal back and be told as a need
-- after the step had run. A take_out's `result` is booked for the steps ahead (book_taken;
-- none: it failed).
function M.step_passed(t, step, result)
  if step and step.type == "take_out" then
    book_taken(t, step.item, result and result.extracted or 0)
    return
  end
  if not step or (step.type ~= "fuel" and step.type ~= "insert") or not step.item then
    return
  end
  local item = step.item
  local ahead = step_needs.derive(steps_ahead(t))[item] or 0
  local own = own_unused(t, item)
  if own > ahead then
    M.consume(t, item, own - ahead)
    -- (freed while it stays in her inventory: the other tasks' needs are looked at again, as M.release does)
    R.look_again()
    own = ahead
  end
  local deficit = math.max(0, ahead - own)
  t.needs = t.needs or {}
  t.needs[item] = deficit > 0 and deficit or nil
end

-- Up to `n` of what is task `t`'s own of `item` -- its unused reservation first, then what its step
-- got -- given back to her free stock and owed again as its need (a short task lends what it cannot
-- use yet to a burner about to go dry -- task_pool_claims.lend); the others look again
-- (reservations.look_again). Returns how many.
function M.unreserve(t, item, n)
  local back = math.min(own_unused(t, item), math.max(0, n))
  if back > 0 then
    t.reserved[item] = t.reserved[item] - back
    R.add(t.cid, item, -back)
    t.needs = t.needs or {}
    t.needs[item] = (t.needs[item] or 0) + back
  end
  back = back + Gathered.give_back(t, item, n - back)
  if back > 0 then
    R.look_again()
  end
  return back
end

return M

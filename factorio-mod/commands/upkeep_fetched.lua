-- The coal her fetches brought for the burners she fuels by hand (commands/upkeep_fetch.lua), kept
-- apart from what the builds hold of it (factorio-ai docs/game_principles.md P3, P25).
--
-- Why: the queue's claims and a fetched stock's hold name what the builds want, often more than she
-- has. Coal fetched for a short burner would go to them as it comes in, the burner stay short and
-- she fetch, or mine, the builds' whole claim before it gets any.
-- What: storage.upkeep.fetched = {[cid] = count}, what is left of it:
-- - book_ended(cid, inv, item, t, got): the ended fetch task `t` (its planned amount `got`) booked:
--   what it brought of `item` into her main inventory `inv`;
-- - add(cid, count): coal a burner's task gave back for another burner; spend(cid, count): coal given
--   to a burner's task;
-- - clear(cid): no burner is short any more -- what is left is hers like any coal, the builds' first;
-- - left(cid): the count (commands/free_stock.lua, opts.fetched).
local M = {}

-- the steps that bring coal from a store: out of a chest, off a full belt's end
M.TAKES = { take = true, take_belt = true }

local function book()
  storage.upkeep = storage.upkeep or {}
  storage.upkeep.fetched = storage.upkeep.fetched or {}
  return storage.upkeep.fetched
end

function M.left(cid)
  return book()[cid] or 0
end

function M.add(cid, count)
  book()[cid] = M.left(cid) + count
end

function M.spend(cid, count)
  book()[cid] = math.max(0, M.left(cid) - count)
end

function M.clear(cid)
  book()[cid] = nil
end

-- What the takes `t` has passed brought, those that failed left out: what a step tells it took, else
-- what it was to take.
local function taken(t)
  local got, count = {}, 0
  for _, result in ipairs(t.step_results or {}) do
    got[result.step] = result.extracted
  end
  for _, err in ipairs(t.step_errors or {}) do
    got[err.step] = 0
  end
  for i = 1, math.min(#t.steps, (t.cursor or 1) - 1) do
    count = count + (got[i] or t.steps[i].count)
  end
  return count
end

function M.book_ended(cid, inv, item, t, got)
  local first = t.steps[1]
  if M.TAKES[first.type] then
    M.add(cid, taken(t))
    return
  end
  if first.item ~= item then
    return -- (wood felled for the burners is shared as any wood of hers)
  end
  -- (mined: up to the step's count, `got` more than she held at its start)
  local mined = inv.get_item_count(item) - (first.count - got)
  M.add(cid, math.max(0, math.min(got, mined)))
end

return M

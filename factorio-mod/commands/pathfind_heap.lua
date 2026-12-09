-- The binary min-heap of pathfind.lua's A* open list (split from pathfind.lua): push and
-- pop by lowest f, larger g, earlier push.
local M = {}

-- Binary min-heap for the A* open list (2026-07-10, task #43 perf follow-up).
-- The OLD code popped the lowest-f node via a LINEAR SCAN over the entire `open`
-- array on every iteration -- with MAX_NODES=4000 and up to 4 pushes per
-- expansion, `open` can grow into the thousands, making every pop O(|open|) and
-- the whole search roughly O(n^2) instead of the O(n log n) a proper priority
-- queue gives. Lua has no built-in decrease-key heap, so this uses the standard
-- "lazy deletion" pattern: a state can be pushed multiple times (once per
-- successful relaxation -- the OLD linear-scan code already relied on this too,
-- since it never removed a stale `open` entry on relaxation either, only ever
-- appended a fresh one), and the existing `visited[state_key]` check (unchanged,
-- right after `pop` at the call site in pathfind.lua) discards a stale duplicate the
-- first time it's popped after its state has already been expanded via a
-- fresher, cheaper entry. This is safe BECAUSE edge costs are non-negative: each
-- successive relaxation of the same state produces a STRICTLY smaller g (the
-- `ng < gscore[nk]` guard in pathfind.lua enforces this), and since h() depends only on
-- position (not on which relaxation produced the entry), a strictly smaller g
-- means a strictly smaller f too -- so the freshest (cheapest) entry for any
-- given state ALWAYS has the smallest f among all of that state's own entries,
-- and is therefore ALWAYS popped before any of its own staler duplicates,
-- regardless of push order. This is the exact same property the old linear scan
-- already depended on (it too just picked the global-minimum f/g node each
-- iteration, oblivious to which entries were "stale") -- a pure performance
-- change, not a new correctness assumption.
--
-- Comparator: lowest f first; among equal f, prefer LARGER g (2026-07-05
-- tie-break, see the historical comment preserved at its call site in pathfind.lua --
-- unchanged, still biases the search to march toward the goal instead of
-- fanning out on a plateau); among equal f AND equal g (a real tie between two
-- distinct nodes), prefer whichever was pushed FIRST (`seq`, a monotonically
-- increasing push counter) -- this exactly reproduces the old linear scan's own
-- de-facto tie-break (it iterated `open` in insertion order and only overwrote
-- its running-best on a STRICT `<`, so among full ties the earliest-inserted
-- entry always won), so the heap's pop order is IDENTICAL to the old scan's pop
-- order at every single step, not just "equally optimal" -- same algorithm
-- trace, same expansions count, same final path, for any given input.
local function heap_less(a, b)
  if a.f ~= b.f then
    return a.f < b.f
  end
  if a.g ~= b.g then
    return a.g > b.g
  end
  return a.seq < b.seq
end

function M.push(heap, node)
  heap[#heap + 1] = node
  local i = #heap
  while i > 1 do
    local parent = math.floor(i / 2)
    if heap_less(heap[i], heap[parent]) then
      heap[i], heap[parent] = heap[parent], heap[i]
      i = parent
    else
      break
    end
  end
end

-- Pops and returns the minimum element (per heap_less above). Caller must only
-- call this on a non-empty heap (the while loop at the call site in pathfind.lua already
-- guards on `#open > 0` before calling, matching the old code's own guard).
function M.pop(heap)
  local n = #heap
  local top = heap[1]
  heap[1] = heap[n]
  heap[n] = nil
  n = n - 1
  local i = 1
  while true do
    local left, right = i * 2, i * 2 + 1
    local smallest = i
    if left <= n and heap_less(heap[left], heap[smallest]) then
      smallest = left
    end
    if right <= n and heap_less(heap[right], heap[smallest]) then
      smallest = right
    end
    if smallest == i then
      break
    end
    heap[i], heap[smallest] = heap[smallest], heap[i]
    i = smallest
  end
  return top
end

return M

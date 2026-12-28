-- What fills a companion's main inventory, for the reader of a run's rows (/fac_companion_activity): a job
-- that waits for room in it tells how much it lacks, not what takes it.
local M = {}

local MOST_SHOWN = 6

-- What inventory `inv` holds: {free (empty slots), slots, most = {{item, slots}, ...} -- the MOST_SHOWN items
-- that take the most slots, the most first}.
function M.read(inv)
  local taken = {}
  for i = 1, #inv do
    local stack = inv[i]
    if stack.valid_for_read then
      taken[stack.name] = (taken[stack.name] or 0) + 1
    end
  end
  local most = {}
  for item, slots in pairs(taken) do
    most[#most + 1] = { item, slots }
  end
  table.sort(most, function(a, b)
    return a[2] > b[2] or a[2] == b[2] and a[1] < b[1]
  end)
  for i = #most, MOST_SHOWN + 1, -1 do
    most[i] = nil
  end
  return { free = inv.count_empty_stacks(), slots = #inv, most = most }
end

return M

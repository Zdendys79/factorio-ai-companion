-- The belts one step along a belt's flow.
--
-- Why: the game lists an underground pair's other half in no belt_neighbours, so each reader that
-- follows belts must add it, and two readers that do it apart can disagree on what a belt reaches.
-- What: next_belts(belt): the pieces it leads into, an underground entrance's exit among them;
-- prev_belts(belt): the pieces leading into it, an underground exit's entrance first (the nearest,
-- before what side-loads at the exit). How far a walk goes and what it looks for is its caller's.
local M = {}

-- The other half of `belt` when it is an underground's `half` ("input", "output") with a pair.
local function pair_of(belt, half)
  if belt.type ~= "underground-belt" or belt.belt_to_ground_type ~= half then
    return nil
  end
  return belt.underground_belt_neighbour
end

function M.next_belts(belt)
  local out = { pair_of(belt, "input") }
  for _, b in pairs(belt.belt_neighbours.outputs or {}) do
    out[#out + 1] = b
  end
  return out
end

function M.prev_belts(belt)
  local out = { pair_of(belt, "output") }
  for _, b in pairs(belt.belt_neighbours.inputs or {}) do
    out[#out + 1] = b
  end
  return out
end

return M

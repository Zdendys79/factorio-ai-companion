-- What lies on a belt piece now (entity_kinds.BELTS), read by this one leaf.
--
-- Why: the upkeep, the build's fetch, the map's answers and the dashboard all ask what a belt
-- carries; a splitter has more lanes than a belt, and each reader with a loop of its own can read
-- other lanes than the next one.
-- What:
-- - by_lane(belt): each lane's contents as the game lists them ({name, count, quality} rows), an
--   empty lane an empty list;
-- - counts(belt): {item = count} over every lane, {} for an empty belt;
-- - carries(belt, item): whether the item lies on any lane.
-- Taking items off (machine_empty.from_lane), one named lane (lane_check.lua) and the lanes that
-- stand still at a belt's end (belt_stock.lua) are their owners'.
local M = {}

-- The lanes of `belt` one after another, for a `for` loop that may end early.
local function lanes(belt)
  local index, last = 0, belt.get_max_transport_line_index()
  return function()
    index = index + 1
    return index <= last and belt.get_transport_line(index) or nil
  end
end

function M.by_lane(belt)
  local out = {}
  for lane in lanes(belt) do
    out[#out + 1] = lane.get_contents()
  end
  return out
end

function M.counts(belt)
  local out = {}
  for _, contents in ipairs(M.by_lane(belt)) do
    for _, it in pairs(contents) do
      out[it.name] = (out[it.name] or 0) + it.count
    end
  end
  return out
end

function M.carries(belt, item)
  for lane in lanes(belt) do
    if lane.get_item_count(item) > 0 then
      return true
    end
  end
  return false
end

return M

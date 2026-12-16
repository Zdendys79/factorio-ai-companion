-- The side feeds' book read by her put-away (factorio-ai P8, Zdendys's answer B: the wood she
-- clears goes into the small pole cell's wood chest first).
--
-- Why: the put-away's chest search (surplus_target.lua) needs to know the side-feed chests
-- without loading the side feed's upkeep and its command (upkeep_side_feed.lua keeps the book:
-- storage.upkeep.side_feed.chests = {[unit] = {entity, item}}).
-- What: WOOD; feeds(chest, item) whether `chest` is a registered side feed of `item`;
-- chests_of(surface, item) the registered side-feed chests of `item` on `surface` that stand.
local M = {}

M.WOOD = "wood"

-- The book's chests, or an empty table before the side feed's first use.
local function chests()
  local s = storage.upkeep and storage.upkeep.side_feed
  return (s and s.chests) or {}
end

-- Whether `chest` is a registered side feed of `item`.
function M.feeds(chest, item)
  local r = chest.unit_number and chests()[chest.unit_number]
  return r ~= nil and r.item == item
end

-- The registered side-feed chests of `item` on `surface` that stand.
function M.chests_of(surface, item)
  local out = {}
  for _, r in pairs(chests()) do
    local e = r.entity
    if r.item == item and e and e.valid and e.surface == surface then
      out[#out + 1] = e
    end
  end
  return out
end

return M

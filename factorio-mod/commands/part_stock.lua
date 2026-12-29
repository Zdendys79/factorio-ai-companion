-- The parts she keeps in stock for her builds, and how many of each (factorio-ai docs/game_principles.md
-- P8): read by her own errand (upkeep_carry) and at the stores a build takes her to (stock_along).
local M = {}

-- item -> the count she keeps (a part one stack at most; stack sizes of the game: circuits 200, gears,
-- pipes and belts 100, burner inserters 50)
M.PARTS = {
  ["electronic-circuit"] = 200,
  ["iron-gear-wheel"] = 100,
  pipe = 100,
  ["transport-belt"] = 100,
  ["burner-inserter"] = 50,
}
-- the count of any other part she lays: a few builds' worth
M.LAID_KEEP = 10
local LAID_TYPES = {
  ["transport-belt"] = true,
  ["underground-belt"] = true,
  splitter = true,
  inserter = true,
  ["electric-pole"] = true,
  pipe = true,
  ["pipe-to-ground"] = true,
}

-- The count of `item` she keeps for her builds, 0 for what she does not lay.
function M.laid_keep(item)
  local proto = prototypes.item[item]
  local laid = proto and proto.place_result
  if not (laid and LAID_TYPES[laid.type]) then
    return 0
  end
  return M.PARTS[item] or M.LAID_KEEP
end

return M

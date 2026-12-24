-- AI Companion -- which entity types count as a chest, a belt piece or a maker: the one definition.
--
-- Why: every search and every judgement of what stands somewhere names these types, and each list
-- of its own can leave a kind out the next one has (the logistic chest).
-- What, each as a list for a search's `type` and as a set ({[type] = true}) for one entity's type:
-- - CHESTS, IS_CHEST: whatever holds items for our machines;
-- - PLAIN_CHESTS, IS_PLAIN_CHEST: the chests a companion fills and takes from as a store -- a
--   logistic chest is the robots' to supply;
-- - BELTS, IS_BELT: the belt pieces the program builds;
-- - MAKERS, IS_MAKER: the machines that work by a recipe and give from an output of their own.
-- A set that differs on purpose stays with its reader: upkeep_feeds.BELT_TYPES (whatever an inserter
-- may pick from as from a belt), belt_runs (what one lay carries), base_map_query.WALK_TYPES and
-- lane_check.FED_TYPES.
local M = {}

local function set_of(types)
  local set = {}
  for _, entity_type in ipairs(types) do
    set[entity_type] = true
  end
  return set
end

M.CHESTS = { "container", "logistic-container" }
M.PLAIN_CHESTS = { "container" }
M.BELTS = { "transport-belt", "underground-belt", "splitter" }
M.MAKERS = { "furnace", "assembling-machine" }

M.IS_CHEST = set_of(M.CHESTS)
M.IS_PLAIN_CHEST = set_of(M.PLAIN_CHESTS)
M.IS_BELT = set_of(M.BELTS)
M.IS_MAKER = set_of(M.MAKERS)

return M

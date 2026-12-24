-- Whether a companion's inventory is tight: so few empty slots are left that a surplus of hers no
-- store takes is put away at once (upkeep_surplus.lua, into the emergency surplus chest of
-- upkeep_emergency.lua). The one floor of that put-away; the mod relieves her itself, nobody is told.
local M = {}

M.FLOOR = 3 -- empty slots: at or below it she is tight

function M.tight(inventory)
  return inventory.count_empty_stacks() <= M.FLOOR
end

return M

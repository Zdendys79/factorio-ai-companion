-- The gun turrets that stand only for one fight, booked (storage.stand_turrets; factorio-ai
-- docs/combat.md 3.4 the stand beside her turrets).
--
-- Why: a stand's turret is picked up again after its fight, so no count of the base's guards may
-- take it for one. The book stands apart from the placing (turret_place.lua): the attack book
-- reads it, and the events module, which every placing needs, reads the attack book.
-- What:
-- - mark(turret): a stand's turret booked as short-lived (dropped once it is gone);
-- - unmark(turret): no longer (one given up as lost stays a turret of the base);
-- - marked_near(surface, position, radius): how many of them stand within `radius` of `position`.
local u = require("commands.init")

local M = {}

function M.mark(turret)
  storage.stand_turrets = storage.stand_turrets or {}
  storage.stand_turrets[turret.unit_number] = turret
end

function M.unmark(turret)
  if storage.stand_turrets and turret.valid then
    storage.stand_turrets[turret.unit_number] = nil
  end
end

function M.marked_near(surface, position, radius)
  local marked, count = storage.stand_turrets or {}, 0
  for unit, turret in pairs(marked) do
    if not turret.valid then
      marked[unit] = nil
    elseif turret.surface.index == surface.index and u.distance(turret.position, position) <= radius then
      count = count + 1
    end
  end
  return count
end

return M

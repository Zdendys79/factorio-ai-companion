-- The gun turrets that are a fight's own, not the base's (factorio-ai docs/combat.md 3.4 the stand,
-- 3.5 the clearing's backline; P28: the backline's turrets are filled by their placer and picked up
-- when the nest is done).
--
-- Why: the turret upkeep fills the base's guards by hand and the lab fill yields to a dry one; a
-- backline turret -- standing in an order, or left in a nest's reach when its order ended -- holds
-- the few magazines its placer gave it, lies in a nest's danger where every fill is refused, and so
-- counted as a dry guard for hundreds of thousands of ticks, holding the lab's fill back all along.
-- What: units() -- the unit numbers of the turrets placed by an open clearing order
-- (storage.nest_clear[cid].placed), booked as left standing by an ended one
-- (storage.nest_turrets_left) or marked as a stand's (storage.stand_turrets); read only.
local M = {}

-- `rec.turret`'s unit number added to `out` while it stands.
local function add(out, turret)
  if turret and turret.valid then
    out[turret.unit_number] = true
  end
end

function M.units()
  local out = {}
  for _, order in pairs(storage.nest_clear or {}) do
    for _, rec in ipairs(order.placed or {}) do
      add(out, rec.turret)
    end
  end
  for _, rec in ipairs(storage.nest_turrets_left or {}) do
    add(out, rec.turret)
  end
  for _, turret in pairs(storage.stand_turrets or {}) do
    add(out, turret)
  end
  return out
end

return M

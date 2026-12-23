-- The gun turrets that are a fight's own, not the base's (factorio-ai docs/combat.md 3.4 the stand,
-- 3.5 the clearing's backline; P28: the backline's turrets are filled by their placer and picked up
-- when the nest is done).
--
-- Why: the turret upkeep fills the base's guards by hand and the lab fill yields to a dry one; a
-- backline turret -- standing in an order, or left in a nest's reach when its order ended -- holds
-- the few magazines its placer gave it, lies in a nest's danger where every fill is refused, and so
-- counted as a dry guard for hundreds of thousands of ticks, holding the lab's fill back all along.
-- One picked up after its fight guards no side of the base either (commands/attack_book.lua counts
-- by this too).
-- What: units() -- the unit numbers of the turrets placed by an open clearing order
-- (storage.nest_clear[cid].placed), set down by a stand whose fight goes on
-- (storage.combat_stand[cid].turrets) or waiting for their pick-up after either
-- (storage.nest_turrets_left); one given up as lost leaves that last book and is the base's from
-- then on. Read only, from the owners' books.
local M = {}

-- The unit numbers of the turrets of `records` ({turret}) that stand added to `out`.
local function add(out, records)
  for _, rec in ipairs(records or {}) do
    if rec.turret and rec.turret.valid then
      out[rec.turret.unit_number] = true
    end
  end
end

function M.units()
  local out = {}
  for _, order in pairs(storage.nest_clear or {}) do
    add(out, order.placed)
  end
  for _, stand in pairs(storage.combat_stand or {}) do
    add(out, stand.turrets)
  end
  add(out, storage.nest_turrets_left)
  return out
end

return M

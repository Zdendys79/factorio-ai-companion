-- One gun turret set down from a companion's inventory and loaded with her magazines (factorio-ai
-- docs/combat.md 3.5 the clearing's backline, 3.4 the stand beside her turrets).
--
-- Why: the backline (commands/nest_backline_place.lua) and the stand (commands/combat_stand.lua)
-- both set down a turret she carries and fill it from what she holds -- never an item made from
-- nothing (no cheating); one place does it for both. The stand's turrets stand only for one fight
-- and are picked up after it, so no count of the base's guards may take one for a guard.
-- What:
-- - place(e, spot, ammo, magazines, inventories): one turret taken from her main inventory and
--   created at `spot` (booked in the base map: a create_entity raises no event; its pick-up's event
--   drops it), then filled with up to `magazines` of `ammo` moved from `inventories` in their
--   order (default: her main inventory) as real stacks, a half-used magazine as it is; the
--   turret, or nil and why (the turret given back when it cannot stand);
-- - fill(inventories, turret, ammo, magazines): a standing turret topped up the same way (the
--   stand's turret below its share of a fight);
-- - mark(turret): a stand's turret booked as short-lived (storage.stand_turrets, dropped once gone);
--   unmark(turret): no longer (one given up as lost stays a turret of the base);
-- - marked_near(surface, position, radius): how many of the marked turrets stand within `radius`
--   of `position` (commands/attack_book.lua leaves them out of its guard counts).
local u = require("commands.init")
local tools = require("commands.combat_tools")
local base_map = require("commands.base_map")

local M = {}

-- Up to `magazines` of `ammo` moved into `turret` from `inventories` in order: the real stacks
-- (LuaItemStack.transfer_stack), so a half-used magazine goes in as it is.
function M.fill(inventories, turret, ammo, magazines)
  local target = turret.get_inventory(defines.inventory.turret_ammo)
  local left = magazines
  for _, inventory in ipairs(inventories) do
    for i = 1, #inventory do
      local slot = inventory[i]
      local dest = target and (target.find_item_stack(ammo) or target.find_empty_stack())
      if left <= 0 or not dest then
        return -- (all moved, or the turret is full)
      end
      if slot.valid_for_read and slot.name == ammo then
        local before = turret.get_item_count(ammo)
        dest.transfer_stack(slot, math.min(left, slot.count))
        local moved = turret.get_item_count(ammo) - before
        if moved <= 0 then
          return -- (the turret takes no more)
        end
        left = left - moved
      end
    end
  end
end

function M.place(e, spot, ammo, magazines, inventories)
  local main = e.get_main_inventory()
  if main.remove({ name = tools.TURRET, count = 1 }) < 1 then
    return nil, "turret: none left in her inventory"
  end
  local surface, spec = e.surface, { name = tools.TURRET, position = spot, force = e.force }
  local turret = surface.can_place_entity(spec) and surface.create_entity(spec)
  if not turret then
    main.insert({ name = tools.TURRET, count = 1 })
    return nil, string.format("turret: it cannot stand at (%.1f,%.1f)", spot.x, spot.y)
  end
  base_map.add(turret)
  M.fill(inventories or { main }, turret, ammo, magazines)
  return turret
end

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

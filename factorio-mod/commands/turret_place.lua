-- One gun turret set down from a companion's inventory and loaded with her magazines (factorio-ai
-- docs/combat.md 3.5 the clearing's backline, 3.4 the stand beside her turrets).
--
-- Why: the backline (commands/nest_backline_place.lua) and the stand (commands/combat_stand.lua)
-- both set down a turret she carries and fill it from what she holds -- never an item made from
-- nothing (no cheating); one place does it for both. Each keeps its own book of what it set down
-- (commands/clearing_turrets.lua reads them all: a fight's turret is no guard of the base).
-- What:
-- - place(e, spot, ammo, magazines, inventories): one turret of her main inventory set down at
--   `spot` (commands/piece_place.lua), then filled with up to `magazines` of `ammo` moved from
--   `inventories` in their order (default: her main inventory) as real stacks, a half-used magazine
--   as it is; the turret, or nil and why (she still holds it);
-- - fill(inventories, turret, ammo, magazines): a standing turret topped up the same way (the
--   stand's turret below its share of a fight).
local tools = require("commands.combat_tools")
local piece_place = require("commands.piece_place")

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
  local spec = { name = tools.TURRET, position = spot }
  local turret, why = piece_place.put(e, spec, tools.TURRET, 1)
  if not turret then
    return nil, "turret: " .. why
  end
  M.fill(inventories or { e.get_main_inventory() }, turret, ammo, magazines)
  return turret
end

return M

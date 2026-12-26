-- Her arms in a fight (factorio-ai docs/combat.md 3.4): her gun, ammo and armour slots filled from
-- what she carries, and what she fights with read back.
--
-- Why: the combat loop, a clearing's members, a guard's errand and a guard to run to all ask the
-- same thing of a companion -- whether she can fight, and with what; one module answers it from
-- her slots and the combat numbers (commands/combat_numbers.lua).
-- What:
--   arm(e)            -- her selected gun's slot, its ammo's, or her armour slot, filled from her
--                        main inventory and her other gun and ammo slots when empty or a better one is
--                        there -- a gun only with ammo she carries for it (the game takes the next
--                        magazine from the ammo slot; her best armour by its resistances); a gun or
--                        armour newly taken is logged
--   loadout(e)        -- {gun, ammo, armor, rounds} of her selected gun, or nil (no gun or ammo);
--                        rounds: every magazine she carries for the gun, those in her other ammo slots
--                        too, one of a weaker kind than the one in it counted by its damage against that
--                        one's (arm takes it next)
--   magazine_rounds(kind, wielded) -- what one magazine of `kind` is worth in rounds of the kind `wielded`:
--                        a weaker one by its damage against that one's
--   armed(e)          -- her usable kit and its numbers (combat_numbers.for_her), or nil, nil: no gun,
--                        no ammo, or ammo her gun has no numbers for -- the one test of "armed"
--   is_spent(e)       -- whether nothing she carries fires in the gun she has; none with no gun
--   armour_strength(name) -- an armour's strength: the sum of its resistances' percent (0 for any
--                        other item, and for none)
--   categories(gun)   -- the ammo categories the gun item `gun` fires, as a set
local numbers = require("commands.combat_numbers")

local M = {}

-- Her selected slot `index` of `slots` given the stack of `main` or of the other `slots` it takes that
-- `strength` ranks highest (her best gun, her most damaging ammo, her best armour): filled when empty,
-- swapped when that one ranks above what it holds (the weaker one where that one was). The item newly
-- in it, or nil.
local function fill_slot(slots, index, main, strength)
  local slot = slots[index]
  local best, best_strength = nil, slot.valid_for_read and strength(slot.name) or -1
  for _, inv in ipairs({ main, slots }) do
    for i = 1, #inv do
      local stack = inv[i]
      if not (inv == slots and i == index) and stack.valid_for_read
        and slot.can_set_stack(stack) and strength(stack.name) > best_strength then
        best, best_strength = stack, strength(stack.name)
      end
    end
  end
  if not best then
    return nil
  end
  local taken = best.name
  if slot.valid_for_read then
    slot.swap_stack(best)
  else
    slot.transfer_stack(best)
  end
  return taken
end

-- What she wears or wields anew (`taken`: nil, nothing) logged.
local function tell(e, verb, taken)
  if taken then
    log(string.format("[ai-companion] arms: the companion at (%.0f,%.0f) now %s %s", e.position.x,
      e.position.y, verb, taken))
  end
end

function M.armour_strength(name)
  local item = name and prototypes.item[name]
  local total = 0
  for _, resistance in pairs(item and item.type == "armor" and item.resistances or {}) do
    total = total + (resistance.percent or 0)
  end
  return total
end

function M.categories(gun)
  local out = {}
  for _, category in ipairs(prototypes.item[gun].attack_parameters.ammo_categories or {}) do
    out[category] = true
  end
  return out
end

-- Whether the gun `name` fires any ammo of `inventories` (its ammo categories).
local function fires(name, inventories)
  local categories = M.categories(name)
  for _, inv in ipairs(inventories) do
    for i = 1, #inv do
      local stack = inv[i]
      local item = stack.valid_for_read and prototypes.item[stack.name]
      if item and item.type == "ammo" and categories[item.ammo_category.name] then
        return true
      end
    end
  end
  return false
end

function M.is_spent(e)
  local index, guns = e.selected_gun_index, e.get_inventory(defines.inventory.character_guns)
  local gun = index and guns and guns[index]
  local carried = { e.get_main_inventory(), e.get_inventory(defines.inventory.character_ammo) }
  return gun ~= nil and gun.valid_for_read and not fires(gun.name, carried)
end

function M.arm(e)
  local worn = e.get_inventory(defines.inventory.character_armor)
  local main = e.get_main_inventory()
  if worn and main and #worn > 0 then
    tell(e, "wears", fill_slot(worn, 1, main, M.armour_strength))
  end
  local index = e.selected_gun_index
  local guns = e.get_inventory(defines.inventory.character_guns)
  local ammo = e.get_inventory(defines.inventory.character_ammo)
  if not (index and guns and ammo and main) then
    return
  end
  tell(e, "wields", fill_slot(guns, index, main, function(name)
    return fires(name, { main, ammo }) and numbers.gun_strength(name) or -1 -- (none: no swap to it)
  end))
  if guns[index].valid_for_read then
    fill_slot(ammo, index, main, numbers.round_damage)
  end
end

function M.magazine_rounds(kind, wielded)
  local worth = kind == wielded and 1
    or math.min(1, numbers.round_damage(kind) / numbers.round_damage(wielded))
  return prototypes.item[kind].magazine_size * worth
end

-- The rounds of the magazines of `inv` (but its slot `skipped`) the gun `gun` fires, in rounds of the
-- magazine kind `wielded`.
local function rounds_in(inv, gun, wielded, skipped)
  local categories, rounds = M.categories(gun), 0
  for i = 1, inv and #inv or 0 do
    local stack = inv[i]
    local item = i ~= skipped and stack.valid_for_read and prototypes.item[stack.name]
    if item and item.type == "ammo" and categories[item.ammo_category.name] then
      rounds = rounds + stack.count * M.magazine_rounds(stack.name, wielded)
    end
  end
  return math.floor(rounds)
end

function M.loadout(e)
  local index = e.selected_gun_index
  local guns = e.get_inventory(defines.inventory.character_guns)
  local ammo = e.get_inventory(defines.inventory.character_ammo)
  local gun, magazine = index and guns and guns[index], index and ammo and ammo[index]
  if not (gun and gun.valid_for_read and magazine and magazine.valid_for_read) then
    return nil
  end
  local armor_inventory = e.get_inventory(defines.inventory.character_armor)
  local worn = armor_inventory and armor_inventory[1]
  local armor = worn and worn.valid_for_read and worn.name or nil
  local rounds = (magazine.count - 1) * prototypes.item[magazine.name].magazine_size + magazine.ammo
    + rounds_in(e.get_main_inventory(), gun.name, magazine.name)
    + rounds_in(ammo, gun.name, magazine.name, index)
  return { gun = gun.name, ammo = magazine.name, armor = armor, rounds = rounds }
end

function M.armed(e)
  local kit = M.loadout(e)
  local nums = kit and numbers.for_her(kit.gun, kit.ammo, kit.armor, e.force)
  if not nums then
    return nil, nil
  end
  return kit, nums
end

return M

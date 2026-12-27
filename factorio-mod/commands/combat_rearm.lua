-- Her ammo made by hand in a fight it falls short of (factorio-ai docs/combat.md 3.7; P28: she
-- fights the units that outrun her, never a long flight).
--
-- Why: units faster than her catch her on any run; with her magazines spent she cannot shoot
-- back, and with no armed turret near nothing kills them -- her flights go on while the plates
-- she holds would make the magazines.
-- What:
-- - craft(cid, e, units): while her crafting queue makes no ammo next and she holds fewer magazines of the
--   first enabled ammo her gun fires that she can make from what she holds than the health of
--   `units` (the units in her watch) takes at its rounds' damage before resistances, that
--   shortfall is begun by hand (queues_craft.start_craft: counted with her other hand crafts, P3;
--   no production's shortfall is noted for it), at most what she can make -- while her
--   flight gives her the distance, not only once her gun is empty; what she crafts for a build is
--   cancelled first (its plates come back: her ammo is above every build); the combat loop's arm puts each
--   in her ammo slot as it is made; logged; the count begun, else nil.
local arms = require("commands.combat_arms")
local combat_log = require("commands.combat_log")
local numbers = require("commands.combat_numbers")
local Craft = require("commands.queues_craft")
local CraftingQueue = require("commands.crafting_queue")
local Fit = require("commands.recipe_fit")

local M = {}

-- The magazines of `ammo` the health of `units` takes (at least one).
local function magazines_for(ammo, units)
  local health = 0
  for _, one in ipairs(units) do
    health = health + (one.entity.valid and one.entity.health or 0)
  end
  local item = prototypes.item[ammo]
  local rounds = health / math.max(numbers.round_damage(ammo), 1e-6)
  return math.max(1, math.ceil(rounds / (item.magazine_size or 1)))
end

-- The ammo categories her selected gun fires (empty with no gun).
local function categories_of(e)
  local guns = e.get_inventory(defines.inventory.character_guns)
  local gun = guns and e.selected_gun_index and guns[e.selected_gun_index]
  return gun and gun.valid_for_read and arms.categories(gun.name) or {}
end

-- The enabled recipe of an ammo of `categories` she can make with her queue cancelled, how many, or nil.
local function makeable(e, categories)
  for name, recipe in pairs(e.force.recipes) do
    local product = recipe.enabled and recipe.products and recipe.products[1]
    local item = product and prototypes.item[product.name]
    if item and item.type == "ammo" and categories[item.ammo_category.name] then
      local count = Craft.crafts_first(e, name)
      if count > 0 then
        return name, count
      end
    end
  end
  return nil
end

-- Whether her crafting queue makes ammo next.
local function makes_ammo(e)
  local item = prototypes.item[CraftingQueue.next_of({ entity = e })]
  return item ~= nil and item.type == "ammo"
end

-- The magazines of `ammo` she holds: her selected gun's ammo slot and her main inventory.
local function held(e, ammo)
  local slots = e.get_inventory(defines.inventory.character_ammo)
  local slot = slots and e.selected_gun_index and slots[e.selected_gun_index]
  local main = e.get_main_inventory()
  local in_slot = slot and slot.valid_for_read and slot.name == ammo and slot.count or 0
  return in_slot + (main and main.get_item_count(ammo) or 0)
end

function M.craft(cid, e, units)
  if #units == 0 or makes_ammo(e) then
    return nil
  end
  local recipe, count = makeable(e, categories_of(e))
  if not recipe then
    return nil
  end
  local made = e.force.recipes[recipe]
  local ammo = made.products[1].name
  local short = magazines_for(ammo, units) - held(e, ammo)
  if short <= 0 then
    return nil
  end
  Craft.make_way(cid, recipe)
  local crafts = math.min(count, math.ceil(short / Fit.yield_of(made, ammo)))
  local run = Craft.start_craft(cid, recipe, crafts)
  if run.error then
    combat_log.change(cid, e, "rearm", "none", run.error)
    return nil
  end
  local begun = string.format("%d %s", run.target, recipe)
  combat_log.change(cid, e, "rearm", begun, "her ammo short of the units")
  return run.target
end

return M

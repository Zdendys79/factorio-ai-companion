-- AI Companion -- which item is a fuel, and how much energy fuels hold.
--
-- Why: a fuel value alone makes no fuel for a burner: a nuclear fuel cell and nutrients have one,
-- and no furnace, drill, boiler or inserter burns them.
-- What:
-- - is_chemical(name): whether the item is a fuel of the burners the upkeep serves (all of them burn
--   chemical fuel) -- for a source judged with no burner at hand;
-- - names(): all those fuels, in one order (read once: the prototypes never change in a game);
-- - burns(entity, name): whether `entity`'s own burner burns the item;
-- - energy(inventory): the joules an inventory holds as fuel (nil: none).
local M = {}

local CHEMICAL = { chemical = true }

-- Whether the item `name` has a fuel value and one of the fuel categories `wanted` ({name = true}).
local function is_fuel_of(name, wanted)
  local proto = prototypes.item[name]
  if not proto or (proto.fuel_value or 0) <= 0 then
    return false
  end
  for _, category in ipairs(proto.fuel_categories or {}) do
    if wanted[category] then
      return true
    end
  end
  return false
end

function M.is_chemical(name)
  return is_fuel_of(name, CHEMICAL)
end

local names

function M.names()
  if names then
    return names
  end
  names = {}
  for name in pairs(prototypes.item) do
    if M.is_chemical(name) then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

function M.burns(entity, name)
  local burner = entity.burner
  return burner ~= nil and is_fuel_of(name, burner.fuel_categories)
end

function M.energy(inventory)
  local energy = 0
  for _, item in pairs((inventory and inventory.get_contents()) or {}) do
    local proto = prototypes.item[item.name]
    energy = energy + (proto and proto.fuel_value or 0) * item.count
  end
  return energy
end

return M

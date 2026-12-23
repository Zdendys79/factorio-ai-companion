-- AI Companion -- the mod's one reading of a recipe prototype: whether it belongs to a set of
-- crafting categories (Factorio 2.1: LuaRecipePrototype.categories, an array of names -- the
-- prototype has no `category`, and reading a field it lacks raises; a machine prototype's
-- crafting_categories is a {name = true} dictionary), whether it makes an item and
-- how many, and what an item is made of.
--
--   in_categories(recipe, cats, default) -> boolean
--   makes(recipe, item) -> boolean
--   yield_of(recipe, item) -> the count of `item` one craft gives
--   parts_of(item, depth, out) -> what `item` is made of

local M = {}

-- Whether one of `recipe`'s categories is in `cats` ({name = true}); `default`: the categories of a
-- recipe that names none.
function M.in_categories(recipe, cats, default)
  for _, category in ipairs(recipe.categories or default or {}) do
    if cats[category] then
      return true
    end
  end
  return false
end

-- Whether `recipe` has `item` among its products.
function M.makes(recipe, item)
  for _, product in pairs(recipe.products) do
    if product.name == item then
      return true
    end
  end
  return false
end

-- How many `item` one craft of `recipe` yields (1 when the recipe does not name it, or names no
-- fixed amount).
function M.yield_of(recipe, item)
  for _, product in ipairs(recipe.products) do
    if product.name == item then
      return product.amount or 1
    end
  end
  return 1
end

-- The item `item` and what it is made of, as the keys of `out` (a new table when nil), by the
-- recipes of the items' own names: `depth` levels down, items only; the whole tree when nil, the
-- fluids and what those are made of with it.
function M.parts_of(item, depth, out)
  out, depth = out or {}, depth or math.huge
  if (out[item] or -1) >= depth then
    return out
  end
  out[item] = depth
  local recipe = depth > 0 and prototypes.recipe[item]
  for _, ingredient in ipairs(recipe and recipe.ingredients or {}) do
    if depth == math.huge or ingredient.type ~= "fluid" then
      M.parts_of(ingredient.name, depth - 1, out)
    end
  end
  return out
end

return M

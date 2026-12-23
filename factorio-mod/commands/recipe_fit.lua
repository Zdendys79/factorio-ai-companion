-- AI Companion -- the mod's one reading of a recipe prototype: whether it belongs to a set of
-- crafting categories (Factorio 2.1: LuaRecipePrototype.categories, an array of names -- the
-- prototype has no `category`, and reading a field it lacks raises; a machine prototype's
-- crafting_categories is a {name = true} dictionary) and whether it makes an item.
--
--   in_categories(recipe, cats, default) -> boolean
--   makes(recipe, item) -> boolean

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

return M

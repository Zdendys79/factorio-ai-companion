-- AI Companion -- the mod's one reading of a recipe: which one a machine works by, whether it belongs
-- to a set of crafting categories (Factorio 2.1: LuaRecipePrototype.categories, an array of names --
-- the prototype has no `category`, and reading a field it lacks raises; a machine prototype's
-- crafting_categories is a {name = true} dictionary), whether it makes an item and how many, and
-- what an item is made of.
--
--   of_machine(e) -> the recipe crafting machine `e` works or, a furnace, last worked, or nil
--   in_categories(recipe, cats, default) -> boolean
--   hand_craftable(recipe) -> whether she crafts it by hand
--   makes(recipe, item) -> boolean
--   yield_of(recipe, item) -> the count of `item` one craft gives
--   parts_of(item, out) -> what `item` is made of

local M = {}

local HAND_CATEGORIES = { ["crafting"] = true, ["hand-crafting"] = true }

-- The recipe the crafting machine `e` works by (LuaRecipe), else the one a furnace worked last (its
-- prototype: an idle furnace has no recipe set, only previous_recipe, whose `name` is the prototype
-- or its name), or nil.
function M.of_machine(e)
  local recipe = e.get_recipe()
  if recipe or e.type ~= "furnace" then
    return recipe
  end
  local last = e.previous_recipe
  local named = last and last.name
  return type(named) == "string" and prototypes.recipe[named] or named
end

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

function M.hand_craftable(recipe)
  return M.in_categories(recipe, HAND_CATEGORIES, { "crafting" })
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
-- recipes of the items' own names: the whole tree, its fluids and what those are made of with it.
function M.parts_of(item, out)
  out = out or {}
  if out[item] then
    return out
  end
  out[item] = true
  local recipe = prototypes.recipe[item]
  for _, ingredient in ipairs(recipe and recipe.ingredients or {}) do
    M.parts_of(ingredient.name, out)
  end
  return out
end

return M

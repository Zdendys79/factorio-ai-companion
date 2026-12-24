-- What a furnace smelts, told by the controller (commands/upkeep_feed_need.lua; factorio-ai
-- docs/mod_upkeep_supply.md A).
--
-- Why: a furnace that never ran knows no recipe of its own, so the feed upkeep could not tell what a
-- fresh one is to get.
-- What: /fac_upkeep_feed <id> <x> <y> <recipe> registers the recipe, kept by the furnace's unit number
-- with its surface -- a furnace replaced at the spot does not inherit it, a visit to another surface
-- keeps it --, one word for every companion, until the furnace is gone (its surface's feed scan).
local base_map = require("commands.base_map")
local Fit = require("commands.recipe_fit")
local pos_key = require("commands.map_keys").pos_key

local M = {}

-- the word an older version's save holds for a furnace whose hand feeding a belt had ended for good
local BELT_ENDED = "own"

function M.init()
  -- storage.upkeep.feed_regs = {[unit number] = {recipe = its name, surface = index, at = "x,y"}}
  storage.upkeep = storage.upkeep or {}
  storage.upkeep.feed_regs = storage.upkeep.feed_regs or {}
  return storage.upkeep.feed_regs
end

-- The recipe name registered for the furnace `e`, or nil.
function M.get(e)
  local regs = storage.upkeep and storage.upkeep.feed_regs
  local reg = regs and e.unit_number and regs[e.unit_number]
  return reg and reg.recipe or nil
end

-- Whether an older version's save says that a belt ended the hand feeding of the furnace `e` for good
-- (P4): its feed scan carries that over into its own marks (upkeep_feed_need) before prune drops it.
function M.belt_ended(e)
  return M.get(e) == BELT_ENDED
end

-- The one item ingredient of a recipe, or nil.
local function item_input(recipe)
  for _, ing in pairs(recipe.ingredients) do
    if ing.type == "item" then
      return ing.name
    end
  end
  return nil
end

-- Whether `recipe` is one the furnace `e` smelts: an item ingredient, a crafting
-- category of the furnace (2.1: LuaRecipePrototype.categories, an array of names; the
-- entity prototype's crafting_categories a {name = true} dictionary).
local function smeltable(e, recipe)
  if not item_input(recipe) then
    return false
  end
  return Fit.in_categories(recipe, e.prototype.crafting_categories or {})
end

-- The furnace of her force nearest (x, y) within 1 tile, or nil.
local function furnace_at(c, x, y)
  return base_map.nearest(c.entity.surface, { x = x, y = y }, 1, "furnace", c.entity.force)
end

-- Register the furnace at (x, y) -- the nearest of her force within 1 tile, by its own
-- position (a tile centre given for a 2x2 furnace matches) -- with the recipe named `recipe`. One the
-- furnace cannot smelt is refused.
-- @return table {registered = true, at} or {error}
function M.register(c, x, y, recipe)
  local proto = prototypes.recipe[recipe]
  if not proto then
    return { error = "unknown recipe " .. recipe }
  end
  local best = furnace_at(c, x, y)
  if not best then
    return { error = string.format("no furnace at %.1f,%.1f", x, y) }
  end
  local at = pos_key(best.position)
  if not smeltable(best, proto) then
    return { error = "the " .. best.name .. " at " .. at .. " does not smelt " .. recipe }
  end
  if not best.unit_number then
    return { error = "the " .. best.name .. " at " .. at .. " has no unit number" }
  end
  M.init()[best.unit_number] = { recipe = recipe, surface = best.surface.index, at = at }
  return { registered = true, at = at }
end

-- Drop the registrations of `surface_index` whose furnace is gone (`present` holds the unit numbers its
-- scan saw) or that name no recipe of the game (a mod's removed; an older version's words). Another
-- surface's wait for its own scan, which reads them first.
function M.prune(surface_index, present)
  local regs = M.init()
  for unit, reg in pairs(regs) do
    local kept = present[unit] and reg.recipe and prototypes.recipe[reg.recipe]
    if reg.surface == surface_index and not kept then
      regs[unit] = nil
    end
  end
end

return M

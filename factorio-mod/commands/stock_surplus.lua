-- What a stock craft may use (the option `stock` of an ensure_item step: upkeep_carry's top-up of
-- the parts she makes ahead; factorio-ai P3, P8).
--
-- Why: parts are made ahead only from a surplus of raw material (Zdendys's words under P8) and
-- her stock never takes what a build needs. The mod does not know the builds the controller
-- will queue next, so a stock craft uses only an ingredient that is available -- one whose raw
-- inputs a production makes or she fells -- and only what she holds beyond one stack of it (her
-- working stock, P8; what other tasks reserved is already out of what she holds). Of a material
-- that is not available -- the opening's plates, which come only from salvage and hand smelting
-- -- none is used: it belongs to the builds.
-- What:
-- - hand_craftable(recipe): whether a recipe prototype is one she crafts by hand;
-- - available(cid, c, item): wood (she fells it, P8); a raw material a drill mines
--   (supply_stores.drill_mines); a made item a furnace or an assembler of her force has made by
--   a recipe of it whose item ingredients are available, or a hand-craftable item whose
--   ingredients all are -- judged down to the raw inputs, kept for her pass (new_pass);
-- - new_pass(cid): her judgements dropped (upkeep_carry's scan, once a pass);
-- - surplus_of(cid, c, item, held): what she holds of an available item beyond one stack of it;
-- - plan(cid, c, need, held, recipe, craft_count): the stock craft of `need` -- how many of the
--   `craft_count` crafts her surplus makes now, and when it makes none the deeper stock need to
--   push (an available hand-craftable ingredient, asked for only what the crafts miss of it,
--   once a need; what she then makes of it is the need's to use) or nil.
local base_map = require("commands.base_map")
local Stores = require("commands.supply_stores")
local FeedNeed = require("commands.upkeep_feed_need")

local M = {}

local MAKERS = { "furnace", "assembling-machine" }
local HAND_CRAFTABLE_CATEGORIES = { ["crafting"] = true, ["hand-crafting"] = true }

-- (module header)
function M.hand_craftable(recipe)
  for _, category in ipairs(recipe.categories or { "crafting" }) do
    if HAND_CRAFTABLE_CATEGORIES[category] then
      return true
    end
  end
  return false
end

-- storage.stock_surplus = {[cid] = {[item] = available}}, dropped at her pass
local function book(cid)
  storage.stock_surplus = storage.stock_surplus or {}
  storage.stock_surplus[cid] = storage.stock_surplus[cid] or {}
  return storage.stock_surplus[cid]
end

function M.new_pass(cid)
  if storage.stock_surplus then
    storage.stock_surplus[cid] = nil
  end
end

-- The recipe a machine works by (a furnace's from upkeep_feed_need.recipe_of: it keeps its last
-- one), or nil.
local function recipe_of(e)
  if e.type == "furnace" then
    return FeedNeed.recipe_of(e) or nil
  end
  return e.get_recipe()
end

-- Whether `recipe` has `item` among its products.
local function makes(recipe, item)
  for _, product in pairs(recipe.products) do
    if product.name == item then
      return true
    end
  end
  return false
end

local judge

-- Whether every item ingredient of `recipe` is available (`seen`: the items on the way down).
local function inputs_available(cid, c, recipe, seen)
  for _, ing in pairs(recipe.ingredients) do
    if ing.type == "item" and not judge(cid, c, ing.name, seen) then
      return false
    end
  end
  return true
end

-- Whether a machine of her force that made something works by a recipe of `item` whose inputs
-- are available.
local function machine_makes(cid, c, item, seen)
  local mine = { surface = c.entity.surface, force = c.entity.force, type = MAKERS }
  for _, e in ipairs(base_map.find(mine)) do
    local recipe = e.valid and e.products_finished > 0 and recipe_of(e)
    if recipe and makes(recipe, item) and inputs_available(cid, c, recipe, seen) then
      return true
    end
  end
  return false
end

-- (available, uncached; `seen` guards a recipe loop)
judge = function(cid, c, item, seen)
  local proto = prototypes.recipe[item]
  if not proto then
    return item == "wood" or Stores.drill_mines(cid, c, item) == true
  end
  if seen[item] then
    return false
  end
  seen[item] = true
  local yes = machine_makes(cid, c, item, seen)
    or (M.hand_craftable(proto) and inputs_available(cid, c, proto, seen))
  seen[item] = nil
  return yes
end

-- (module header)
function M.available(cid, c, item)
  local known = book(cid)
  if known[item] == nil then
    known[item] = judge(cid, c, item, {})
  end
  return known[item]
end

-- (module header) What she holds of `item` beyond one stack of it when it is available, else 0.
function M.surplus_of(cid, c, item, held)
  if not M.available(cid, c, item) then
    return 0
  end
  return math.max(0, held(item) - prototypes.item[item].stack_size)
end

-- What the stock craft of `need` may use of `item`: its surplus (surplus_of), and at least what
-- she made of it for this need (an ingredient pushed for it: what she holds above what she held
-- at the push).
local function allowance(cid, c, need, item, held)
  local surplus = M.surplus_of(cid, c, item, held)
  local before = need.pushed and need.pushed[item]
  if before then
    return math.max(surplus, held(item) - before)
  end
  return surplus
end

-- (module header) Returns the crafts her surplus makes now, and with none the need to push.
function M.plan(cid, c, need, held, recipe, craft_count)
  local crafts, short, short_surplus = craft_count, nil, 0
  for _, ing in ipairs(recipe.ingredients) do
    local surplus = allowance(cid, c, need, ing.name, held)
    local makes_now = math.floor(surplus / ing.amount)
    if makes_now < crafts then
      crafts, short, short_surplus = makes_now, ing, surplus
    end
  end
  if crafts > 0 or not short then
    return crafts, nil
  end
  local proto = prototypes.recipe[short.name]
  need.pushed = need.pushed or {}
  if need.pushed[short.name] or not (proto and M.hand_craftable(proto)) then
    return 0, nil
  end
  if not M.available(cid, c, short.name) then
    return 0, nil
  end
  need.pushed[short.name] = held(short.name)
  local missing = craft_count * short.amount - short_surplus
  return 0, { item = short.name, count = held(short.name) + missing, stock = true }
end

return M

-- AI Companion -- whether our makers make an item now (factorio-ai P3: she never smelts,
-- furnaces do). The ensure_item smelt wait's question (task_pool_ensure_item): a wait for a plate
-- nothing makes holds her helper for its whole bound for nothing, and what it waited for -- a
-- turret's magazines -- never comes.
--
-- Measured, as the base judges a dead plate (factorio-ai plate_down.py, docs/combat.md): the
-- force made some of `item` within the last minute by its production statistics, or a crafting
-- machine of ours (a furnace, or an assembling machine: a foundry casting plates) crafts it now
-- with fuel or power (a furnace's last ore already in its craft), or a furnace holds, so, an
-- ingredient a recipe of its own crafting categories makes `item` from -- a recycling of the
-- item itself none (fed by hand: the rebuild bootstrap's and the opening's first furnace, before
-- its first plate) --, or a drill of ours running on such an ingredient, or an inserter with one in
-- hand, puts it in (a unit just built, before its first ore). No other feed is guessed: a belt may
-- bring nothing.
--
--   working(force, surface, item) -> boolean
--   loaded(furnace, item) -> whether it holds an ingredient it makes `item` from, fuel or none
--   ores_of(force, surface, items) -> {[name] = true}: what our furnaces there make the items from

local base_map = require("commands.base_map")
local Fit = require("commands.recipe_fit")
local kinds = require("commands.entity_kinds")
local links = require("commands.machine_links")
local Feeds = require("commands.upkeep_feeds")

local M = {}

-- furnace prototype name -> item -> the set of item ingredients it makes the item from (the
-- prototypes are fixed while the game runs)
local inputs_cache = {}

-- The item ingredients of the recipes of furnace `e`'s crafting categories that make `item` --
-- a recipe that takes the item itself (a recycling) makes none of it.
local function inputs_of(e, item)
  local name = e.name
  inputs_cache[name] = inputs_cache[name] or {}
  if inputs_cache[name][item] then
    return inputs_cache[name][item]
  end
  local cats, inputs = e.prototype.crafting_categories or {}, {}
  for _, recipe in pairs(prototypes.recipe) do
    if Fit.makes(recipe, item) and Fit.in_categories(recipe, cats) then
      local found = {}
      for _, ing in pairs(recipe.ingredients) do
        if ing.type == "item" then
          found[ing.name] = true
        end
      end
      if not found[item] then
        for ingredient in pairs(found) do
          inputs[ingredient] = true
        end
      end
    end
  end
  inputs_cache[name][item] = inputs
  return inputs
end

-- Whether `input` holds an ingredient furnace `e` makes `item` from.
local function holds_ore(e, input, item)
  for name in pairs(inputs_of(e, item)) do
    if input.get_item_count(name) > 0 then
      return true
    end
  end
  return false
end

-- Whether the force made some of `item` on `surface` within the last minute.
local function made_lately(force, surface, item)
  local stats = force.get_item_production_statistics(surface)
  local made = stats.get_flow_count({
    name = item,
    category = "input",
    precision_index = defines.flow_precision_index.one_minute,
    count = true,
  })
  return made > 0
end

-- Whether machine `e` has fuel or power to craft now (a burner with fuel burning or in its slot).
local function powered(e)
  local s = defines.entity_status
  if e.status == s.no_fuel or e.status == s.no_power then
    return false
  end
  local burner = e.burner
  return not burner or burner.currently_burning ~= nil or not burner.inventory.is_empty()
end

-- Whether crafting machine `e` crafts `item` now: its recipe makes it and a craft is under way.
local function crafting(e, item)
  local recipe = e.get_recipe()
  return recipe ~= nil and e.is_crafting() and Fit.makes(recipe, item)
end

-- Whether furnace `e` holds an ingredient it makes `item` from.
function M.loaded(e, item)
  local input = e.get_inventory(defines.inventory.crafter_input)
  return input ~= nil and holds_ore(e, input, item)
end

-- Whether `server`, a drill or an inserter, runs and brings the item `name`: its ore, what it has in hand.
local function brings(server, name)
  local s = defines.entity_status
  if server.status ~= s.working and server.status ~= s.low_power then
    return false
  end
  if server.type == "mining-drill" then
    return Feeds.mines_item(server, name)
  end
  local held = server.held_stack
  return held.valid_for_read and held.name == name
end

-- Whether a running drill or inserter puts an ingredient furnace `e` makes `item` from into it.
local function is_fed(e, item)
  for _, server in ipairs(links.into(e)) do
    for name in pairs(inputs_of(e, item)) do
      if brings(server, name) then
        return true
      end
    end
  end
  return false
end

function M.ores_of(force, surface, items)
  local ores = {}
  for _, furnace in ipairs(base_map.find { surface = surface, force = force, type = "furnace" }) do
    for _, item in ipairs(items) do
      for name in pairs(inputs_of(furnace, item)) do
        ores[name] = true
      end
    end
  end
  return ores
end

-- Whether furnace `e` has, or is getting, an ingredient it makes `item` from.
local function smelts(e, item)
  return e.type == "furnace" and (M.loaded(e, item) or is_fed(e, item))
end

-- Whether a crafting machine of `force` on `surface`, with fuel or power, crafts `item` now or
-- (a furnace) has what it makes `item` from (smelts).
local function machine_making(force, surface, item)
  local machines = { surface = surface, force = force, type = kinds.MAKERS }
  for _, e in ipairs(base_map.find(machines)) do
    if powered(e) and (crafting(e, item) or smelts(e, item)) then
      return true
    end
  end
  return false
end

-- Whether our makers make `item` now (module header).
function M.working(force, surface, item)
  return made_lately(force, surface, item) or machine_making(force, surface, item)
end

return M

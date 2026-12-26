-- What her fuel upkeep gets by hand while no drill of coal can be had (commands/upkeep_fetch.lua), or while
-- the base is dark (commands/upkeep_dark_fuel.lua): wood for the burners that take it, or the coal itself
-- (factorio-ai docs/game_principles.md P3, P4).
--
-- Why: a tree gives a coal's heat in a quarter of the time coal is mined in, but it may stand farther away
-- than that saves her: the burners wait for the sooner of the two.
-- What: soonest(c, coal, count, no_wood): the item that gives the heat of `count` of the item `coal` by hand
-- soonest, its count and the ticks until she has it (walk and work); nil: neither a tree nor coal is seen.
-- step(c, coal, count, short, no_wood): the steps that get the heat of `count` of the item `coal`, and
-- the coal it is worth. `short`: the needs (upkeep_batch.short_entry); `no_wood`: a felling failed lately.
-- - wood while a burner of `short` takes it (takes_wood), a tree is to be had and its walk and felling take
--   no longer than those of the same heat at the nearest coal, or no coal is seen;
-- - the step is an ensure_item of the nearest patch or trees: no_pull -- no chest near her is emptied first
--   -- and raw -- its target counts all she holds, so reservations made while she mines do not move it.
local base_map = require("commands.base_map")
local body_speed = require("commands.body_speed")
local hold_refusal = require("commands.task_pool_hold_refusal")
local nearest = require("commands.nearest")
local u = require("commands.init")
local wood_pick = require("commands.task_pool_wood_pick")

local M = {}

local WOOD = "wood"

-- The step of getting `count` more of `item` by hand than she holds.
local function gathering(c, item, count)
  local held = c.entity.get_main_inventory().get_item_count(item)
  return { { type = "ensure_item", item = item, count = held + count, no_pull = true, raw = true } }
end

-- What the needs `short` whose burners take wood want, in coal.
local function wood_takers(short)
  local want = 0
  for _, n in ipairs(short) do
    want = want + (n.takes_wood and n.want or 0)
  end
  return want
end

-- The coal nearest to her that she may mine: no building stands on it, no danger lies round it; nil: none
-- seen.
local function coal_ground(c, coal)
  local surface = c.entity.surface
  return nearest.nearest_entity(surface, c.entity.position, { name = coal }, function(e)
    return not (hold_refusal.point_danger(surface.index, e.position)
      or base_map.covers_tile(surface, e.position))
  end)
end

-- The ticks she (`e`, her body) takes to walk to `target` and mine `times` like it.
local function ticks_for(e, target, times)
  local speed = e.prototype.mining_speed
    * (1 + e.force.manual_mining_speed_modifier + (e.character_mining_speed_modifier or 0))
  local mining = target.prototype.mineable_properties.mining_time * 60 / speed
  return u.distance(e.position, target.position) / body_speed.run_speed(e) + times * mining
end

function M.soonest(c, coal, count, no_wood)
  local wood = math.ceil(count * prototypes.item[coal].fuel_value / prototypes.item[WOOD].fuel_value)
  local tree = not no_wood and wood_pick.nearest_tree(c, { ctx = { wood_tried = {} } })
  local ground = coal_ground(c, coal)
  local felling = tree and ticks_for(c.entity, tree, math.ceil(wood / wood_pick.tree_wood(tree)))
  local mining = ground and ticks_for(c.entity, ground, count)
  if felling and (not mining or felling <= mining) then
    return WOOD, wood, felling
  end
  if mining then
    return coal, count, mining
  end
  return nil
end

function M.step(c, coal, count, short, no_wood)
  local for_wood = math.min(count, wood_takers(short))
  if for_wood >= 1 then
    local item, wood = M.soonest(c, coal, for_wood, no_wood)
    if item == WOOD then
      return gathering(c, WOOD, wood), for_wood
    end
  end
  return gathering(c, coal, count), count
end

return M

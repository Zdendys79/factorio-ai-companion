-- What of a clearing's nest stands, and what its members go at now (factorio-ai docs/combat.md 3.5; P28) --
-- for commands/nest_fight.lua, which re-exports it.
--
-- Why: one shared target at a time kills each structure soonest, so every member reads the same stage.
-- What:
-- - home_of(order): where the members come back to: the backline's home, else the gather point;
-- - lured(order): the one answer to whether the lure is on: the units it goes for (nest_lure.lurable), or
--   nil. It opens the fight at a worm that its guns do not kill on the move (nest_technique: no "circle"),
--   from a backline; once over -- no unit of the nest's area (nest_gather.nest_area) to lure, or nest_lure
--   ended it -- it stays so (order.lure_over): a unit bred or drawn out later called the group back from the
--   worm;
-- - stage(order): "units" while the lure is on, else "worms" while a worm stands, else "spawners"; nil once
--   none; rushes(order): whether the group goes at what stands with no lure before it;
-- - target(order, e): the stage's shared target ({entity, distance} from her body `e`), or nil;
-- - left(order): its structures standing; worm_bodies(order): the bodies of its worms standing, nearest its
--   home first; structures(order): those of all its structures standing;
-- - units_of(order): the live units in the nest's area that stand in sight (seen_map.seen_units);
-- - at_home(order, e, group): whether every unit of `group` (combat_threat.read) stands within a
--   spawner's keep-off of the order for her body `e` (combat_threat.structure_reach: its call for
--   help, its units' gathering radius plus sight) -- a camp order's: within the camp's radius of
--   its centre -- the nest's (the camp's) own units, not roused by her.
local u = require("commands.init")
local gathering = require("commands.nest_gather")
local lures = require("commands.nest_lure")
local nest_book = require("commands.nest_book")
local seen_map = require("commands.seen_map")
local threat = require("commands.combat_threat")

local M = {}

function M.home_of(order)
  return order.backline and order.backline.home or order.gather
end

-- The order's worms and spawners standing (the dead dropped from order.units), each list nearest
-- `from` first.
local function standing(order, from)
  local worms, spawners = {}, {}
  for unit in pairs(order.units) do
    local part = nest_book.entity_of(unit)
    if part and part.valid then
      local list = part.type == "turret" and worms or spawners
      list[#list + 1] = { entity = part, distance = u.distance(from, part.position) }
    else
      order.units[unit] = nil
    end
  end
  local function nearest(a, b)
    if a.distance ~= b.distance then
      return a.distance < b.distance
    end
    return a.entity.unit_number < b.entity.unit_number
  end
  table.sort(worms, nearest)
  table.sort(spawners, nearest)
  return worms, spawners
end

function M.units_of(order)
  local area = gathering.nest_area(order.parts, order.x, order.y)
  return seen_map.seen_units(game.surfaces[order.si], { x = area.x, y = area.y }, area.radius)
end

function M.at_home(order, e, group)
  local camp = order.camp
  local spawners = camp and { { x = camp.x, y = camp.y, radius = camp.radius } } or {}
  for _, rec in ipairs(order.parts) do
    spawners[#spawners + 1] = rec.type == "unit-spawner" and rec or nil
  end
  for _, one in ipairs(group.units) do
    local p = one.entity.position
    local home = false
    for _, rec in ipairs(spawners) do
      home = home or u.distance(p, rec) <= (rec.radius or threat.structure_reach(rec.name, e))
    end
    if not home then
      return false
    end
  end
  return #group.units > 0
end

function M.left(order)
  return #M.structures(order)
end

-- Whether the worms of `order` fall to the guns on the move (nest_technique).
local function on_the_move(order)
  return order.technique ~= nil and order.technique.kind == "circle"
end

function M.lured(order)
  if order.lure_over or on_the_move(order) or not order.backline then
    return nil
  end
  local worms = M.worm_bodies(order)
  if not worms[1] then
    return nil
  end
  local found = lures.lurable(order, M.units_of(order), worms)
  order.lure_over = found ~= nil and not found[1] or nil
  return found and found[1] and found or nil
end

function M.stage(order)
  local worms, spawners = standing(order, M.home_of(order))
  if not worms[1] then
    return spawners[1] and "spawners" or nil
  end
  return M.lured(order) and "units" or "worms"
end

function M.rushes(order)
  local stage = M.stage(order)
  return stage ~= nil and stage ~= "units"
end

function M.target(order, e)
  local worms, spawners = standing(order, M.home_of(order))
  local first = worms[1] or spawners[1]
  if not first then
    return nil
  end
  return { entity = first.entity, distance = u.distance(e.position, first.entity.position) }
end

-- The entities of the `lists` of standing.
local function bodies_of(...)
  local bodies = {}
  for _, list in ipairs({ ... }) do
    for _, part in ipairs(list) do
      bodies[#bodies + 1] = part.entity
    end
  end
  return bodies
end

function M.worm_bodies(order)
  return bodies_of((standing(order, M.home_of(order))))
end

function M.structures(order)
  return bodies_of(standing(order, M.home_of(order)))
end

return M

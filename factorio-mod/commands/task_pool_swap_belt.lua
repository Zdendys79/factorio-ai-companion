-- AI Companion -- the task pool's "swap_belt" step: a mall cell's side chest swapped for the
-- last tile of the belt that replaces it (factorio-ai P27, Zdendys's answer 5: a side chest only
-- while no line makes its material; then a belt from the side).
--
-- Why: the cell must never be left without supply. Python lays the belt's route from the line up
-- to the tile beside the chest first; this one step then picks the chest up and puts the belt's
-- last tile on its spot, so the cell's supply inserter goes from the chest to the belt at once.
--
-- {type="swap_belt", x=, y=, belt=NAME, dir=0..3}: the chest of her force on (x, y) (any kind:
-- wooden, iron or steel -- P5 upgrades it) is picked up with real mining time (the "remove"
-- pick-up, task_pool_remove.lua: its contents and the chest go into her inventory); then the
-- belt NAME is placed on its spot facing `dir` (north, east, south, west) from her inventory.
-- When the belt cannot stand there, the chest is put back on its spot with the contents it held
-- and its role (chest_roles), and the step fails with the reason. Nothing is touched when she
-- holds no belt or the chest is not there.
local targeting = require("commands.task_pool_targeting")
local ledger = require("commands.task_pool_ledger")
local pickup = require("commands.task_pool_remove")
local chest_roles = require("commands.chest_roles")
local base_map = require("commands.base_map")
local rail_parts = require("commands.rail_parts")
local u = require("commands.init")

local M = {}

-- a step's dir 0-3 as the engine's direction
local DIRS = { "north", "east", "south", "west" }
-- how far a chest's centre may lie from the step's position to be the one meant
local SAME_SPOT = 0.15

-- The chest of her force standing on `pos` -- the nearest, never the first match -- or nil (a
-- player's build is never taken: P6).
local function chest_on(surf, force, pos)
  local found = surf.find_entities_filtered { type = "container", position = pos, force = force }
  local chest, best = nil, math.huge
  for _, e in pairs(found) do
    local d = u.distance(e.position, pos)
    if e.valid and d <= SAME_SPOT and d < best and e.last_user == nil then
      chest, best = e, d
    end
  end
  return chest
end

-- What the chest holds and its role, kept for its putting back.
local function snapshot(chest)
  local r = chest_roles.get(chest)
  return {
    name = chest.name,
    contents = chest.get_inventory(defines.inventory.chest).get_contents(),
    role = r and { role = r.role, item = r.item, at = r.at } or nil,
  }
end

-- The chest put back on `pos` from her inventory with its contents and role; true when it
-- stands again (a part not put back is logged).
local function put_back(c, pos, saved)
  local surf, force, inv = c.entity.surface, c.entity.force, c.entity.get_main_inventory()
  if not saved then
    u.log_error("swap_belt: what the chest held was not kept -- nothing put back", "task_pool")
    return false
  end
  if inv.get_item_count(saved.name) < 1 then
    u.log_error("swap_belt: the " .. saved.name .. " to put back is not in her inventory", "task_pool")
    return false
  end
  local ok, chest = pcall(surf.create_entity, { name = saved.name, position = pos, force = force })
  if not (ok and chest and chest.valid) then
    u.log_error("swap_belt: the " .. saved.name .. " could not be put back: " .. tostring(chest), "task_pool")
    return false
  end
  inv.remove { name = saved.name, count = 1 }
  base_map.add(chest)
  for _, it in pairs(saved.contents) do
    local stack = { name = it.name, count = it.count, quality = it.quality }
    local moved = inv.remove(stack)
    if moved > 0 then
      stack.count = moved
      local put = chest.insert(stack)
      if put < moved then
        local left = (moved - put) .. " " .. it.name
        u.log_error("swap_belt: " .. left .. " not put back into the chest", "task_pool")
        inv.insert { name = it.name, count = moved - put, quality = it.quality }
      end
    end
  end
  if saved.role then
    local _, err = chest_roles.set(chest, saved.role.role, saved.role.item, saved.role.at)
    if err then
      u.log_error("swap_belt: the chest's role not put back: " .. tostring(err), "task_pool")
    end
  end
  return true
end

-- The belt placed on `pos` once the chest is gone: ok, err.
local function place_belt(c, t, step, pos)
  local surf, force = c.entity.surface, c.entity.force
  local dir = defines.direction[DIRS[step.dir + 1]]
  local spec = { name = step.belt, position = pos, direction = dir, force = force }
  if not surf.can_place_entity(spec) then
    return false, "swap_belt: the " .. step.belt .. " cannot stand on the chest's spot"
  end
  local ok, belt = pcall(surf.create_entity, spec)
  if not (ok and belt and belt.valid) then
    u.log_error("swap_belt: create_entity " .. step.belt .. " failed: " .. tostring(belt), "task_pool")
    return false, "swap_belt: the " .. step.belt .. " was not built"
  end
  c.entity.remove_item { name = step.belt, count = 1 }
  base_map.add(belt)
  ledger.consume(t, step.belt, 1)
  t.placed = t.placed or {}
  t.placed[#t.placed + 1] = rail_parts.record(step.belt, belt.position, dir)
  return true, nil
end

-- The pick-up's end: the belt placed, or the chest put back. ok, err.
local function finish(c, active, t, step, pos)
  local res, saved = active.remove_result, active.swap_saved
  active.remove_result, active.swap_saved = nil, nil
  if not res.ok then
    return false, "swap_belt: the chest not picked up: " .. tostring(res.err)
  end
  local ok, err = place_belt(c, t, step, pos)
  if ok then
    return true, nil
  end
  local back = put_back(c, pos, saved) and "the chest put back" or "the chest NOT put back"
  return false, err .. " -- " .. back
end

-- The step: begun (the chest's pick-up) or, the pick-up ended, finished. ok, err.
function M.run(c, active, t, step)
  local pos = targeting.step_target_pos(t, step)
  if not pos then
    return false, "swap_belt: no target position resolved"
  end
  if active.remove_result then
    return finish(c, active, t, step, pos)
  end
  if not (DIRS[(step.dir or -1) + 1] and prototypes.entity[step.belt or ""]) then
    return false, "swap_belt: a belt and a dir 0-3 are needed"
  end
  if c.entity.get_item_count(step.belt) < 1 then
    return false, "swap_belt: no " .. step.belt .. " in her inventory"
  end
  local chest = chest_on(c.entity.surface, c.entity.force, pos)
  if not chest then
    return false, "Not found: no chest of hers on the spot"
  end
  active.swap_saved = snapshot(chest)
  pickup.begin(c, active, chest)
  return true, nil
end

return M

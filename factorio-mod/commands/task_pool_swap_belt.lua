-- AI Companion -- the task pool's "swap_belt" step: a mall cell's side chest swapped for the
-- last tile of the belt that replaces it (factorio-ai P27, Zdendys's answer 5: a side chest only
-- while no line makes its material; then a belt from the side).
--
-- Why: the cell must never be left without supply. Python lays the belt's route from the line up
-- to the tile beside the chest first; this one step then picks the chest up and puts the belt's
-- last tile on its spot, so the cell's supply inserter goes from the chest to the belt at once.
--
-- {type="swap_belt", x=, y=, belt=NAME, dir=0..3}: the chest of her force on (x, y) (any kind:
-- wooden, iron or steel -- P5 upgrades it --, or a logistic one) is picked up with real mining time
-- (the "remove" pick-up, task_pool_remove.lua: its contents and the chest go into her inventory); then the
-- belt NAME is placed on its spot facing `dir` (north, east, south, west) from her inventory.
-- When the belt cannot stand there, the chest is put back on its spot with the contents it held
-- and its role and feed mark (chest_roles), and the step fails with the reason. Nothing is touched when she
-- holds no belt or the chest is not there.
local targeting = require("commands.task_pool_targeting")
local ledger = require("commands.task_pool_ledger")
local pickup = require("commands.task_pool_remove")
local chest_roles = require("commands.chest_roles")
local give_back = require("commands.give_back")
local base_map = require("commands.base_map")
local entity_at = require("commands.entity_at")
local piece_place = require("commands.piece_place")
local u = require("commands.init")
local kinds = require("commands.entity_kinds")

local M = {}

-- a step's dir 0-3 as the engine's direction
local DIRS = { "north", "east", "south", "west" }
-- how far a chest's centre may lie from the step's position to be the one meant
local SAME_SPOT = 0.15

-- The chest of her force standing on `pos` -- the nearest, never the first match -- or nil (what is
-- kept, a player's build above all, is never taken: P6).
local function chest_on(surf, force, pos)
  return base_map.nearest(surf, pos, SAME_SPOT, kinds.CHESTS, force, function(chest)
    return not entity_at.kept(chest)
  end)
end

-- What the chest holds and its role, kept for its putting back.
local function snapshot(chest)
  return {
    name = chest.name,
    contents = chest.get_inventory(defines.inventory.chest).get_contents(),
    role = chest_roles.words_of(chest),
  }
end

-- The items `it` {name, count, quality} the chest held, from her inventory back into it; what did not go
-- back is told: gone from her inventory meanwhile, or no room in the chest (she keeps it).
local function refill(c, chest, it)
  local stack = { name = it.name, count = it.count, quality = it.quality }
  local held = c.entity.get_main_inventory().remove(stack)
  local put = 0
  if held > 0 then
    stack.count = held
    put = chest.insert(stack)
  end
  if put < it.count then
    local text = "swap_belt: %d of the chest's %d %s not put back into it (she still held %d)"
    u.log_error(string.format(text, it.count - put, it.count, it.name, held), "task_pool")
  end
  if put < held then
    stack.count = held - put
    give_back.give(c.entity, stack, chest.position, "task_pool")
  end
end

-- The chest put back on `pos` from her inventory with its contents and role; true when it
-- stands again (a part not put back is logged).
local function put_back(c, pos, saved)
  if not saved then
    u.log_error("swap_belt: what the chest held was not kept -- nothing put back", "task_pool")
    return false
  end
  local spec = { name = saved.name, position = pos }
  local chest, why = piece_place.put_back(c.entity, spec, saved.name, 1)
  if not chest then
    u.log_error("swap_belt: the " .. saved.name .. " could not be put back: " .. why, "task_pool")
    return false
  end
  for _, it in pairs(saved.contents) do
    refill(c, chest, it)
  end
  if saved.role then
    local _, err = chest_roles.apply(chest, saved.role)
    if err then
      u.log_error("swap_belt: the chest's role not put back: " .. tostring(err), "task_pool")
    end
  end
  return true
end

-- The belt placed on `pos` once the chest is gone: ok, err, its cause (step_cause.lua).
local function place_belt(c, t, step, pos)
  local spec = { name = step.belt, position = pos, direction = defines.direction[DIRS[step.dir + 1]] }
  local belt, why, cause = piece_place.put(c.entity, spec, step.belt, 1)
  if not belt then
    return false, "swap_belt: " .. why, cause
  end
  ledger.put_down(t, belt)
  return true, nil
end

-- The pick-up's end: the belt placed, or the chest put back. ok, err, its cause.
local function finish(c, active, t, step, pos)
  local res, saved = active.remove_result, active.swap_saved
  active.remove_result, active.swap_saved = nil, nil
  if not res.ok then
    return false, "swap_belt: the chest not picked up: " .. tostring(res.err), res.cause
  end
  local ok, err, cause = place_belt(c, t, step, pos)
  if ok then
    return true, nil
  end
  local back = put_back(c, pos, saved) and "the chest put back" or "the chest NOT put back"
  return false, err .. " -- " .. back, cause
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
  if c.entity.get_main_inventory().get_item_count(step.belt) < 1 then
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

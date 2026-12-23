-- AI Companion -- the task pool's "replace" step: a building upgraded in place to its
-- next tier (factorio-ai docs/science_scaling.md, the pack assemblers' tier upgrade;
-- milestones_design.md "Upgrades": Zdendys -- a milestone is replaced by its better
-- variant).
--
-- {type="replace", x=, y=, entity=NEW, old=OLD}: the OLD building of her force nearest
-- (x, y) within REPLACE_RADIUS is fast-replaced by NEW from her inventory, as a player
-- would -- LuaSurface.create_entity{fast_replace=true, character=her}. Live probe
-- (factorio-ai scripts/probe_fast_replace_2026_11_17.py, 2.1): the recipe and the
-- machine's contents stay, the OLD building comes back into her inventory -- and the NEW
-- item is NOT taken from it by the engine, so the step takes it before the build (never a free
-- build: a replaced building cannot be put back) and hands it back when the engine refuses.
-- The NEW building must share OLD's fast-replaceable group (checked). A chest's role
-- (chest_roles: kept by unit number, so the engine's replace would drop it) goes over to the
-- NEW chest (factorio-ai P5, P9: a wooden chest upgraded to an iron or steel one keeps its job).

local u = require("commands.init")
local targeting = require("commands.task_pool_targeting")
local ledger = require("commands.task_pool_ledger")
local replace_check = require("commands.replace_check")
local rail_parts = require("commands.rail_parts")
local entity_at = require("commands.entity_at")
local chest_roles = require("commands.chest_roles")
local base_map = require("commands.base_map")
local piece_place = require("commands.piece_place")

local M = {}

-- the OLD building's search radius round the step's position
local REPLACE_RADIUS = 1
-- how far the NEW building's centre may lie from the step's position to count as standing there
local SAME_SPOT = 0.1

-- The building `name` of her force at the target: the nearest one -- never the first match,
-- two machines may stand within reach.
-- @return LuaEntity|nil
local function nearest_own(surf, force, name, pos)
  local old, best = nil, math.huge
  for _, e in
    pairs(surf.find_entities_filtered { name = name, position = pos, radius = REPLACE_RADIUS, force = force })
  do
    local d = u.distance(e.position, pos)
    -- (a player's build is never replaced for its tier: P6)
    if e.valid and d < best and not entity_at.player_built(e) then
      old, best = e, d
    end
  end
  return old
end

-- Whether the building `name` of her force stands exactly at `pos`: its box holds `pos` and its
-- centre is `pos` -- a neighbour of the same kind within a tile is not it.
local function stands_at(surf, force, name, pos)
  for _, e in pairs(surf.find_entities_filtered { name = name, position = pos, force = force }) do
    local dx, dy = math.abs(e.position.x - pos.x), math.abs(e.position.y - pos.y)
    if e.valid and dx <= SAME_SPOT and dy <= SAME_SPOT then
      return true
    end
  end
  return false
end

-- The role entry of `old` copied (nil: none), before the replace drops it with the old chest.
local function role_of(old)
  local r = chest_roles.get(old)
  return r and { role = r.role, item = r.item, at = r.at } or nil
end

-- `role` (role_of) set on the chest `new`; a refusal is logged (the chest stands on with no role).
local function carry_role(new, role)
  if not role then
    return
  end
  local entry, err = chest_roles.set(new, role.role, role.item, role.at)
  if not entry then
    local what = "replace: the chest role " .. role.role .. " did not carry over: "
    u.log_error(what .. tostring(err), "task_pool")
  end
end

-- NEW built over `old`, which comes back to her: the new building, or nil and why (`old` stands on).
local function fast_replace(char, new_name, old)
  local surf, at, dir = char.surface, old.position, old.direction
  local allowed = surf.can_fast_replace {
    name = new_name,
    position = at,
    direction = dir,
    force = char.force,
  }
  if not allowed then
    return nil, new_name .. " cannot replace the " .. old.name .. " there"
  end
  local ok, new = pcall(surf.create_entity, {
    name = new_name,
    position = at,
    direction = dir,
    force = char.force,
    mirror = old.mirroring,
    fast_replace = true,
    character = char,
  })
  if not (ok and new and new.valid) then
    u.log_error("replace: create_entity " .. new_name .. " failed: " .. tostring(new), "task_pool")
    return nil, "the " .. new_name .. " was not built"
  end
  return new, nil
end

-- @return boolean ok, string|nil err
function M.run_replace(c, t, step)
  local pos = targeting.step_target_pos(t, step)
  if not pos then
    return false, "replace: no target position resolved"
  end
  local why = replace_check.problem(step.entity, step.old)
  if why then
    return false, "replace: " .. why
  end
  local surf, force = c.entity.surface, c.entity.force
  local old = nearest_own(surf, force, step.old, pos)
  if not old and stands_at(surf, force, step.entity, pos) then
    -- (the NEW kind stands there already -- an earlier task's: nothing to do, a plan made
    -- again after a partial upgrade goes on)
    return true, nil
  end
  if not old then
    return false, "replace: no " .. step.old .. " at the target"
  end
  local inv = c.entity.get_main_inventory()
  -- (what comes back to her: the OLD building -- one that does not fit her inventory
  -- is spilled by the engine, logged below)
  local back_before = inv.get_item_count(step.old)
  local role = role_of(old)
  -- (the item that places the new building and how many: rail_parts.item_of)
  local item, n = rail_parts.item_of(step.entity)
  local taken, missing = piece_place.take(c.entity, item, n)
  if not taken then
    return false, "replace: " .. missing
  end
  local new, refused = fast_replace(c.entity, step.entity, old)
  if not new then
    piece_place.hand_back(c.entity, item, n)
    return false, "replace: " .. refused
  end
  -- (create_entity raises no build event: the mod's base map is told itself)
  base_map.add(new)
  carry_role(new, role)
  if inv.get_item_count(step.old) <= back_before then
    u.log_error(
      "replace: the old "
        .. step.old
        .. " did not come back into her inventory"
        .. " (full? spilled at the spot)",
      "task_pool"
    )
  end
  ledger.put_down(t, new)
  return true, nil
end

return M

-- AI Companion v0.9.0 - Building commands
local u = require("commands.init")
local command_args = require("commands.command_args")
local queues = require("commands.queues")
local requests = require("commands.controller_requests")
local nearest = require("commands.nearest")
local machine_recipe = require("commands.machine_recipe")
local kinds = require("commands.entity_kinds")
local body_collision = require("commands.body_collision")
local build_area = require("commands.build_area")
local piece_place = require("commands.piece_place")
-- (fuel, empty, fill)
require("commands.building_machine")

-- the controller's queued build, started by the scheduler (controller_requests.lua)
requests.register("place", function(cid, a)
  return queues.start_build(cid, a.entity, { x = a.x, y = a.y }, a.dir)
end)

-- The arguments of fac_building_can_place / fac_building_place: id, c, name, pos, dir --
-- nil after the reply when the companion or the coordinates are bad.
local function place_args(cmd)
  local id, c, args = command_args.companion_args(cmd, "^(%S+)%s+(%S+)%s+([%d.-]+)%s+([%d.-]+)%s*(%d*)$")
  if not id then
    return nil
  end
  local pos = command_args.point_arg(args[3], args[4])
  if not pos then
    return nil
  end
  local dir = u.dir_map[tonumber(args[5]) or 0] or defines.direction.north
  return id, c, args[2], pos, dir
end

-- Why she cannot place `name` at `pos` from where she stands: "Too far", "Not in
-- inventory", or nil.
local function hand_refusal(c, name, pos)
  if not command_args.in_reach(c.entity, pos) then
    return "Too far"
  end
  if c.entity.get_inventory(defines.inventory.character_main).get_item_count(name) == 0 then
    return "Not in inventory"
  end
  return nil
end

commands.add_command("fac_building_can_place", nil, function(cmd)
  u.safe_command(function()
    local id, c, name, pos, dir = place_args(cmd)
    if not id then
      return
    end
    local refusal = hand_refusal(c, name, pos)
    if refusal then
      u.json_response({ id = id, can_place = false, reason = refusal })
      return
    end
    local can = c.entity.surface.can_place_entity {
      name = name,
      position = pos,
      direction = dir,
      force = c.entity.force,
    }
    u.json_response({ id = id, can_place = can, entity = name })
  end)
end)

-- Why the footprint at `pos` is no site for `name` of hers: her own body on it, or outside the
-- build area; nil when it is one (piece_place.put asks whether the ground is free).
local function site_refusal(c, name, pos, dir)
  -- A direct placement builds only where the footprint is free: trees, rocks and lying
  -- items are cleared by her own hands in real time (commands/clearing.lua, through the
  -- task pool's place step), never from afar here. Her own body on the
  -- footprint is refused: the caller (which walked here) stands off it first.
  local proto = prototypes.entity[name]
  if proto and proto.collision_box and body_collision.blocks(c.entity, name, pos, dir) then
    return "companion on build site -- move off first"
  end
  return build_area.refusal(name, pos, dir)
end

commands.add_command("fac_building_place", nil, function(cmd)
  u.safe_command(function()
    local id, c, name, pos, dir = place_args(cmd)
    if not id then
      return
    end
    local refusal = hand_refusal(c, name, pos) or site_refusal(c, name, pos, dir)
    if refusal then
      u.json_response({ id = id, error = refusal })
      return
    end
    local piece, why = piece_place.put(c.entity, { name = name, position = pos, direction = dir }, name, 1)
    if not piece then
      u.json_response({ id = id, error = why })
      return
    end
    u.json_response({ id = id, placed = true, entity = name })
  end)
end)

-- Retired: a pick-up takes her mining time, which a one-shot command cannot give -- it is
-- the task pool's "remove" step (CompanionAPI.pick_up / remove).
commands.add_command("fac_building_remove", nil, function(cmd)
  u.safe_command(function()
    local id = command_args.companion_args(cmd, "^(%S+)")
    if not id then
      return
    end
    u.json_response({
      id = id,
      error = "fac_building_remove is retired: a pick-up is a task "
        .. "step (remove) that takes her mining time",
    })
  end)
end)

commands.add_command("fac_building_rotate", nil, function(cmd)
  u.safe_command(function()
    local id, c, args = command_args.companion_args(cmd, "^(%S+)%s+([%d.-]+)%s+([%d.-]+)%s*(%d*)$")
    if not id then
      return
    end
    local pos, dir = command_args.point_arg(args[2], args[3]), tonumber(args[4])
    if not pos then
      return
    end
    -- The nearest one, never the first found: several rotatable things may stand within the radius.
    -- (her force's only: the ruin a destroyed belt leaves is rotatable too)
    local es =
      c.entity.surface.find_entities_filtered { position = pos, radius = 1, force = c.entity.force }
    local t = nearest.closest_in(es, pos, function(e)
      return e.valid and e ~= c.entity and e.type ~= "character" and e.rotatable
    end)
    if not t then
      u.json_response({ id = id, error = "No rotatable entity" })
      return
    end
    if not command_args.in_reach(c.entity, t.position) then
      u.json_response({ id = id, error = "Too far" })
      return -- must be in reach to rotate (no action-at-a-distance)
    end
    if dir then
      t.direction = u.dir_map[dir] or defines.direction.north
    else
      t.rotate()
    end
    u.json_response({ id = id, rotated = t.name, direction = t.direction })
  end)
end)

-- What fac_building_info tells of the entity `t`.
local function entity_info(t)
  local info = {
    name = t.name,
    type = t.type,
    position = { x = t.position.x, y = t.position.y },
    direction = t.direction,
  }
  if t.health then
    info.health = t.health
  end
  if t.energy then
    info.energy = t.energy
  end
  local recipe = kinds.IS_MAKER[t.type] and t.get_recipe() -- (raises on any other kind)
  info.recipe = recipe and recipe.name or nil
  return info
end

commands.add_command("fac_building_info", nil, function(cmd)
  u.safe_command(function()
    local id, c, args = command_args.companion_args(cmd, "^(%S+)%s+([%d.-]+)%s+([%d.-]+)$")
    if not id then
      return
    end
    local pos = command_args.point_arg(args[2], args[3])
    if not pos then
      return
    end
    local es = c.entity.surface.find_entities_filtered { position = pos, radius = 2 }
    if #es == 0 then
      u.json_response({ id = id, error = "Not found" })
      return
    end
    local t = nearest.closest_in(es, pos, function(e)
      return e.valid
        and e ~= c.entity
        and e.type ~= "character"
        and e.type ~= "resource"
        and e.type ~= "item-entity"
    end)
    if not t then
      u.json_response({ id = id, error = "Not found" })
      return
    end
    u.json_response({ id = id, entity = entity_info(t) })
  end)
end)

commands.add_command("fac_building_recipe", nil, function(cmd)
  u.safe_command(function()
    local id, c, args = command_args.companion_args(cmd, "^(%S+)%s+(%S+)%s+([%d.-]+)%s+([%d.-]+)$")
    if not id then
      return
    end
    local recipe, pos = args[2], command_args.point_arg(args[3], args[4])
    if not pos then
      return
    end
    if not command_args.in_reach(c.entity, pos) then
      u.json_response({ id = id, error = "Too far" })
      return -- must be in reach to set a recipe
    end
    -- the nearest machine; what it held for its old recipe comes back to her
    local ok, err = machine_recipe.set(c, pos, recipe, nil, "building")
    if not ok then
      u.json_response({ id = id, error = err })
      return
    end
    u.json_response({ id = id, set_recipe = true, recipe = recipe })
  end)
end)

commands.add_command("fac_building_place_start", nil, function(cmd)
  u.safe_command(function()
    local id, _, args =
      command_args.companion_args(cmd, "^(%S+)%s+(%S+)%s+(%-?%d+%.?%d*)%s+(%-?%d+%.?%d*)%s*(%S*)$")
    if not id then
      return
    end
    local entity = args[2]
    local x, y = tonumber(args[3]), tonumber(args[4])
    local dir = args[5] ~= "" and defines.direction[args[5]] or defines.direction.north
    -- Task-pool ownership at the DIRECT command entry point (2026-07-08, task #42) --
    -- NOT inside queues.start_build itself, which task_pool.lua's own "place" step also
    -- calls WHILE active_step[id] is set. While a step holds her the build is queued
    -- (controller_requests.lua: never refused, started by the scheduler).
    local queued = requests.gate(id, "place", { entity = entity, x = x, y = y, dir = dir }, { x = x, y = y })
    local result = queued or queues.start_build(id, entity, { x = x, y = y }, dir)
    result.id = id
    u.json_response(result)
  end)
end)

commands.add_command("fac_building_place_status", nil, function(cmd)
  u.safe_command(function()
    local id = command_args.companion_args(cmd, "^(%S+)$")
    if not id then
      return
    end
    -- a queued build reports "queued" (or its failed start) before its own queue does
    local status = requests.status(id, "place") or queues.get_build_status(id)
    -- id passed as 2nd arg (2026-07-05): free queue-status attachment, see init.lua.
    u.json_response({ id = id, status = status }, id)
  end)
end)

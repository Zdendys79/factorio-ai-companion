-- AI Companion v0.9.0 - Building commands
local u = require("commands.init")
local queues = require("commands.queues")
local requests = require("commands.controller_requests")
local nearest = require("commands.nearest")
local machine_recipe = require("commands.machine_recipe")
local body_collision = require("commands.body_collision")
local build_area = require("commands.build_area")
-- (fuel, empty, clear a wrong output, fill, a chest's bar)
require("commands.building_machine")

-- the controller's queued build, started by the scheduler (controller_requests.lua)
requests.register("place", function(cid, a)
  return queues.start_build(cid, a.entity, { x = a.x, y = a.y }, a.dir)
end)

-- The arguments of fac_building_can_place / fac_building_place: id, c, name, pos, dir --
-- nil after the reply when the companion or the coordinates are bad.
local function place_args(cmd)
  local args = u.parse_args("^(%S+)%s+(%S+)%s+([%d.-]+)%s+([%d.-]+)%s*(%d*)$", cmd.parameter)
  local id, c = u.find_companion(args[1])
  if not id then
    u.not_found()
    return nil
  end
  local name, x, y = args[2], tonumber(args[3]), tonumber(args[4])
  local dir = u.dir_map[tonumber(args[5]) or 0] or defines.direction.north
  if not x or not y then
    u.error_response("Invalid coordinates")
    return nil
  end
  return id, c, name, { x = x, y = y }, dir
end

-- Why she cannot place `name` at `pos` from where she stands: "Too far", "Not in
-- inventory", or nil.
local function hand_refusal(c, name, pos)
  if u.distance(c.entity.position, pos) > (c.entity.reach_distance or 10) then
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

-- Why the footprint at `pos` refuses `name` for her: her own body on it, outside the
-- build area, or not placeable; nil when it is free.
local function site_refusal(c, name, pos, dir)
  -- A direct placement builds only where the footprint is free: trees, rocks and lying
  -- items are cleared by her own hands in real time (commands/clearing.lua, through the
  -- task pool's place step and place_smart), never from afar here. Her own body on the
  -- footprint is refused: the caller (which walked here) stands off it first.
  local proto = prototypes.entity[name]
  if proto and proto.collision_box and body_collision.blocks(c.entity, name, pos, dir) then
    return "companion on build site -- move off first"
  end
  -- the scout's own wooden chest may stand on her way, outside the build area too
  -- (factorio-ai game rule 118: she puts her surplus wood into it and walks on)
  local outside = not (c.role == "scout" and name == "wooden-chest") and build_area.refusal(name, pos, dir)
  if outside then
    return outside
  end
  if
    not c.entity.surface.can_place_entity {
      name = name,
      position = pos,
      direction = dir,
      force = c.entity.force,
    }
  then
    return "Cannot place"
  end
  return nil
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
    local e =
      c.entity.surface.create_entity { name = name, position = pos, direction = dir, force = c.entity.force }
    if e then
      c.entity.get_inventory(defines.inventory.character_main).remove { name = name, count = 1 }
      u.json_response({ id = id, placed = true, entity = name })
    else
      u.json_response({ id = id, error = "Failed" })
    end
  end)
end)

-- Retired: a pick-up takes her mining time, which a one-shot command cannot give -- it is
-- the task pool's "remove" step (CompanionAPI.pick_up / remove).
commands.add_command("fac_building_remove", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)", cmd.parameter)
    local id = u.find_companion(args[1])
    if not id then
      u.not_found()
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
    local args = u.parse_args("^(%S+)%s+([%d.-]+)%s+([%d.-]+)%s*(%d*)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local x, y, dir = tonumber(args[2]), tonumber(args[3]), tonumber(args[4])
    if not x or not y then
      u.error_response("Invalid coordinates")
      return
    end
    -- Same nearest-not-first tie-break fix as fac_inserter_set_filter below (found while
    -- fixing that one, 2026-07-04): a bare [1]/first-match pick over a radius=1 query can
    -- land on the wrong entity when several rotatable things are packed tightly together.
    local es = c.entity.surface.find_entities_filtered { position = { x = x, y = y }, radius = 1 }
    local t = nearest.closest_in(es, { x = x, y = y }, function(e)
      return e.valid and e ~= c.entity and e.type ~= "character" and e.rotatable
    end)
    if not t then
      u.json_response({ id = id, error = "No rotatable entity" })
      return
    end
    if u.distance(c.entity.position, t.position) > (c.entity.reach_distance or 10) then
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
  if t.get_recipe then
    local r = t.get_recipe()
    if r then
      info.recipe = r.name
    end
  end
  return info
end

commands.add_command("fac_building_info", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+([%d.-]+)%s+([%d.-]+)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local x, y = tonumber(args[2]), tonumber(args[3])
    if not x or not y then
      u.error_response("Invalid coordinates")
      return
    end
    local es = c.entity.surface.find_entities_filtered { position = { x = x, y = y }, radius = 2 }
    if #es == 0 then
      u.json_response({ id = id, error = "Not found" })
      return
    end
    local t = nearest.closest_in(es, { x = x, y = y }, function(e)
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
    local args = u.parse_args("^(%S+)%s+(%S+)%s+([%d.-]+)%s+([%d.-]+)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local recipe, x, y = args[2], tonumber(args[3]), tonumber(args[4])
    if not x or not y then
      u.error_response("Invalid coordinates")
      return
    end
    if u.distance(c.entity.position, { x = x, y = y }) > (c.entity.reach_distance or 10) then
      u.json_response({ id = id, error = "Too far" })
      return -- must be in reach to set a recipe
    end
    -- the nearest machine; what it held for its old recipe comes back to her
    local ok, err = machine_recipe.set(c, { x = x, y = y }, recipe, nil, "building")
    if not ok then
      u.json_response({ id = id, error = err })
      return
    end
    u.json_response({ id = id, set_recipe = true, recipe = recipe })
  end)
end)

commands.add_command("fac_building_place_start", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(%S+)%s+(%-?%d+%.?%d*)%s+(%-?%d+%.?%d*)%s*(%S*)$", cmd.parameter)
    local id = u.find_companion(args[1])
    if not id then
      u.not_found()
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
    local args = u.parse_args("^(%S+)$", cmd.parameter)
    local id = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    -- a queued build reports "queued" (or its failed start) before its own queue does
    local status = requests.status(id, "place") or queues.get_build_status(id)
    -- id passed as 2nd arg (2026-07-05): free queue-status attachment, see init.lua.
    u.json_response({ id = id, status = status }, id)
  end)
end)

-- The reply of fac_inserter_set_filter, read back from the inserter `t`.
local function filter_reply(id, t, item)
  local f = t.get_filter(1)
  local on = t.use_filters == true and t.inserter_filter_mode == "whitelist"
  return {
    id = id,
    filtered = (f ~= nil and f.name == item and on),
    entity = t.name,
    item = item,
    got = f and f.name or nil,
    use_filters = t.use_filters,
  }
end

-- fac_inserter_set_filter <cid> <x> <y> <item_name> -- 2026-07-04, belt/inserter
-- automation plan Stage 0.1. Wraps LuaEntity.set_filter/get_filter (generalized in
-- 2.1 to a table-valued {name=, quality=, comparator=} ItemFilter, not a bare string --
-- confirmed live via scripts/probe_inserter_filter_capability.py, PASS: burner-inserter
-- reports filter_slot_count=5 and accepts set_filter(1, item_name) with a plain string).
-- Read back via get_filter to confirm the filter actually stuck (mirrors
-- fac_building_rotate's read-back style), not just that the pcall didn't error.
commands.add_command("fac_inserter_set_filter", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+([%d.-]+)%s+([%d.-]+)%s+(%S+)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local x, y, item = tonumber(args[2]), tonumber(args[3]), args[4]
    if not x or not y then
      u.error_response("Invalid coordinates")
      return
    end
    -- Pick the NEAREST inserter to (x,y), not just find_entities_filtered's [1] (engine
    -- result order is not guaranteed nearest-first) -- a radius=1 query can overlap several
    -- 1x1 inserters packed in a tight row, silently configuring the wrong one (cubic dev ai
    -- bot, 2026-07-04: same tie-break class already fixed in fac_building_empty/_fill below).
    local es =
      c.entity.surface.find_entities_filtered { position = { x = x, y = y }, radius = 1, type = "inserter" }
    local t = nearest.closest_in(es, { x = x, y = y }, function(e)
      return e.valid
    end)
    if not t then
      u.json_response({ id = id, error = "No inserter" })
      return
    end
    if u.distance(c.entity.position, t.position) > (c.entity.reach_distance or 10) then
      u.json_response({ id = id, error = "Too far" })
      return
    end
    if (t.filter_slot_count or 0) < 1 then
      u.json_response({ id = id, error = t.name .. " has no filter slots" })
      return
    end
    -- use_filters + whitelist (2026-11-06): in 2.x a filter only acts when use_filters is
    -- true, and it defaults to false. Live probe (data/probe_use_filters.py): a burner
    -- inserter with filter 'coal' but use_filters=false moved 25 stone out of a coal+stone
    -- chest; with use_filters=true it moved only coal. Every "coal only" inserter set
    -- through here since 2026-07-04 was unfiltered.
    local ok, err = pcall(function()
      t.set_filter(1, item)
      t.inserter_filter_mode = "whitelist"
      t.use_filters = true
    end)
    if not ok then
      u.json_response({ id = id, error = "set_filter failed: " .. tostring(err) })
      return
    end
    u.json_response(filter_reply(id, t, item))
  end)
end)

-- fac_belt_connect_start/<...>_status <cid> <from_x> <from_y> <to_x> <to_y> pipe [plan] --
-- the mod's route queue (queues_belt.lua): a fluid pipeline of pipes and pipe-to-ground
-- pairs (pathfind.lua pipe mode), laid as she walks it; "plan" only plans: the reply is
-- {planned, tiles, need_belt, need_underground, expansions, extent} or {error = "no path",
-- reason, expansions}, nothing started. Belt routes are no longer routed here (0.16.193,
-- factorio-ai docs/belt_planning.md step 5): Python plans them and lays them as a build
-- plan's "lay" step -- the former belt options ("pure", "underground", "partial") are
-- refused, and a route without "pipe" is answered with an error.
commands.add_command("fac_belt_connect_start", nil, function(cmd)
  u.safe_command(function()
    local five = "^(%S+)%s+([%d.-]+)%s+([%d.-]+)%s+([%d.-]+)%s+([%d.-]+)"
    local args = u.parse_args(five .. "%s+(%S.*)$", cmd.parameter)
    if not args[1] then
      args = u.parse_args(five .. "$", cmd.parameter)
    end
    local id = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local fx, fy, tx, ty = tonumber(args[2]), tonumber(args[3]), tonumber(args[4]), tonumber(args[5])
    if not (fx and fy and tx and ty) then
      u.error_response("Invalid coordinates")
      return
    end
    -- option words: "pipe" (required -- belts are Python's) and "plan" (only the
    -- route's need, nothing started)
    local opts = {}
    local known = { pipe = true, plan = true }
    for word in string.gmatch(args[6] or "", "%S+") do
      if not known[word] then
        u.error_response("Unknown option '" .. word .. "' (only 'pipe', 'plan')")
        return
      end
      opts[word] = true
    end
    local result = queues.start_belt_connect(id, { x = fx, y = fy }, { x = tx, y = ty }, opts)
    result.id = id
    u.json_response(result)
  end)
end)

commands.add_command("fac_belt_connect_status", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)$", cmd.parameter)
    local id = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local status = requests.status(id, "belt") or queues.get_belt_connect_status(id)
    status.id = id
    -- id passed as 2nd arg (2026-07-05): free queue-status attachment, see init.lua.
    u.json_response(status, id)
  end)
end)

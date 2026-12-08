-- AI Companion v0.9.0 - Building commands
local u = require("commands.init")
local queues = require("commands.queues")
local requests = require("commands.controller_requests")
local machine_fill = require("commands.machine_fill")
local ledger = require("commands.task_pool_ledger")
local machine_empty = require("commands.machine_empty")
local inv_watch = require("commands.inventory_watch")
local machine_recipe = require("commands.machine_recipe")
local body_collision = require("commands.body_collision")
local build_area = require("commands.build_area")

-- the controller's queued build, started by the scheduler (controller_requests.lua)
requests.register("place", function(cid, a)
  return queues.start_build(cid, a.entity, { x = a.x, y = a.y }, a.dir)
end)

commands.add_command("fac_building_can_place", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(%S+)%s+([%d.-]+)%s+([%d.-]+)%s*(%d*)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local name, x, y = args[2], tonumber(args[3]), tonumber(args[4])
    local dir = u.dir_map[tonumber(args[5]) or 0] or defines.direction.north
    if not x or not y then
      u.error_response("Invalid coordinates")
      return
    end
    local dist = u.distance(c.entity.position, { x = x, y = y })
    if dist > (c.entity.reach_distance or 10) then
      u.json_response({ id = id, can_place = false, reason = "Too far" })
      return
    end
    local inv = c.entity.get_inventory(defines.inventory.character_main)
    if inv.get_item_count(name) == 0 then
      u.json_response({ id = id, can_place = false, reason = "Not in inventory" })
      return
    end
    local can = c.entity.surface.can_place_entity {
      name = name,
      position = { x = x, y = y },
      direction = dir,
      force = c.entity.force,
    }
    u.json_response({ id = id, can_place = can, entity = name })
  end)
end)

commands.add_command("fac_building_place", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(%S+)%s+([%d.-]+)%s+([%d.-]+)%s*(%d*)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local name, x, y = args[2], tonumber(args[3]), tonumber(args[4])
    local dir = u.dir_map[tonumber(args[5]) or 0] or defines.direction.north
    if not x or not y then
      u.error_response("Invalid coordinates")
      return
    end
    local dist = u.distance(c.entity.position, { x = x, y = y })
    if dist > (c.entity.reach_distance or 10) then
      u.json_response({ id = id, error = "Too far" })
      return
    end
    local inv = c.entity.get_inventory(defines.inventory.character_main)
    if inv.get_item_count(name) == 0 then
      u.json_response({ id = id, error = "Not in inventory" })
      return
    end
    local surf = c.entity.surface
    -- A direct placement builds only where the footprint is free: trees, rocks and lying
    -- items are cleared by her own hands in real time (commands/clearing.lua, through the
    -- task pool's place step and place_smart), never from afar here. Her own body on the
    -- footprint is refused: the caller (which walked here) stands off it first.
    local proto = prototypes.entity[name]
    if proto and proto.collision_box and body_collision.blocks(c.entity, name, { x = x, y = y }, dir) then
      u.json_response({ id = id, error = "companion on build site -- move off first" })
      return
    end
    -- the scout's own wooden chest may stand on her way, outside the build area too
    -- (factorio-ai game rule 118: she puts her surplus wood into it and walks on)
    local outside = not (c.role == "scout" and name == "wooden-chest")
      and build_area.refusal(name, { x = x, y = y }, dir)
    if outside then
      u.json_response({ id = id, error = outside })
      return
    end
    if
      not surf.can_place_entity { name = name, position = { x = x, y = y }, direction = dir, force = c.entity.force }
    then
      u.json_response({ id = id, error = "Cannot place" })
      return
    end
    local e =
      surf.create_entity { name = name, position = { x = x, y = y }, direction = dir, force = c.entity.force }
    if e then
      inv.remove { name = name, count = 1 }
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
    local t, bd = nil, 1e18
    for _, e in ipairs(es) do
      if e.valid and e ~= c.entity and e.type ~= "character" and e.rotatable then
        local dx, dy = e.position.x - x, e.position.y - y
        local d = dx * dx + dy * dy
        if d < bd then
          bd, t = d, e
        end
      end
    end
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
    local t, min = nil, math.huge
    for _, e in ipairs(es) do
      if
        e.valid
        and e ~= c.entity
        and e.type ~= "character"
        and e.type ~= "resource"
        and e.type ~= "item-entity"
      then
        local d = u.distance(e.position, { x = x, y = y })
        if d < min then
          min, t = d, e
        end
      end
    end
    if not t then
      u.json_response({ id = id, error = "Not found" })
      return
    end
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
    u.json_response({ id = id, entity = info })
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

commands.add_command("fac_building_fuel", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(%S+)%s*(%d*)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local fuel, amount = args[2], tonumber(args[3]) or 5
    local inv = c.entity.get_inventory(defines.inventory.character_main)
    local held = inv.get_item_count(fuel)
    if held == 0 then
      u.json_response({ id = id, error = "No " .. fuel })
      return
    end
    -- only what no task of hers reserved (the upkeep's coal, a feed's fuel -- as
    -- fac_building_fill and the task pool's fuel step)
    local have, others = ledger.free_count({ cid = id }, fuel, held)
    if have <= 0 then
      u.json_response({
        id = id,
        error = string.format("No %s free (%d held, %d reserved by tasks)", fuel, held, others),
      })
      return
    end
    -- radius 3->6 (2026-07-27, Zdendys: "oprav to hlaseni!" after "drill fuel failed
    -- (No burner nearby)" kept recurring even right after a successful go_to() to the
    -- drill): this search is centered on the COMPANION's position, but go_to()'s own
    -- "arrived" is looser than that -- WALK_TARGET_WALKABLE_RADIUS (control.lua) can
    -- retarget the walk target up to 3 tiles away from an unwalkable drill-center
    -- position (which every drill's own build position always is), and normal arrival
    -- itself only requires dist<2 from that (possibly already-corrected) target. So the
    -- companion can legitimately end up ~5 tiles from the drill entity it just
    -- "successfully" walked to, well past the old radius=3. Widened to 6 to cover that
    -- common case; fueling any other genuinely-nearby burner this catches is harmless
    -- by design (see the "fuel EVERY nearby burner" comment below).
    -- "inserter", not "burner-inserter" (2026-10-23): the filter is by TYPE and
    -- "burner-inserter" is an entity NAME, so burner inserters were never matched --
    -- same bug task_pool.lua's fuel step already fixed (2026-07-28). Non-burner
    -- inserters have no fuel inventory and are skipped by the `if fi` check below.
    local found = c.entity.surface.find_entities_filtered {
      position = c.entity.position,
      radius = 6,
      type = { "furnace", "boiler", "inserter", "car", "locomotive", "mining-drill" },
    }
    -- Only entities that actually HAVE a fuel inventory count (2026-10-23, independent
    -- review): with "inserter" in the filter, electric inserters (no fuel inventory) would
    -- otherwise suppress "No burner nearby" -- a string spatial_demo.py's dead-furnace
    -- detection relies on (3 strikes -> drop a furnace position whose entity is gone).
    local es = {}
    for _, e in ipairs(found) do
      local fi = e.get_fuel_inventory()
      if fi then
        es[#es + 1] = { e = e, fi = fi }
      end
    end
    if #es == 0 then
      u.json_response({ id = id, error = "No burner nearby" })
      return
    end
    -- Machines before inserters, each group nearest-first (2026-10-23): the per-entity
    -- budget is spent in this order, so a nearby burner-inserter must not soak up fuel
    -- meant for the drill/furnace the companion walked to (the same failure task_pool.lua's
    -- fuel step hit live on 2026-07-28 and fixed with a nearest-first sort).
    local pos = c.entity.position
    table.sort(es, function(a, b)
      local ai, bi = a.e.type == "inserter", b.e.type == "inserter"
      if ai ~= bi then
        return bi
      end
      return u.distance(a.e.position, pos) < u.distance(b.e.position, pos)
    end)
    -- Fuel EVERY nearby burner (not just the first): in a tight furnace row, fueling only
    -- the first leaves the others starved -> they stop smelting and their input fills up
    -- (observed: copper furnace unfueled -> copper-ore stuck).
    local ins = 0
    for _, b in ipairs(es) do
      if have - ins <= 0 then
        break
      end
      local r = b.fi.insert { name = fuel, count = math.min(amount, have - ins) }
      if r > 0 then
        ins = ins + r
      end
    end
    if ins > 0 then
      inv.remove { name = fuel, count = ins }
      u.json_response({ id = id, inserted = ins, fuel = fuel })
    else
      u.json_response({ id = id, error = "Full" })
    end
  end)
end)

commands.add_command("fac_building_empty", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(%S+)%s*(%d*)%s*([%d.-]*)%s*([%d.-]*)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local item, count = args[2], tonumber(args[3]) or 10
    local pos = (tonumber(args[4]) and tonumber(args[5])) and { x = tonumber(args[4]), y = tonumber(args[5]) }
      or c.entity.position
    if u.distance(c.entity.position, pos) > (c.entity.reach_distance or 10) then
      u.json_response({ id = id, error = "Too far" })
      return -- must be in reach to extract (no action-at-a-distance)
    end
    -- the entity closest to the target tile (machine_empty.empty, shared with the task
    -- pool's "take_out" step)
    local r = machine_empty.empty(c, pos, item, count)
    r.id = id
    u.json_response(r)
  end)
end)

-- ORE-MIXUP FOLLOW-UP FIX (2026-07-19, approved-fixes item 2 -- Zdendys): a furnace's
-- output slot can end up holding a DIFFERENT item than what it's currently smelting --
-- e.g. a drill mining the wrong ore for a while (the now-separately-fixed straddling-
-- footprint bug), or the companion hand-feeding it the wrong raw material -- and once
-- that happens, the furnace can't produce anything further (its single output slot is
-- occupied) no matter what correct ore arrives afterward. fac_building_empty above
-- only ever extracts a SPECIFIC named item, so a caller that only ever asks for the
-- EXPECTED plate type has no way to notice or clear a wrong-item jam. This command is
-- the dedicated "make this furnace work again" action: whatever is actually sitting in
-- crafter_output, if it ISN'T the expected item, evacuate it into the companion's
-- inventory regardless of what it is -- Zdendys: in this game phase an occasional
-- "wrong" plate landing in inventory is fine (gets used soon), the only goal is getting
-- it OUT of the furnace so smelting can resume.
commands.add_command("fac_building_clear_wrong_output", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(%S+)%s+([%d.-]+)%s+([%d.-]+)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local expected_item, x, y = args[2], tonumber(args[3]), tonumber(args[4])
    if not x or not y then
      u.error_response("Invalid coordinates")
      return
    end
    local pos = { x = x, y = y }
    if u.distance(c.entity.position, pos) > (c.entity.reach_distance or 10) then
      u.json_response({ id = id, error = "Too far" })
      return
    end
    -- Same closest-entity-to-target-tile lookup as fac_building_empty's (same
    -- resource-tile tie-break rationale -- see machine_empty.empty's comment).
    local es = c.entity.surface.find_entities_filtered { position = pos, radius = 5 }
    local target, bd = nil, 1e18
    for _, e in ipairs(es) do
      if e.valid and e ~= c.entity and e.type ~= "resource" then
        local dx, dy = e.position.x - pos.x, e.position.y - pos.y
        local d = dx * dx + dy * dy
        if d < bd then
          bd, target = d, e
        end
      end
    end
    if not target then
      u.json_response({ id = id, cleared = false, error = "Not found" })
      return
    end
    local inv = target.get_inventory(defines.inventory.crafter_output)
    if not inv then
      u.json_response({ id = id, cleared = false, error = "No output inventory" })
      return
    end
    local contents = inv.get_contents()
    for _, stack in ipairs(contents) do
      if stack.name ~= expected_item then
        local rm = inv.remove { name = stack.name, count = stack.count, quality = stack.quality }
        if rm > 0 then
          -- insert()'s own return value MUST be used, not assumed to equal `rm` --
          -- same fix class as machine_empty.empty's (2026-07-18 finding).
          local ins = c.entity.insert { name = stack.name, count = rm, quality = stack.quality }
          if ins < rm then
            inv.insert { name = stack.name, count = rm - ins, quality = stack.quality }
          end
          if ins > 0 then
            inv_watch.gained(c.entity)
            u.json_response({ id = id, cleared = true, item = stack.name, count = ins })
            return
          end
        end
      end
    end
    u.json_response({ id = id, cleared = false })
  end)
end)

commands.add_command("fac_building_fill", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(%S+)%s*(%d*)%s*([%d.-]*)%s*([%d.-]*)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    local item, count = args[2], tonumber(args[3]) or 10
    local pos = (tonumber(args[4]) and tonumber(args[5])) and { x = tonumber(args[4]), y = tonumber(args[5]) }
      or c.entity.position
    if u.distance(c.entity.position, pos) > (c.entity.reach_distance or 10) then
      u.json_response({ id = id, error = "Too far" })
      return -- must be in reach to load a machine
    end
    -- only what no task of hers reserved (factorio-ai docs/mod_upkeep_supply.md stage 2,
    -- "Known": a fill from Python took plates a steel-furnace feed had reserved, whose
    -- insert then came up short) -- as the task pool's own fill and insert steps
    local held = c.entity.get_main_inventory().get_item_count(item)
    local free, others = ledger.free_count({ cid = id }, item, held)
    if held > 0 and free <= 0 then
      u.json_response({
        id = id,
        error = string.format("No %s free (%d held, %d reserved by tasks)", item, held, others),
      })
      return
    end
    -- the entity closest to the target tile (machine_fill.fill, shared with the task
    -- pool's "fill" step)
    local r = machine_fill.fill(c, pos, item, math.min(count, math.max(free, 0)))
    r.id = id
    u.json_response(r)
  end)
end)

-- fac_building_bar <cid> <x> <y> <slots>: limit the chest nearest (x, y) (within 0.5) to
-- `slots` usable slots, as a player sets a chest's bar -- she must be in reach (factorio-ai
-- docs/production_for_every_item.md: a pick point is no store, its machine stops when its
-- chest is "enough"). 0 slots: no limit. Plain chests only (type container: wooden, iron,
-- steel -- the mall's). {id, chest, slots} or {error}.
commands.add_command("fac_building_bar", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+([%d.-]+)%s+([%d.-]+)%s+(%d+)$", cmd.parameter)
    local pos = { x = tonumber(args[2]), y = tonumber(args[3]) }
    local slots = tonumber(args[4])
    if not (args[1] and pos.x and pos.y and slots) then
      u.json_response({ error = "usage: <cid> <x> <y> <slots>" })
      return
    end
    local id, c = u.find_companion(args[1])
    if not id then
      u.not_found()
      return
    end
    if u.distance(c.entity.position, pos) > (c.entity.reach_distance or 10) then
      u.json_response({ id = id, error = "Too far" })
      return
    end
    local chest, bd = nil, 0.25
    for _, e in
      ipairs(c.entity.surface.find_entities_filtered {
        position = pos,
        radius = 0.5,
        type = "container",
      })
    do
      if e.valid then
        local d = (e.position.x - pos.x) ^ 2 + (e.position.y - pos.y) ^ 2
        if d <= bd then
          chest, bd = e, d
        end
      end
    end
    if not chest then
      u.json_response({ id = id, error = "No chest" })
      return
    end
    local inv = chest.get_inventory(defines.inventory.chest)
    if slots >= #inv then
      u.json_response({
        id = id,
        error = "the " .. chest.name .. " has only " .. #inv .. " slots",
      })
      return
    end
    -- (the bar is the first unusable slot: slots + 1; no limit is #inv + 1)
    inv.set_bar(slots > 0 and slots + 1 or nil)
    u.json_response({ id = id, chest = chest.name, slots = slots })
  end)
end)

commands.add_command("fac_building_place_start", nil, function(cmd)
  u.safe_command(function()
    local args = u.parse_args("^(%S+)%s+(%S+)%s+(%-?%d+%.?%d*)%s+(%-?%d+%.?%d*)%s*(%S*)$", cmd.parameter)
    local id, c = u.find_companion(args[1])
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
    local t, bd = nil, 1e18
    for _, e in ipairs(es) do
      if e.valid then
        local dx, dy = e.position.x - x, e.position.y - y
        local d = dx * dx + dy * dy
        if d < bd then
          bd, t = d, e
        end
      end
    end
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
    local f = t.get_filter(1)
    local on = t.use_filters == true and t.inserter_filter_mode == "whitelist"
    u.json_response({
      id = id,
      filtered = (f ~= nil and f.name == item and on),
      entity = t.name,
      item = item,
      got = f and f.name or nil,
      use_filters = t.use_filters,
    })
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
    local id, c = u.find_companion(args[1])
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

-- The building commands that move items into or out of a machine or a chest her hands
-- reach: fuel, empty, clear a wrong output, fill, and a chest's bar (split from
-- building.lua, which requires this module).
local u = require("commands.init")
local nearest = require("commands.nearest")
local machine_fill = require("commands.machine_fill")
local ledger = require("commands.task_pool_ledger")
local machine_empty = require("commands.machine_empty")
local inv_watch = require("commands.inventory_watch")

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
-- The first item in the output `inv` that is not `expected_item` moved into her
-- inventory (what does not fit goes back); the count moved, 0 when nothing.
local function evacuate(c, inv, expected_item)
  for _, stack in ipairs(inv.get_contents()) do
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
          return ins, stack.name
        end
      end
    end
  end
  return 0
end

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
    local target = nearest.closest_in(es, pos, function(e)
      return e.valid and e ~= c.entity and e.type ~= "resource"
    end)
    if not target then
      u.json_response({ id = id, cleared = false, error = "Not found" })
      return
    end
    local inv = target.get_inventory(defines.inventory.crafter_output)
    if not inv then
      u.json_response({ id = id, cleared = false, error = "No output inventory" })
      return
    end
    local count, item = evacuate(c, inv, expected_item)
    if count > 0 then
      u.json_response({ id = id, cleared = true, item = item, count = count })
      return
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

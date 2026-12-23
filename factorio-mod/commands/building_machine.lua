-- The building commands that move items into or out of a machine her hands reach:
-- fuel, empty and fill (split from building.lua, which requires this module).
local u = require("commands.init")
local command_args = require("commands.command_args")
local machine_fill = require("commands.machine_fill")
local Free = require("commands.free_stock")
local machine_empty = require("commands.machine_empty")

commands.add_command("fac_building_fuel", nil, function(cmd)
  u.safe_command(function()
    local id, c, args = command_args.companion_args(cmd, "^(%S+)%s+(%S+)%s*(%d*)$")
    if not id then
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
    local have, others = Free.givable({ cid = id }, c, fuel, held)
    if have <= 0 then
      u.json_response({
        id = id,
        error = string.format(
          "No %s free (%d held, %d reserved by tasks, the rest held for a build or her own arms)",
          fuel,
          held,
          others
        ),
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
    -- Only entities that have a fuel inventory count: an electric inserter in reach would
    -- otherwise suppress "No burner nearby".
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

-- The arguments of fac_building_empty / fac_building_fill: id, c, item, count and the machine's
-- spot (her own when none is named) -- nil after the reply when the companion is unknown or the
-- spot lies beyond her hands (no action at a distance).
local function hand_args(cmd)
  local id, c, args = command_args.companion_args(cmd, "^(%S+)%s+(%S+)%s*(%d*)%s*([%d.-]*)%s*([%d.-]*)$")
  if not id then
    return nil
  end
  local x, y = tonumber(args[4]), tonumber(args[5])
  local pos = x and y and { x = x, y = y } or c.entity.position
  if not command_args.in_reach(c.entity, pos) then
    u.json_response({ id = id, error = "Too far" })
    return nil
  end
  return id, c, args[2], tonumber(args[3]) or 10, pos
end

commands.add_command("fac_building_empty", nil, function(cmd)
  u.safe_command(function()
    local id, c, item, count, pos = hand_args(cmd)
    if not id then
      return
    end
    -- the entity closest to the target tile (machine_empty.empty, shared with the task
    -- pool's "take_out" step)
    local r = machine_empty.empty(c, pos, item, count)
    r.id = id
    u.json_response(r)
  end)
end)

commands.add_command("fac_building_fill", nil, function(cmd)
  u.safe_command(function()
    local id, c, item, count, pos = hand_args(cmd)
    if not id then
      return
    end
    -- only what no task of hers reserved (factorio-ai docs/mod_upkeep_supply.md stage 2,
    -- "Known": a fill from Python took plates a steel-furnace feed had reserved, whose
    -- insert then came up short) -- as the task pool's own fill and insert steps
    local held = c.entity.get_main_inventory().get_item_count(item)
    local free, others = Free.givable({ cid = id }, c, item, held)
    if held > 0 and free <= 0 then
      u.json_response({
        id = id,
        error = string.format(
          "No %s free (%d held, %d reserved by tasks, the rest held for a build or her own arms)",
          item,
          held,
          others
        ),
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


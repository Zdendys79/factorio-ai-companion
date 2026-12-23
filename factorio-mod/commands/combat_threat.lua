-- Her arms and the threat round her, for the combat loop (factorio-ai docs/combat.md 3.4;
-- commands/combat_loop.lua). Every enemy number comes from the prototypes: the combat numbers
-- (commands/combat_numbers.lua) for her gun, ammo and armour, the units' pursuit bounds.
--   arm(e)            -- her selected gun's slot, its ammo's, or her armour slot, filled from her
--                        main inventory when empty or a better one is there -- a gun only with
--                        ammo she carries for it (the game takes the next magazine from the
--                        ammo slot; her best armour by its resistances)
--   loadout(e)        -- {gun, ammo, armor, rounds} of her selected gun, or nil (no gun or ammo)
--   armed(e)          -- her usable kit and its numbers (combat_numbers.for_her), or nil, nil: no gun,
--                        no ammo, or ammo her gun has no numbers for -- the one test of "armed"
--   read(e, kinds, r, skip) -- the group round her and her whole watch's (group, wide), and the
--                        enemies of her watch as read (`skip`'s too: combat_unseen), from one
--                        read of her watch (WATCH): the units
--                        within r (SIGHT by default), the worms she stands within the
--                        structure_reach of, and the spawners within r with their defenders -- the
--                        units of her watch within a spawner's call for help, which join a
--                        fight that near; the structures `skip` holds by unit number (a nest
--                        clearing's: commands/nest_clear.lua) left out
--   fled_from(group)       -- the place of what a flight flees ({x, y}: a structure's, a group's
--                             centre), or nil (task_pool_hold_refusal.flight_cause)
--   units_fled(group, why) -- the centre {x, y}, count `units` and entities `members` of the
--                        units a flight for `why` flees from (a
--                        flight from units: FROM_UNITS, with units in the group), else nil (a
--                        wave, a hit, acid, a structure's keep-off, a renewal's own start)
--   joined(e, group, wide, kinds) -- both with the units that join their fight: those within
--                        the call for help of a spawner whose call reaches a unit of her watch,
--                        and every member of a unit group (a wave) a unit of her watch marches in
--   keep(e, threat, gun_range, look_ticks) -- the distance she keeps from one threat
--   run_speed(e)      -- her running speed now (her modifiers, exoskeletons, tile, stickers)
--   look_run(e)       -- the tiles she runs between two looks (a structure's keep-off is that
--                        much wider: she never walks into it unseen between looks)
--   structure_reach(name, e) -- the one keep-off of an enemy structure: a worm's range +
--                        WORM_MARGIN, a spawner's danger (combat_numbers.danger), + look_run
--   read_reach(guard, nums, fight) -- how far round her a look reads (combat_loop)
--   sighted(group)    -- whether a unit of `group` (read's) stands within her SIGHT
--   structure_keep(name) -- that keep-off without her run (a worm arc's own margin is her turns'
--                        sway: commands/nest_worm_arc.lua)
--   widest_reach(e, types) -- the largest structure_reach of any enemy structure of `types`
--   ROLES, role(c)    -- what each role does in a fight; companion `c`'s row, nil for a role not
--                        in it
local u = require("commands.init")
local numbers = require("commands.combat_numbers")
local seen_map = require("commands.seen_map")
local body_speed = require("commands.body_speed")

local M = {}

M.LOOK_TICKS = 15 -- ticks between two looks of the combat loop (combat_loop.EVERY)
M.SIGHT = 32 -- tiles she reads round her (what a player sees round the character)
-- tiles she watches in a fight: the chunks the game shows round her (seen_map.CHARACTER_R round
-- her chunk) -- a group out of it is out of her sight
M.WATCH = seen_map.CHARACTER_R * 32
M.WORM_MARGIN = 2 -- tiles beyond a worm's range she never enters outside a nest clearing
M.KEEP_MARGIN = 1 -- tiles beyond a unit's range she keeps it
-- her fight's shares and slacks (the combat loop's and a nest clearing's, commands/nest_clear.lua)
M.RESERVE_SHARE = 0.4 -- of her max health: below it she flees
M.HEAL_SHARE = 0.9 -- of her max health: healed
M.ENGAGE_SLACK = 3 -- a fight may last this many times its time to kill ...
M.WALK_SLACK = 3 -- ... plus this many times her straight run
-- what each companion role does in a fight (commands/combat_loop.lua); a companion of no role is
-- a builder, a role not in it is no companion's
M.ROLES = { scout = { guard = true }, rover = { guard = true }, builder = { guard = false } }
local THREAT_TYPES = { "unit", "turret", "unit-spawner" }
local STRUCTURE_TYPES = { "turret", "unit-spawner" }

-- Her selected slot `index` of `slots` given the stack of `main` it takes that `strength` ranks
-- highest (her best gun, her most damaging ammo, her best armour): filled when empty, swapped
-- when that one ranks above what it holds (the weaker one back in her inventory).
local function fill_slot(slots, index, main, strength)
  local slot = slots[index]
  local best, best_strength = nil, slot.valid_for_read and strength(slot.name) or -1
  for i = 1, #main do
    local stack = main[i]
    if stack.valid_for_read and slot.can_set_stack(stack) and strength(stack.name) > best_strength then
      best, best_strength = stack, strength(stack.name)
    end
  end
  if best and slot.valid_for_read then
    slot.swap_stack(best)
  elseif best then
    slot.transfer_stack(best)
  end
end

-- An armour's strength: the sum of its resistances' percent (0 for any other item).
local function armour_strength(name)
  local item = prototypes.item[name]
  local total = 0
  for _, resistance in pairs(item and item.type == "armor" and item.resistances or {}) do
    total = total + (resistance.percent or 0)
  end
  return total
end

-- Whether the gun `name` fires any ammo of `inventories` (its ammo categories).
local function fires(name, inventories)
  local categories = {}
  for _, category in ipairs(prototypes.item[name].attack_parameters.ammo_categories or {}) do
    categories[category] = true
  end
  for _, inv in ipairs(inventories) do
    for i = 1, #inv do
      local stack = inv[i]
      local item = stack.valid_for_read and prototypes.item[stack.name]
      if item and item.type == "ammo" and categories[item.ammo_category.name] then
        return true
      end
    end
  end
  return false
end

function M.arm(e)
  local worn = e.get_inventory(defines.inventory.character_armor)
  local main = e.get_main_inventory()
  if worn and main and #worn > 0 then
    fill_slot(worn, 1, main, armour_strength)
  end
  local index = e.selected_gun_index
  local guns = e.get_inventory(defines.inventory.character_guns)
  local ammo = e.get_inventory(defines.inventory.character_ammo)
  if not (index and guns and ammo and main) then
    return
  end
  fill_slot(guns, index, main, function(name)
    return fires(name, { main, ammo }) and numbers.gun_strength(name) or -1 -- (none: no swap to it)
  end)
  if guns[index].valid_for_read then
    fill_slot(ammo, index, main, numbers.round_damage)
  end
end

function M.loadout(e)
  local index = e.selected_gun_index
  local guns = e.get_inventory(defines.inventory.character_guns)
  local ammo = e.get_inventory(defines.inventory.character_ammo)
  local gun, magazine = index and guns and guns[index], index and ammo and ammo[index]
  if not (gun and gun.valid_for_read and magazine and magazine.valid_for_read) then
    return nil
  end
  local armor_inventory = e.get_inventory(defines.inventory.character_armor)
  local worn = armor_inventory and armor_inventory[1]
  local armor = worn and worn.valid_for_read and worn.name or nil
  local main = e.get_main_inventory()
  local spare = (magazine.count - 1) + (main and main.get_item_count(magazine.name) or 0)
  local rounds = spare * prototypes.item[magazine.name].magazine_size + magazine.ammo
  return { gun = gun.name, ammo = magazine.name, armor = armor, rounds = rounds }
end

function M.armed(e)
  local kit = M.loadout(e)
  local nums = kit and numbers.for_her(kit.gun, kit.ammo, kit.armor, e.force)
  if not nums then
    return nil, nil
  end
  return kit, nums
end

-- One threat added to `group`.
local function add(group, enemy, row, distance)
  local threat = { entity = enemy, row = row, distance = distance }
  local list = enemy.type == "unit" and group.units or group.worms
  list[#list + 1] = threat
  group.dps = group.dps + (row.dps or 0)
  group.x, group.y = group.x + enemy.position.x, group.y + enemy.position.y
  if enemy.type ~= "unit" then
    return
  end
  if row.rounds then
    group.rounds = group.rounds + row.rounds
  else
    group.immune = true -- (her ammo cannot hurt it)
  end
  local proto = prototypes.entity[enemy.name]
  group.pursue_distance = math.max(group.pursue_distance, proto.max_pursue_distance or 0)
  group.pursue_ticks = math.max(group.pursue_ticks, proto.min_pursue_time or 0)
  group.speed = math.max(group.speed, proto.speed or 0)
  if not group.nearest or distance < group.nearest.distance then
    group.nearest = threat
  end
end

-- A group with nothing in it.
local function empty()
  return {
    units = {},
    worms = {},
    spawners = 0,
    rounds = 0,
    dps = 0,
    x = 0,
    y = 0,
    pursue_distance = 0,
    pursue_ticks = 0,
    speed = 0, -- (its fastest unit's, tiles a tick)
    spread = 0, -- (tiles from its centre to its farthest unit)
  }
end

-- The group's centre and spread, once its members are in.
local function close(group)
  local count = #group.units + #group.worms
  if count > 0 then
    group.x, group.y = group.x / count, group.y / count
  end
  for _, one in ipairs(group.units) do
    local p = one.entity.position
    group.spread = math.max(group.spread, math.sqrt((p.x - group.x) ^ 2 + (p.y - group.y) ^ 2))
  end
  return group
end

-- `found` less the entities `skip` holds by unit number (none: `found` itself).
local function without(found, skip)
  if not skip then
    return found
  end
  local kept = {}
  for _, enemy in pairs(found) do
    if not skip[enemy.unit_number] then
      kept[#kept + 1] = enemy
    end
  end
  return kept
end

-- The group round her within `radius` and the group of her whole watch (`kinds`: the combat
-- numbers by name for her loadout, nil when she has none -- then a unit counts as one her ammo
-- cannot hurt).
function M.read(e, kinds, radius, skip)
  local group, wide = empty(), empty()
  local found = e.surface.find_entities_filtered({
    position = e.position,
    radius = math.max(radius or M.SIGHT, M.WATCH),
    force = "enemy",
    type = THREAT_TYPES,
  })
  local all = found
  found = without(found, skip)
  local near = M.near(e, found, radius or M.SIGHT)
  for _, enemy in pairs(found) do
    local distance = u.distance(e.position, enemy.position)
    local row = kinds and kinds[enemy.name] or {}
    if enemy.type == "unit-spawner" then
      group.spawners = group.spawners + (distance <= (radius or M.SIGHT) and 1 or 0)
    elseif enemy.type == "unit" then
      add(wide, enemy, row, distance)
      if near(enemy, distance) then
        add(group, enemy, row, distance)
      end
    elseif distance <= M.structure_reach(enemy.name, e) then
      add(wide, enemy, row, distance)
      add(group, enemy, row, distance)
    end
  end
  group.reach, wide.reach = radius or M.SIGHT, math.max(radius or M.SIGHT, M.WATCH) -- (what was read)
  return close(group), close(wide), all
end

-- The flights whose cause is the units of their group (combat_loop's whys).
local FROM_UNITS = { outnumbered = true, unarmed = true, stalemate = true }

function M.fled_from(group)
  return group.x and { x = group.x, y = group.y } or nil
end

function M.units_fled(group, why)
  if not (FROM_UNITS[why] and group.units and #group.units > 0) then
    return nil
  end
  local members = {}
  for i, one in ipairs(group.units) do
    members[i] = one.entity
  end
  return { x = group.x, y = group.y, units = #group.units, members = members }
end

-- Whether `p` lies within `call` tiles of one of `group`'s units.
local function in_call(group, p, call)
  for _, one in ipairs(group.units) do
    if u.distance(one.entity.position, p) <= call then
      return true
    end
  end
  return false
end

-- The units marching with the units of `wide` in one unit group (a wave's attack, a group sent
-- out: LuaEntity.commandable's parent_group and its members), beyond her watch too -- a wave is
-- judged whole, never by its front in her watch -- added to `out` once (`taken`).
local function marching(wide, out, taken)
  local grouped = {} -- (the units whose group was read: each group read once)
  for _, one in ipairs(wide.units) do
    local own = not grouped[one.entity.unit_number] and one.entity.commandable
    local wave = own and own.parent_group
    for _, member in ipairs(wave and wave.members or {}) do
      local unit = member.valid and member.unit_number
      if unit and not taken[unit] then
        taken[unit] = true
        out[#out + 1] = member
      end
      if unit then
        grouped[unit] = true
      end
    end
  end
end

-- The units that join a fight round her: those within the call for help of every spawner whose
-- call reaches a unit of `wide` (her watch's), and those marching in one group with a unit of
-- `wide` (marching), found once.
local function joiners(e, wide)
  if #wide.units == 0 then
    return {}
  end
  local spawners = e.surface.find_entities_filtered({
    position = e.position,
    radius = M.WATCH + numbers.call_for_help(),
    force = "enemy",
    type = "unit-spawner",
  })
  local out, taken = {}, {}
  for _, spawner in pairs(spawners) do
    local call = numbers.reach(spawner.name)
    if in_call(wide, spawner.position, call) then
      local near = e.surface.find_entities_filtered({
        position = spawner.position,
        radius = call,
        force = "enemy",
        type = "unit",
      })
      for _, unit in pairs(near) do
        if not taken[unit.unit_number] then
          taken[unit.unit_number] = true
          out[#out + 1] = unit
        end
      end
    end
  end
  marching(wide, out, taken)
  return out
end

-- `group` with the units of `found` it does not hold yet (`kinds`: as read's).
local function with(e, group, found, kinds)
  if #group.units == 0 or #found == 0 then
    return group
  end
  local out, member = empty(), {}
  for _, list in ipairs({ group.units, group.worms }) do
    for _, one in ipairs(list) do
      member[one.entity.unit_number] = true
      add(out, one.entity, one.row, one.distance)
    end
  end
  for _, unit in ipairs(found) do
    if not member[unit.unit_number] then
      add(out, unit, kinds and kinds[unit.name] or {}, u.distance(e.position, unit.position))
    end
  end
  out.spawners, out.reach = group.spawners, group.reach
  return close(out)
end

-- A group of the threat entries `units` (a read's, each {entity, row, distance}), `spawners`
-- counted: a part of a read handed to a fight as a read of its own.
function M.group_of(units, spawners)
  local out = empty()
  for _, one in ipairs(units) do
    add(out, one.entity, one.row, one.distance)
  end
  out.spawners = spawners or 0
  return close(out)
end

-- `group` and `wide` (read's) with the units that join their fight (joiners).
function M.joined(e, group, wide, kinds)
  local found = joiners(e, wide)
  return with(e, group, found, kinds), with(e, wide, found, kinds)
end

-- Whether a unit of `found` (her watch) belongs to the group round her: within `radius` of her,
-- or within the call for help of a spawner within `radius` (its defenders).
function M.near(e, found, radius)
  local calls = {}
  for _, enemy in pairs(found) do
    if enemy.type == "unit-spawner" and u.distance(e.position, enemy.position) <= radius then
      calls[#calls + 1] = enemy
    end
  end
  return function(unit, distance)
    if distance <= radius then
      return true
    end
    for _, spawner in ipairs(calls) do
      if u.distance(unit.position, spawner.position) <= numbers.reach(spawner.name) then
        return true
      end
    end
    return false
  end
end

-- The distance her body `e` keeps from `threat`: a structure's structure_reach; a unit beyond its
-- range + KEEP_MARGIN, and -- since it closes in while she looks away -- her gun's range less what
-- it runs in one look (a biter: she steps back while she shoots; a spitter: held at the edge).
function M.keep(e, threat, gun_range, look_ticks)
  local row = threat.row
  if threat.entity.type ~= "unit" then
    return M.structure_reach(threat.entity.name, e)
  end
  return math.max((row.range or 0) + M.KEEP_MARGIN, gun_range - (row.speed or 0) * look_ticks)
end

M.run_speed = body_speed.run_speed

function M.look_run(e)
  return M.run_speed(e) * M.LOOK_TICKS
end

-- The ticks a heal of her body `e` is given: twice a heal from nothing to full at its prototype's
-- healing_per_tick (0 when it does not heal).
function M.heal_ticks(e)
  local per_tick = prototypes.entity[e.name].healing_per_tick or 0
  return per_tick > 0 and math.ceil(2 * e.max_health / per_tick) or 0
end

-- Whether the nearest unit of `group` (read's) stands within her SIGHT.
function M.sighted(group)
  return group.nearest ~= nil and group.nearest.distance <= M.SIGHT
end

-- How far round her a companion reads what starts a fight: a guard (`guard`) her sight, a builder
-- her gun's range (`nums`; unarmed: her sight -- she cannot shoot back, any unit near makes her
-- flee); in a fight (`fight`: engaged, fleeing, on an errand -- healing reads as out of one) her
-- watch -- a unit at the edge of her gun keeps it going; nil: the sight.
function M.read_reach(guard, nums, fight)
  if fight then
    return M.WATCH
  end
  if guard or not nums then
    return nil
  end
  return nums.range
end

-- An enemy structure's keep-off without her run: a worm's range + WORM_MARGIN, a spawner's danger.
local function structure_keep(name)
  local proto = prototypes.entity[name]
  local worm = proto and proto.type == "turret"
  return worm and numbers.reach(name) + M.WORM_MARGIN or numbers.danger(name)
end
M.structure_keep = structure_keep

-- The one keep-off of an enemy structure `name` for her body `e` -- her look reads it, a flight
-- goal, a scout's waypoint, a clearing's gather point and a worm fight's walk-in stay beyond it:
-- structure_keep + her run until her next look.
-- Whether point `p` lies off the keep-off of every worm of `worms` (entities or part records:
-- {name, position} or {name, x, y}) for her body `e`.
function M.off_worms(e, p, worms)
  for _, worm in ipairs(worms) do
    if u.distance(p, worm.position or worm) <= M.structure_reach(worm.name, e) then
      return false
    end
  end
  return true
end

function M.structure_reach(name, e)
  return structure_keep(name) + M.look_run(e)
end

-- The largest structure_keep of the enemy structure prototypes of `types` (all when nil), by key.
local widest = {}
local function widest_keep(types)
  local key = types and table.concat(types, ",") or "all"
  if not widest[key] then
    widest[key] = 0
    local filter = { { filter = "type", type = types or STRUCTURE_TYPES } }
    for name in pairs(prototypes.get_entity_filtered(filter)) do
      widest[key] = math.max(widest[key], structure_keep(name))
    end
  end
  return widest[key]
end

-- The largest structure_reach for her body `e` of any enemy structure of `types` the game has.
function M.widest_reach(e, types)
  return widest_keep(types) + M.look_run(e)
end

function M.role(c)
  return M.ROLES[c.role or "builder"]
end

return M

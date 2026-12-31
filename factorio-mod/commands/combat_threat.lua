-- The threat round her, for the combat loop (factorio-ai docs/combat.md 3.4;
-- commands/combat_loop.lua). Every enemy number comes from the prototypes: the combat numbers
-- (commands/combat_numbers.lua) against her kit (commands/combat_arms.lua), the units' pursuit
-- bounds.
--   watched(e)        -- every enemy unit and structure in her watch (WATCH) now: the one search
--                        of it, kept for the tick, so whoever reads it tests an entry's `valid`
--   structures(e)     -- the structures of that read
--   read(e, kinds, r, skip) -- the group round her and her whole watch's (group, wide), and the
--                        enemies of her watch as read (`skip`'s too: combat_unseen), from
--                        that one read (watched): the units
--                        within r (SIGHT by default), the worms she stands within the
--                        structure_reach of, and the spawners within r with their defenders -- the
--                        units of her watch within a spawner's call for help, which join a
--                        fight that near; the structures `skip` holds by unit number (a nest
--                        clearing's: commands/nest_clear.lua) left out
--   fled_from(group)       -- the place of what a flight flees ({x, y}: a structure's, a group's
--                             centre), or nil (task_pool_hold_refusal.flight_cause)
--   FLIGHT_FROM       -- the one table of a flight's causes (its why -> "units" or "structure")
--                        for every reader that asks what she flees; a why not in it (a wave, a
--                        hit, acid) is neither
--   units_fled(group, why) -- the centre {x, y}, count `units` and entities `members` of the
--                        units a flight for `why` flees from (FLIGHT_FROM "units", with units in
--                        the group), else nil (another cause, a renewal's own start)
--   entities_of(units) -- the entities of the threat entries `units`
--   key_of(entity)    -- what an enemy counts as in a set (two reads of one unit are no equal table keys)
--   any_of(members, group) -- whether one of the entities `members` (units_fled's, a call's) stands among the
--                        units of `group`
--   sight_of(e, entity) -- how far the unit `entity` sees her body `e` before her next look (its
--                        prototype's vision_distance plus look_run), or nil: no unit there
--   sees(e, one)      -- whether the unit of threat entry `one` ({entity, distance}) sees her so
--   group_from(e, entities, kinds) -- the enemies `entities` as a read's group, seen from her body `e`
--                        with the numbers `kinds` (none: their speeds and places only)
--   wave_of(entity)   -- the unit group (a wave, a group sent out: LuaEntity.commandable's parent_group) the
--                        unit marches in, or nil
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
M.ROLES = { scout = { guard = true }, builder = { guard = false } }
local THREAT_TYPES = { "unit", "turret", "unit-spawner" }
local STRUCTURE_TYPES = { "turret", "unit-spawner" }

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

-- The enemies of `found` standing now, less those `skip` holds by unit number.
local function standing(found, skip)
  local kept = {}
  for _, enemy in pairs(found) do
    if enemy.valid and not (skip and skip[enemy.unit_number]) then
      kept[#kept + 1] = enemy
    end
  end
  return kept
end

-- The one read of a companion's watch a tick (module header), by her unit number.
local watches = { tick = -1 }
local function watch_of(e)
  if watches.tick ~= game.tick then
    watches = { tick = game.tick }
  end
  local key = e.unit_number or 0
  if watches[key] then
    return watches[key]
  end
  local all = e.surface.find_entities_filtered({
    position = e.position,
    radius = M.WATCH,
    force = "enemy",
    type = THREAT_TYPES,
  })
  local structures = {}
  for _, enemy in pairs(all) do
    if enemy.type ~= "unit" then
      structures[#structures + 1] = enemy
    end
  end
  watches[key] = { all = all, structures = structures }
  return watches[key]
end

function M.watched(e)
  return watch_of(e).all
end

function M.structures(e)
  return watch_of(e).structures
end

-- The group round her within `radius` (at most WATCH) and the group of her whole watch (`kinds`: the combat
-- numbers by name for her loadout, nil when she has none -- then a unit counts as one her ammo
-- cannot hurt).
function M.read(e, kinds, radius, skip)
  local group, wide = empty(), empty()
  local all = M.watched(e)
  local found = standing(all, skip)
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
  group.reach, wide.reach = radius or M.SIGHT, M.WATCH -- (what was read)
  return close(group), close(wide), all
end

M.FLIGHT_FROM = {
  outnumbered = "units",
  unarmed = "units",
  stalemate = "units",
  nest = "structure",
  ["worm hit"] = "structure",
  still = "structure",
}

function M.fled_from(group)
  return group.x and { x = group.x, y = group.y } or nil
end

function M.entities_of(units)
  local out = {}
  for i, one in ipairs(units) do
    out[i] = one.entity
  end
  return out
end

function M.units_fled(group, why)
  if not (M.FLIGHT_FROM[why] == "units" and group.units and #group.units > 0) then
    return nil
  end
  return { x = group.x, y = group.y, units = #group.units, members = M.entities_of(group.units) }
end

function M.key_of(entity)
  return entity.valid and entity.unit_number or entity
end

function M.any_of(members, group)
  local among = {}
  for _, one in ipairs(group.units or {}) do
    among[M.key_of(one.entity)] = true
  end
  for _, unit in ipairs(members or {}) do
    if unit.valid and among[M.key_of(unit)] then
      return true
    end
  end
  return false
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

function M.wave_of(entity)
  local own = entity.commandable
  return own and own.parent_group or nil
end

-- The units marching with the units of `wide` in one unit group (wave_of), beyond her watch too -- a wave is
-- judged whole, never by its front in her watch -- added to `out` once (`taken`).
local function marching(wide, out, taken)
  local grouped = {} -- (the units whose group was read: each group read once)
  for _, one in ipairs(wide.units) do
    local wave = not grouped[one.entity.unit_number] and M.wave_of(one.entity)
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

function M.group_from(e, entities, kinds)
  local out = empty()
  for _, enemy in ipairs(entities) do
    add(out, enemy, kinds and kinds[enemy.name] or {}, u.distance(e.position, enemy.position))
  end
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

-- Her body `e` as a fight's reckoning reads it, of that `health`: read only -- no call of the game takes it
-- for a body --, and never kept.
function M.with_health(e, health)
  return setmetatable({ health = health }, { __index = e })
end

function M.sight_of(e, entity)
  local proto = entity.valid and prototypes.entity[entity.name]
  return proto and (proto.vision_distance or 0) + M.look_run(e) or nil
end

function M.sees(e, one)
  local sight = M.sight_of(e, one.entity)
  return sight ~= nil and one.distance <= sight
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

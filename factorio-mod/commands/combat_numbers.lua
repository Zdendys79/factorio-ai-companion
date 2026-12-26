-- The combat numbers (factorio-ai docs/combat.md 3.3): what an enemy kind costs her and what it
-- does to her, read from the game's prototypes at run time -- no number typed in, so a modded or
-- newer game changes them by itself. Per enemy kind (every unit, spawner and worm prototype):
--   rounds  -- her rounds of `ammo` to kill one (its resistances, the force's ammo-damage bonus);
--   per_round -- the damage one of her rounds does to it (rounds for another health: health / it);
--   dps     -- the damage a second it does to her (its attack against her armour's resistances,
--              plus `burn`: the damage a second of the fire its hit leaves, an acid splash, while
--              she stands in it, raised as its hit is by the enemy's damage modifier --
--              data-final-fixes.lua copies a fire's damage into FIRES).
-- A worm's rate is set by its start- and end-attack animations, which the run-time API does not
-- expose: data-final-fixes.lua copies their cycle into the mod-data CYCLES.
--
-- What table() and for_her() give: {round (damage a round, per type), rate (rounds a second), range,
--   magazine, kinds = {{name, type, hp, rounds, magazines, seconds, hit, per_second, dps, range,
--   speed, burn, unread}}}  (rounds nil: her ammo cannot hurt it; unread: a delivery whose damage the
--   run-time API does not expose -- its share is missing from hit)

local M = {}

M.CYCLES = "ai-companion-turret-attack-cycles"
M.FIRES = "ai-companion-fire-damage" -- a fire's hit and the ticks between two (data-final-fixes.lua)
M.ENEMY_TYPES = { "unit", "unit-spawner", "turret" }
local MAX_DEPTH = 4 -- nested triggers followed (a stream's own action is one level)

local add_triggers

-- The damage effects of `effects` added to out.damage ({[type] = amount}), times `scale`.
local function add_effects(effects, scale, out, depth)
  for _, effect in pairs(effects or {}) do
    local times = scale * (effect.repeat_count or 1)
    if effect.type == "damage" and effect.damage and effect.damage.amount > 0 then
      local kind = effect.damage.type
      out.damage[kind] = (out.damage[kind] or 0) + effect.damage.amount * times
    elseif effect.type == "nested-result" then
      add_triggers(effect.action, times, out, depth + 1)
    elseif effect.type == "create-fire" and effect.entity_name then
      out.fires[effect.entity_name] = true
    end
  end
end

-- One delivery's damage: its target effects, a stream's own action; another kind is noted unread.
local function add_delivery(delivery, scale, out, depth)
  add_effects(delivery.target_effects, scale, out, depth)
  if delivery.type == "stream" then
    local stream = prototypes.entity[delivery.stream]
    add_triggers(stream and stream.initial_action, scale, out, depth + 1)
  elseif delivery.type ~= "instant" then
    out.unread = delivery.type
  end
end

add_triggers = function(triggers, scale, out, depth)
  if depth > MAX_DEPTH then
    out.unread = "depth"
    return
  end
  for _, trigger in pairs(triggers or {}) do
    for _, delivery in pairs(trigger.action_delivery or {}) do
      add_delivery(delivery, scale * (trigger.repeat_count or 1), out, depth)
    end
  end
end

-- The damage one shot of `ammo_type` does ({damage = {[type] = amount}, fires = {[name] = true}
-- (the fires it leaves), unread}), times `scale`.
function M.shot_damage(ammo_type, scale)
  local out = { damage = {}, fires = {} }
  add_triggers(ammo_type and ammo_type.action, scale, out, 0)
  return out
end

-- Whether the flat decrease of `resistance` swallows a hit of `amount` (the game's rule, wiki "Damage"):
-- it leaves of it no more than the least share every hit does.
local function swallows(resistance, amount)
  local decrease = resistance and resistance.decrease or 0
  return decrease > 0 and amount <= decrease + 1
end

-- `amount` of one damage type after a resistance (the same rule): the flat decrease first, then the
-- percent; a hit the decrease swallows still does 1 / (2 + d - amount), one of 1 or less 1 / (1 + d).
function M.after_resistance(amount, resistance)
  if not resistance then
    return amount
  end
  local decrease, percent = resistance.decrease or 0, resistance.percent or 0
  if swallows(resistance, amount) then
    return (1 - percent) / (2 + decrease - math.max(1, amount))
  end
  return (amount - decrease) * (1 - percent)
end

-- Whether `resistances` swallow every part of a hit ({[type] = amount}): it hardly hurts.
function M.swallowed(damage, resistances)
  for kind, amount in pairs(damage) do
    if not swallows((resistances or {})[kind], amount) then
      return false
    end
  end
  return true
end

-- A hit ({[type] = amount}) against `resistances` ({[type] = {decrease, percent}}): its damage.
function M.hit_against(damage, resistances)
  local total = 0
  for kind, amount in pairs(damage) do
    total = total + M.after_resistance(amount, (resistances or {})[kind])
  end
  return total
end

-- Ticks between two attacks of enemy `proto`: its cooldown, or a worm's longer animation cycle.
local function attack_interval(proto, attack)
  local cycles = prototypes.mod_data[M.CYCLES]
  local cycle = cycles and cycles.data[proto.name] or 0
  return math.max(attack.cooldown, cycle)
end

-- The damage a second of the fires `fires` an attack of damage modifier `modifier` leaves where it hits, to
-- her (`resistances`): she stands in a fresh splash while it attacks her (it outlasts the attack's cooldown
-- in the base game), one fire of each kind at a time.
local function burn(fires, modifier, resistances)
  local table_of = prototypes.mod_data[M.FIRES]
  local total = 0
  for name in pairs(fires) do
    local fire = table_of and table_of.data[name]
    if fire then
      local hit = {}
      for kind, amount in pairs(fire.damage) do
        hit[kind] = amount * modifier
      end
      total = total + M.hit_against(hit, resistances) * 60 / fire.ticks
    end
  end
  return total
end

-- Her gun and ammo: {round = {[type] = amount}, rate, magazine, category} or nil, error.
function M.her_shot(gun_name, ammo_name, force)
  local gun, ammo = prototypes.item[gun_name], prototypes.item[ammo_name]
  if not (gun and gun.type == "gun") then
    return nil, "no gun " .. tostring(gun_name)
  end
  if not (ammo and ammo.type == "ammo") then
    return nil, "no ammo " .. tostring(ammo_name)
  end
  local category, attack = ammo.ammo_category.name, gun.attack_parameters
  local fits = false
  for _, name in pairs(attack.ammo_categories or {}) do
    fits = fits or name == category
  end
  if not fits then
    return nil, gun_name .. " does not fire " .. ammo_name
  end
  local bonus = (1 + force.get_ammo_damage_modifier(category)) * attack.damage_modifier
  local ammo_type = ammo.get_ammo_type()
  return {
    round = M.shot_damage(ammo_type, bonus).damage,
    rate = 60 / attack.cooldown * (1 + force.get_gun_speed_modifier(category)),
    range = attack.range * (ammo_type and ammo_type.range_modifier or 1),
    magazine = ammo.magazine_size,
    category = category,
  }
end

-- One enemy kind's numbers against her `shot` and her `resistances`.
function M.kind(proto, shot, resistances)
  local hp = proto.get_max_health()
  local per_round = M.hit_against(shot.round, proto.resistances)
  local rounds = per_round > 0 and math.ceil(hp / per_round - 1e-9) or nil
  local row = {
    name = proto.name,
    type = proto.type,
    hp = hp,
    rounds = rounds,
    per_round = per_round,
    magazines = rounds and math.ceil(rounds / shot.magazine),
    seconds = rounds and rounds / shot.rate,
    speed = proto.type == "unit" and proto.speed or nil,
  }
  local attack = proto.attack_parameters
  if attack then
    local hit = M.shot_damage(attack.ammo_type, attack.damage_modifier)
    row.hit = M.hit_against(hit.damage, resistances)
    row.per_second = 60 / attack_interval(proto, attack)
    row.burn = burn(hit.fires, attack.damage_modifier, resistances)
    row.dps = row.hit * row.per_second + row.burn
    row.range = attack.range
    row.unread = hit.unread
  end
  return row
end

-- Her resistances: her armour's, else the character's own.
function M.her_resistances(armor_name)
  local armor = armor_name and prototypes.item[armor_name]
  if armor then
    return armor.resistances
  end
  return prototypes.entity.character.resistances
end

-- Every enemy kind's numbers for her gun, ammo and armour ({kinds = ...}), or nil, error.
function M.table(gun_name, ammo_name, armor_name, force)
  local shot, why = M.her_shot(gun_name, ammo_name, force)
  if not shot then
    return nil, why
  end
  if armor_name and not (prototypes.item[armor_name] and prototypes.item[armor_name].type == "armor") then
    return nil, "no armor " .. armor_name
  end
  local resistances = M.her_resistances(armor_name)
  local kinds = {}
  for _, proto in pairs(prototypes.get_entity_filtered({ { filter = "type", type = M.ENEMY_TYPES } })) do
    kinds[#kinds + 1] = M.kind(proto, shot, resistances)
  end
  table.sort(kinds, function(a, b)
    return a.name < b.name
  end)
  return { round = shot.round, rate = shot.rate, range = shot.range, magazine = shot.magazine, kinds = kinds }
end

-- The numbers by kind name for her combat loop (commands/combat_loop.lua), kept per gun, ammo,
-- armour and the force's bonuses -- a pure function of the prototypes and that key, so the same
-- on every machine: {rate, range, magazine, by_name = {[name] = row}}, or nil, error.
local kept, dangers = {}, {}

-- The kept numbers dropped (a mod or game version changed the prototypes).
function M.reset()
  kept, dangers = {}, {}
end

-- Tiles within which an enemy structure `name` acts on her: a worm's attack range, a spawner's
-- call for help (its defenders join a fight that near); 0 for anything else.
function M.reach(name)
  local proto = prototypes.entity[name]
  if not proto then
    return 0
  end
  if proto.type == "turret" then
    return proto.attack_parameters and proto.attack_parameters.range or 0
  end
  return proto.type == "unit-spawner" and proto.call_for_help_radius or 0
end

-- The largest call for help of any spawner kind (tiles): the units that near one fighting join it.
function M.call_for_help()
  if dangers.call == nil then
    local most = 0
    local spawners = prototypes.get_entity_filtered({ { filter = "type", type = { "unit-spawner" } } })
    for _, proto in pairs(spawners) do
      most = math.max(most, proto.call_for_help_radius or 0)
    end
    dangers.call = most
  end
  return dangers.call
end

-- Tiles round an enemy structure `name` within which it acts on what stands there unprovoked or
-- at a shot (the siting rule's danger, P7/P28): a worm's attack range; a spawner's call for help,
-- or where its units gather (its spawning radius) plus the farthest any of them sees, whichever is
-- farther; 0 for anything else.
function M.danger(name)
  if dangers[name] then
    return dangers[name]
  end
  local proto = prototypes.entity[name]
  local out = proto and proto.type == "turret" and M.reach(name) or 0
  if proto and proto.type == "unit-spawner" then
    local sight = 0
    for _, def in ipairs(proto.result_units or {}) do
      local unit = prototypes.entity[def.unit]
      sight = math.max(sight, unit and unit.vision_distance or 0)
    end
    out = math.max(proto.call_for_help_radius or 0, (proto.spawning_radius or 0) + sight)
  end
  dangers[name] = out
  return out
end

-- The damage a round of `ammo_name` does before resistances (to rank her ammo).
function M.round_damage(ammo_name)
  local ammo = prototypes.item[ammo_name]
  local total = 0
  for _, amount in pairs(ammo and M.shot_damage(ammo.get_ammo_type(), 1).damage or {}) do
    total = total + amount
  end
  return total
end

-- Shots a second times the damage modifier of `gun_name` (to rank her guns).
function M.gun_strength(gun_name)
  local attack = prototypes.item[gun_name] and prototypes.item[gun_name].attack_parameters
  return attack and 60 / attack.cooldown * attack.damage_modifier or 0
end

function M.for_her(gun_name, ammo_name, armor_name, force)
  local category = prototypes.item[ammo_name] and prototypes.item[ammo_name].ammo_category
  local bonus = category and force.get_ammo_damage_modifier(category.name) or 0
  local speed = category and force.get_gun_speed_modifier(category.name) or 0
  local key = table.concat({ gun_name, ammo_name, armor_name or "", bonus, speed }, "|")
  if kept[key] then
    return kept[key]
  end
  local out, why = M.table(gun_name, ammo_name, armor_name, force)
  if not out then
    return nil, why
  end
  out.by_name = {}
  for _, row in ipairs(out.kinds) do
    out.by_name[row.name] = row
  end
  kept[key] = out
  return out
end

return M

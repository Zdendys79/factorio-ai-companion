-- The numbers of a clearing's tools (factorio-ai docs/combat.md 3.5; P28: the backline's gun
-- turrets; his answer to question 5: grenades thrown from the edge of a worm's range and a retreat
-- out of it at once, circling in its range) -- every number from the prototypes and the force's
-- bonuses, none typed in.
--   GRENADE, TURRET       -- the items: the vanilla grenade capsule and gun turret
--   grenade(force)        -- {item, range, cooldown, radius, damage = {[type] = amount}} of one
--                            thrown grenade (its capsule's throw, its projectile's area damage --
--                            data-final-fixes.lua copies that, the run-time API exposes none), or
--                            nil when the game has no such capsule
--   turret(force, ammo)   -- {item, range, rate, round = {[type] = amount}, health, resistances,
--                            magazine} of one gun turret firing `ammo`, or nil
--   armed(turret)         -- whether gun turret `turret` (an entity) can fight now: valid, and with ammo
--                            in it or a target it shoots at (a turret firing its last loaded
--                            magazine is armed though its inventory reads empty)
--   per_hit(damage, proto) -- the damage `damage` does to enemy prototype `proto` (its resistances)
--   hardly_hurts(turret, proto) -- whether the shot of `turret` (turret's answer: the damage research
--                            in it) is swallowed by the resistances of `proto` (combat_numbers.swallowed)
--   side_by_side(turret)  -- the most turrets of which each reaches what bites any other: as many as
--                            stand within its range of one another
--   damage_techs(force, ammo) -- the names of the researches the force can start now that raise that
--                            ammo's damage or the gun turret's (an "ammo-damage" effect of its
--                            category, a "turret-attack" one of the gun turret), sorted
--   lifts(force, ammo)    -- what would lift a refusal of the fight with `ammo` (B1: a refusal names
--                            it): " -- lifted by: " its damage_techs and the
--                            magazines of its category whose turret shot does more damage; "" when none
--   enabled(force, item)  -- whether the force's recipe of `item` is unlocked
--   held(e, item)         -- how many of `item` her body `e` holds in its main inventory
--   any_holds(members, item) -- whether one of the companions `members` ({[cid] = ...}: an order's) holds one
--                            so
--   usable(group, item)   -- whether the companions `group` may use `item` in a clearing: its recipe
--                            is unlocked, or a member holds one
--   worm_stream(name)     -- {lead, speed, radius} of worm `name`'s spit (the speed its aim leads
--                            for, its stream's speed a tick, its splash radius -- data-final-fixes
--                            .lua copies them, the run-time API exposes none), or nil
local u = require("commands.init")
local arms_kept = require("commands.arms_kept")
local numbers = require("commands.combat_numbers")

local M = {}

M.GRENADE = "grenade"
M.TURRET = "gun-turret"
M.AREAS = "ai-companion-projectile-areas"
M.STREAMS = "ai-companion-worm-streams"

-- The projectile one throw of `attack` creates (its ammo type's projectile delivery), or nil.
local function projectile_of(attack)
  for _, trigger in pairs(attack.ammo_type and attack.ammo_type.action or {}) do
    for _, delivery in pairs(trigger.action_delivery or {}) do
      if delivery.type == "projectile" and delivery.projectile then
        return delivery.projectile
      end
    end
  end
  return nil
end

function M.grenade(force)
  local item = prototypes.item[M.GRENADE]
  local action = item and item.capsule_action
  local attack = action and action.type == "throw" and action.attack_parameters
  local projectile = attack and projectile_of(attack)
  local areas = prototypes.mod_data[M.AREAS]
  local area = projectile and areas and areas.data[projectile]
  if not area then
    return nil
  end
  local category = (attack.ammo_categories or {})[1]
  local bonus = (1 + (category and force.get_ammo_damage_modifier(category) or 0)) * attack.damage_modifier
  local damage = {}
  for kind, amount in pairs(area.damage) do
    damage[kind] = amount * bonus
  end
  return {
    item = M.GRENADE,
    range = attack.range,
    cooldown = attack.cooldown,
    radius = area.radius,
    damage = damage,
  }
end

function M.turret(force, ammo_name)
  local proto, ammo = prototypes.entity[M.TURRET], prototypes.item[ammo_name]
  local attack = proto and proto.attack_parameters
  if not (attack and ammo and ammo.type == "ammo") then
    return nil
  end
  local category = ammo.ammo_category.name
  local bonus = (1 + force.get_ammo_damage_modifier(category))
    * (1 + force.get_turret_attack_modifier(M.TURRET))
    * attack.damage_modifier
  return {
    item = M.TURRET,
    range = attack.range,
    rate = 60 / attack.cooldown * (1 + force.get_gun_speed_modifier(category)),
    round = numbers.shot_damage(ammo.get_ammo_type("turret"), bonus).damage,
    health = proto.get_max_health(),
    resistances = proto.resistances,
    magazine = ammo.magazine_size,
  }
end

function M.armed(turret)
  if not turret.valid then
    return false
  end
  return arms_kept.loaded(turret) > 0 or turret.shooting_target ~= nil
end

function M.per_hit(damage, proto)
  return numbers.hit_against(damage, proto.resistances)
end

function M.hardly_hurts(turret, proto)
  return numbers.swallowed(turret.round, proto.resistances)
end

function M.side_by_side(turret)
  local proto = prototypes.entity[turret.item]
  return math.floor(math.pi * (turret.range / 2) ^ 2 / (proto.tile_width * proto.tile_height))
end

-- Whether research `tech` raises the damage of ammo `category` or the gun turret's attack.
local function raises(tech, category)
  for _, effect in ipairs(tech.prototype.effects or {}) do
    if (effect.type == "ammo-damage" and effect.ammo_category == category)
      or (effect.type == "turret-attack" and effect.turret_id == M.TURRET) then
      return true
    end
  end
  return false
end

-- Whether the force can start research `tech` now: not researched, enabled, every prerequisite
-- researched.
local function startable(tech)
  if tech.researched or not tech.enabled then
    return false
  end
  for _, before in pairs(tech.prerequisites) do
    if not before.researched then
      return false
    end
  end
  return true
end

-- The total damage one turret shot of ammo item `item` does (no resistance, no bonus).
local function shot_total(item)
  local total = 0
  for _, amount in pairs(numbers.shot_damage(item.get_ammo_type("turret"), 1).damage) do
    total = total + amount
  end
  return total
end

-- The category of ammo item `ammo_name`, nil when it is no ammo.
local function category_of(ammo_name)
  local ammo = prototypes.item[ammo_name]
  return ammo and ammo.type == "ammo" and ammo.ammo_category.name or nil
end

function M.damage_techs(force, ammo_name)
  local category, names = category_of(ammo_name), {}
  for name, tech in pairs(category and force.technologies or {}) do
    if startable(tech) and raises(tech, category) then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return names
end

function M.lifts(force, ammo_name)
  local ammo, category = prototypes.item[ammo_name], category_of(ammo_name)
  if not category then
    return ""
  end
  local names = {}
  for _, tech in ipairs(M.damage_techs(force, ammo_name)) do
    names[#names + 1] = tech .. " research"
  end
  local own = shot_total(ammo)
  for name, item in pairs(prototypes.get_item_filtered({ { filter = "type", type = "ammo" } })) do
    if item.ammo_category.name == category and shot_total(item) > own then
      names[#names + 1] = name
    end
  end
  table.sort(names)
  return #names > 0 and " -- lifted by: " .. table.concat(names, ", ") or ""
end

function M.worm_stream(name)
  local streams = prototypes.mod_data[M.STREAMS]
  return streams and streams.data[name] or nil
end

function M.enabled(force, item)
  local recipe = force.recipes[item]
  return recipe ~= nil and recipe.enabled
end

function M.held(e, item)
  local main = e.get_main_inventory()
  return main and main.get_item_count(item) or 0
end

function M.any_holds(members, item)
  for cid in pairs(members) do
    local e = u.body(cid)
    if e and M.held(e, item) > 0 then
      return true
    end
  end
  return false
end

function M.usable(group, item)
  if M.enabled(group[1].e.force, item) then
    return true
  end
  for _, m in ipairs(group) do
    if M.held(m.e, item) > 0 then
      return true
    end
  end
  return false
end

return M

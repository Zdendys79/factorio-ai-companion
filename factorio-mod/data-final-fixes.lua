-- The worms' attack cycle for the combat numbers (commands/combat_numbers.lua): a worm spits once
-- per start-attack and end-attack animation, whose speeds (progress a tick) the run-time API does
-- not expose. They are copied here from the prototypes as every mod left them: ticks a cycle.
local cycles = {}
for name, turret in pairs(data.raw.turret or {}) do
  local start, finish = turret.starting_attack_speed, turret.ending_attack_speed
  if start and finish and start > 0 and finish > 0 then
    cycles[name] = 1 / start + 1 / finish
  end
end
data:extend({ { type = "mod-data", name = "ai-companion-turret-attack-cycles", data = cycles } })

-- A projectile's area damage for the grenade technique (commands/combat_tools.lua): the run-time
-- API exposes no projectile's action. Per projectile: the largest radius of its area triggers and
-- the damage of their instant effects ({radius, damage = {[type] = amount}}), as every mod left them.
local function listed(value)
  if value == nil then
    return {}
  end
  return value.type and { value } or value
end
-- The damage of the instant effects of `trigger`'s deliveries added to `damage`.
local function add_area_damage(trigger, damage)
  for _, delivery in ipairs(listed(trigger.action_delivery)) do
    for _, effect in ipairs(delivery.type == "instant" and listed(delivery.target_effects) or {}) do
      local hit = effect.type == "damage" and effect.damage
      if hit and hit.amount > 0 then
        damage[hit.type] = (damage[hit.type] or 0) + hit.amount
      end
    end
  end
end

-- One projectile's area damage ({radius, damage}), or nil when it has none.
local function area_of(projectile)
  local radius, damage = 0, {}
  for _, trigger in ipairs(listed(projectile.action)) do
    if trigger.type == "area" and trigger.radius then
      radius = math.max(radius, trigger.radius)
      add_area_damage(trigger, damage)
    end
  end
  return radius > 0 and next(damage) and { radius = radius, damage = damage } or nil
end

local areas = {}
for name, projectile in pairs(data.raw.projectile or {}) do
  areas[name] = area_of(projectile)
end
data:extend({ { type = "mod-data", name = "ai-companion-projectile-areas", data = areas } })

-- A fire's damage to what stands in it, for the combat numbers (commands/combat_numbers.lua: a spitter's or
-- worm's acid splash burns on after its hit), which the run-time API does not expose: what one hit of it does
-- ({[type] = amount}) and the ticks between two (the game deals the instant damage of a fire's
-- on_damage_tick_effect every 10 ticks, its damage_per_tick every tick).
local EFFECT_TICKS = 10
local function fire_damage(fire)
  local effect = {}
  for _, trigger in ipairs(listed(fire.on_damage_tick_effect)) do
    add_area_damage(trigger, effect)
  end
  if next(effect) then
    return { damage = effect, ticks = EFFECT_TICKS }
  end
  local own = fire.damage_per_tick
  return own and own.amount > 0 and { damage = { [own.type] = own.amount }, ticks = 1 } or nil
end

local fires = {}
for name, fire in pairs(data.raw.fire or {}) do
  fires[name] = fire_damage(fire)
end
data:extend({ { type = "mod-data", name = "ai-companion-fire-damage", data = fires } })

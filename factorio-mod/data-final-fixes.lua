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

-- A fire's damage a tick to what stands in it, for the combat numbers (commands/combat_numbers.lua:
-- a spitter's or worm's acid splash burns on after its hit): its damage_per_tick and the instant
-- damage of its on_damage_tick_effect ({[type] = amount}), which the run-time API does not expose.
local function fire_damage(fire)
  local damage = {}
  local own = fire.damage_per_tick
  if own and own.amount > 0 then
    damage[own.type] = own.amount
  end
  for _, trigger in ipairs(listed(fire.on_damage_tick_effect)) do
    add_area_damage(trigger, damage)
  end
  return next(damage) and damage or nil
end

local fires = {}
for name, fire in pairs(data.raw.fire or {}) do
  fires[name] = fire_damage(fire)
end
data:extend({ { type = "mod-data", name = "ai-companion-fire-damage", data = fires } })

-- A worm's spit for the judge of her circling fight (commands/combat_dodge.lua hit_share): the
-- speed the worm leads its aim for, its stream's speed and the radius its splash hits within --
-- the run-time API exposes no stream -- and the slow its hit's sticker puts on her. Per worm (a
-- turret whose attack delivers a stream): spit_of's record, as every mod left them.
local function stream_of(attack)
  for _, trigger in ipairs(listed(attack and attack.ammo_type and attack.ammo_type.action)) do
    for _, delivery in ipairs(listed(trigger.action_delivery)) do
      if delivery.type == "stream" and delivery.stream then
        return data.raw.stream and data.raw.stream[delivery.stream]
      end
    end
  end
  return nil
end

-- The largest area radius of the stream's actions.
local function splash_radius(stream)
  local radius = 0
  for _, key in ipairs({ "initial_action", "action" }) do
    for _, trigger in ipairs(listed(stream[key])) do
      if trigger.type == "area" and trigger.radius then
        radius = math.max(radius, trigger.radius)
      end
    end
  end
  return radius
end

-- The sticker the stream's actions stick on what they hit (create-sticker), or nil.
local function sticker_of(stream)
  for _, key in ipairs({ "initial_action", "action" }) do
    for _, trigger in ipairs(listed(stream[key])) do
      for _, delivery in ipairs(listed(trigger.action_delivery)) do
        for _, effect in ipairs(listed(delivery.target_effects)) do
          if effect.type == "create-sticker" and data.raw.sticker then
            return data.raw.sticker[effect.sticker]
          end
        end
      end
    end
  end
  return nil
end

-- One worm's spit ({lead, speed, deviation, radius, slow, slow_ticks}: its sticker's movement
-- modifier and duration), or nil when it spits no stream.
local function spit_of(turret)
  local attack = turret.attack_parameters
  local stream = stream_of(attack)
  if not (stream and stream.particle_horizontal_speed and stream.particle_horizontal_speed > 0) then
    return nil
  end
  local sticker = sticker_of(stream)
  return {
    lead = attack.lead_target_for_projectile_speed or 0,
    speed = stream.particle_horizontal_speed,
    deviation = stream.particle_horizontal_speed_deviation or 0,
    radius = splash_radius(stream),
    -- (a sticker's slow: its from-to ramp's start, else its flat modifier)
    slow = sticker and (sticker.target_movement_modifier_from or sticker.target_movement_modifier) or 1,
    slow_ticks = sticker and sticker.duration_in_ticks or 0,
  }
end

local streams = {}
for name, turret in pairs(data.raw.turret or {}) do
  streams[name] = spit_of(turret)
end
data:extend({ { type = "mod-data", name = "ai-companion-worm-streams", data = streams } })

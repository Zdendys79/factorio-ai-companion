-- The fight of a nest's units judged (factorio-ai docs/combat.md 3.5; P28: the backline's turrets
-- kill the units, the companions beside them) -- every number from the prototypes
-- (commands/combat_numbers.lua, commands/combat_tools.lua) and the live structures; for the
-- clearing's judge (commands/nest_safety.lua) and the backline's (commands/nest_backline.lua).
--
-- Why: the units a nest keeps round its spawners come at the group all at once; whether the group
-- and the turrets beside it outlast them while they are killed one by one is one rule, judged in
-- one place for the guns alone and for the guns with the backline.
-- What:
-- - spawned(name, evo): the unit kinds spawner `name` spawns at evolution `evo`;
-- - health_of(group, name, hp): the health of kind `name` to kill (a structure's live `hp`, else
--   the numbers' or the prototype's), or nil and why (logged);
-- - seconds_to_kill(group, name, hp, beside): the seconds the group's guns -- and the turrets
--   `beside` them ({count, turret, on_turret}) -- take to kill it, or nil and why;
-- - swarm_damage(dps, seconds, count): the damage `count` units dealing `dps` together do while
--   they are killed one by one over `seconds` (each lives until its turn: dps x seconds x
--   (count + 1) / (2 count));
-- - above_reserve(group, health): the weakest member's HP above RESERVE_SHARE -- of her max
--   health, or (`health`) of her health now (the units may all go for one member);
-- - defenders_why(group, parts, evo, beside): why every defender of the nest at once (each kind
--   its spawners spawn) takes the group below its reserve or destroys a turret `beside` it (the
--   swarm shared by the turrets and the member), or nil, the rounds the turrets fire and the
--   damage each of them takes (the backline's repair packs);
-- - on_turret(turret): a unit or worm kind's damage a second to the gun turret (its resistances);
-- - cooldown(proto, evo), owned_of(proto), defenders(parts): a spawner's spawn cooldown at `evo`,
--   the units it keeps (owned and owned defensive), the nest's sum of them.
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")

local M = {}

-- The weight of a spawn point list at evolution `evo` (linear between points, the end ones held).
local function weight_at(points, evo)
  local before
  for _, point in ipairs(points or {}) do
    if evo <= point.evolution_factor then
      if not before then
        return point.weight
      end
      local span = point.evolution_factor - before.evolution_factor
      local t = span > 0 and (evo - before.evolution_factor) / span or 1
      return before.weight + t * (point.weight - before.weight)
    end
    before = point
  end
  return before and before.weight or 0
end

-- The unit kinds spawner `name` spawns at evolution `evo`.
function M.spawned(name, evo)
  local out = {}
  local proto = prototypes.entity[name]
  for _, def in ipairs(proto and proto.result_units or {}) do
    if weight_at(def.spawn_points, evo) > 0 then
      out[#out + 1] = def.unit
    end
  end
  return out
end

-- The health of kind `name` to kill: `hp` when given (a structure's live health), else its
-- numbers' (combat_numbers: the prototype's), else its prototype's; or nil and why, logged -- an
-- unknown health is never a fight of no seconds.
function M.health_of(group, name, hp)
  local row = group[1].nums.by_name[name]
  local proto = prototypes.entity[name]
  hp = hp or (row and row.hp) or (proto and proto.get_max_health())
  if hp then
    return hp
  end
  local why = "numbers: no health known for " .. name
  log("[ai-companion] [FAULT] clearing judge: " .. why)
  return nil, why
end

-- Seconds the group's guns -- and the turrets `beside` it (the backline: nest_backline), when given --
-- take to kill `hp` (nil: its kind's, health_of) of kind `name` (whole rounds of their mean damage
-- a round, at their summed rate), or nil and why: none hurts it, or its health is unknown.
function M.seconds_to_kill(group, name, hp, beside)
  local health, unknown = M.health_of(group, name, hp)
  if not health then
    return nil, unknown
  end
  local damage, rate = 0, 0
  for _, m in ipairs(group) do
    local row = m.nums.by_name[name] or {}
    damage = damage + m.nums.rate * (row.per_round or 0)
    rate = rate + m.nums.rate
  end
  local turrets = 0
  if beside then
    turrets = beside.count * beside.turret.rate
    damage = damage + turrets * tools.per_hit(beside.turret.round, prototypes.entity[name])
  end
  if damage <= 0 then
    return nil, "gun: the group's ammo cannot hurt " .. name
  end
  rate = rate + turrets
  return math.ceil(health / (damage / rate) - 1e-9) / rate
end

function M.swarm_damage(dps, seconds, count)
  return count > 0 and dps * seconds * (count + 1) / (2 * count) or 0
end

function M.above_reserve(group, health)
  local least = nil
  for _, m in ipairs(group) do
    local above =
      math.max(0, (health and m.e.health or m.e.max_health) - threat.RESERVE_SHARE * m.e.max_health)
    least = math.min(least or above, above)
  end
  return least or 0
end

-- Why the turrets `beside` the fight fall to `count` units of `name` while the fight's `seconds`
-- (each turret's share of their swarm, as the stand's judge shares it), or nil and that share.
local function turret_falls(beside, name, count, seconds)
  local dps = beside.on_turret({ name = name }) * count
  local on_each = M.swarm_damage(dps, seconds * count, count) / (1 + beside.count)
  if on_each < beside.turret.health then
    return nil, on_each
  end
  local text = "gun: %d %s destroy a gun turret of the backline (%.0f damage, %.0f HP)"
  return string.format(text, count, name, on_each, beside.turret.health)
end

-- Why `count` defenders of kind `name` -- all at once, in touch from the first second (kiting
-- outruns no biter: they run faster than her) -- take the group below its reserve while its guns
-- (and the turrets `beside` it, sharing the swarm) kill them one by one, or nil, the fight's
-- seconds against them and the damage each turret beside it takes.
local function kind_too_strong(group, name, count, beside)
  local seconds, why = M.seconds_to_kill(group, name, nil, beside)
  if not seconds then
    return why
  end
  local dps = 0
  for _, m in ipairs(group) do
    dps = math.max(dps, (m.nums.by_name[name] or {}).dps or 0)
  end
  local share = beside and 1 / (1 + beside.count) or 1
  local damage = M.swarm_damage(dps * count, seconds * count, count) * share
  local hp = M.above_reserve(group)
  if damage >= hp then
    local text = "gun: %d %s kill the group first (%.0f damage in %.1f s, %.0f HP above the reserve)"
    return string.format(text, count, name, damage, seconds * count, hp)
  end
  if not beside then
    return nil, seconds, 0
  end
  local falls, on_each = turret_falls(beside, name, count, seconds)
  return falls, seconds, on_each
end

-- Why the nest's defenders of the kinds its spawners spawn -- all of them (M.defenders) at once --
-- are too strong for the group and the turrets `beside` it (kind_too_strong), or nil; the
-- rounds the turrets fire and the damage each takes (the dearest kind's).
function M.defenders_why(group, parts, evo, beside)
  local count, turret_seconds, on_each = M.defenders(parts), 0, 0
  for _, rec in ipairs(parts) do
    for _, name in ipairs(rec.type == "unit-spawner" and M.spawned(rec.name, evo) or {}) do
      local why, seconds, damage = kind_too_strong(group, name, count, beside)
      if why then
        return why
      end
      turret_seconds, on_each = math.max(turret_seconds, count * seconds), math.max(on_each, damage)
    end
  end
  return nil, beside and turret_seconds * beside.count * beside.turret.rate or 0, on_each
end

-- A spawner's spawn cooldown (ticks) at evolution `evo`: its prototype's, linear from min at 0 to
-- max at 1 (lua-api EnemySpawnerPrototype spawning_cooldown).
function M.cooldown(proto, evo)
  local span = proto.spawn_cooldown
  return span and span.min + (span.max - span.min) * evo or nil
end

-- The units a spawner `proto` keeps round it: its owned and owned defensive ones (module header).
function M.owned_of(proto)
  return (proto.max_count_of_owned_units or 0) + (proto.max_count_of_owned_defensive_units or 0)
end

function M.defenders(parts)
  local count = 0
  for _, rec in ipairs(parts) do
    if rec.type == "unit-spawner" then
      count = count + M.owned_of(prototypes.entity[rec.name])
    end
  end
  return count
end

function M.on_turret(turret)
  local shot = { round = {}, rate = 1, magazine = 1 }
  return function(other)
    return numbers.kind(prototypes.entity[other.name], shot, turret.resistances).dps or 0
  end
end

return M

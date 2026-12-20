-- Whether the companions clear a seen nest safely together (factorio-ai docs/combat.md 3.5; P28:
-- they destroy the enemies' bases together) -- every number from the prototypes
-- (commands/combat_numbers.lua) and the live structures.
--
-- Why: a nest one gun cannot clear may fall to the group's guns firing together, and one the group
-- cannot clear must not be walked into: the group's guns and ammo are judged together.
-- What:
-- - members(): every companion with a valid character and a known role (combat_threat.ROLES),
--   each {cid, c, e, kit, nums} (kit nil: unarmed);
-- - too_strong(name, nums, health): why one enemy kind kills one gun's holder first (the engage
--   rule for one of it), or nil -- the defence's rule for a single companion;
-- - judge(members, parts, evo): why the nest `parts` is not safe for the group now, or nil and the
--   seconds the fight takes. Safe is all of: every member armed; at each worm, every worm whose
--   range covers a member's stand off it (her gun's range less her walk's arrival, u.ARRIVE)
--   fires on that member together while she walks in from its range to her stand and the group's
--   guns kill it, and that takes her no lower
--   than RESERVE_SHARE; every unit kind the spawners spawn at the enemy's evolution now the same
--   against each member, killed by the group's guns; the fight's seconds -- each structure at its
--   live max health, each spawner's owned and owned defensive units of its dearest kind, and the
--   units its spawn cooldown at that evolution adds while they fight -- held by each member's
--   rounds at her rate; a member short of them has her keep raised to that (arms_keep
--   .for_clearing) and the nest waits ("ammo: ..."); worms the guns cannot clear are judged by
--   the worm techniques (commands/nest_technique.lua): judge returns the technique third, or
--   their needs as why ("grenade: ...", "turret: ...", "worm: ...").
local u = require("commands.init")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local ArmsKeep = require("commands.arms_keep")
local technique_rule = require("commands.nest_technique")

local M = {}

function M.members()
  local out = {}
  for cid, c in pairs(storage.companions or {}) do
    local e = c.entity
    if e and e.valid and threat.role(c) then
      local kit = threat.loadout(e)
      local nums = kit and numbers.for_her(kit.gun, kit.ammo, kit.armor, e.force)
      out[#out + 1] = { cid = cid, c = c, e = e, kit = nums and kit, nums = nums }
    end
  end
  table.sort(out, function(a, b)
    return a.cid < b.cid
  end)
  return out
end

function M.too_strong(name, nums, health)
  local row = nums.by_name[name]
  if not (row and row.rounds) then
    return "gun: her ammo cannot hurt " .. name
  end
  local seconds = row.rounds / nums.rate
  if seconds * (row.dps or 0) >= health * (1 - threat.RESERVE_SHARE) then
    return string.format("gun: %s kills her first (%.1f s x %.1f/s)", name, seconds, row.dps or 0)
  end
  return nil
end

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
local function spawned(name, evo)
  local out = {}
  local proto = prototypes.entity[name]
  for _, def in ipairs(proto and proto.result_units or {}) do
    if weight_at(def.spawn_points, evo) > 0 then
      out[#out + 1] = def.unit
    end
  end
  return out
end

-- Seconds the group's guns take to kill `hp` of kind `name`, or nil when none hurts it.
local function seconds_to_kill(group, name, hp)
  local damage = 0
  for _, m in ipairs(group) do
    local row = m.nums.by_name[name] or {}
    damage = damage + m.nums.rate * (row.per_round or 0)
  end
  return damage > 0 and (hp or 0) / damage or nil
end

-- A structure's live max health (evolution raises it), else its prototype's.
local function live_hp(rec, group)
  local entity = game.get_entity_by_unit_number(rec.unit)
  local row = group[1].nums.by_name[rec.name] or {}
  return entity and entity.valid and entity.max_health or row.hp
end

-- Her stand off a structure: her gun's range less her walk's arrival (u.ARRIVE).
function M.stand_off(nums)
  return nums.range - u.ARRIVE
end

-- Why the worms kill a member first (module header), or nil.
local function worms_too_strong(group, parts)
  for _, worm in ipairs(parts) do
    local seconds = worm.type == "turret" and seconds_to_kill(group, worm.name, live_hp(worm, group))
    if worm.type == "turret" and not seconds then
      return "gun: the group's ammo cannot hurt " .. worm.name
    end
    for _, m in ipairs(seconds and group or {}) do
      local fire = 0
      for _, other in ipairs(parts) do
        local row = m.nums.by_name[other.name]
        local covers = row and u.distance(worm, other) <= numbers.reach(other.name) + M.stand_off(m.nums)
        if other.type == "turret" and covers then
          fire = fire + (row.dps or 0)
        end
      end
      -- (her walk in from the worm's range to her stand is spent in its range too)
      local speed = prototypes.entity[m.e.name].running_speed * 60
      local exposed = seconds + math.max(0, numbers.reach(worm.name) - M.stand_off(m.nums)) / speed
      if exposed * fire >= m.e.max_health * (1 - threat.RESERVE_SHARE) then
        local text = "gun: the worms at %s kill #%d first (%.1f s x %.1f/s)"
        return string.format(text, worm.name, m.cid, exposed, fire)
      end
    end
  end
  return nil
end

-- Why a unit kind the spawners spawn kills a member first, or nil.
local function units_too_strong(group, parts, evo)
  for _, rec in ipairs(parts) do
    for _, name in ipairs(rec.type == "unit-spawner" and spawned(rec.name, evo) or {}) do
      local seconds = seconds_to_kill(group, name, (group[1].nums.by_name[name] or {}).hp)
      if not seconds then
        return "gun: the group's ammo cannot hurt " .. name
      end
      for _, m in ipairs(group) do
        local dps = (m.nums.by_name[name] or {}).dps or 0
        if seconds * dps >= m.e.max_health * (1 - threat.RESERVE_SHARE) then
          return string.format("gun: %s kills #%d first (%.1f s x %.1f/s)", name, m.cid, seconds, dps)
        end
      end
    end
  end
  return nil
end

-- A spawner's spawn cooldown (ticks) at evolution `evo`: its prototype's, linear from min at 0 to
-- max at 1 (lua-api EnemySpawnerPrototype spawning_cooldown).
local function cooldown(proto, evo)
  local span = proto.spawn_cooldown
  return span and span.min + (span.max - span.min) * evo or nil
end

-- The seconds of the whole fight (module header), or nil when the spawners spawn faster than the
-- group kills.
local function fight_seconds(group, parts, evo)
  local seconds, respawn = 0, 0
  for _, rec in ipairs(parts) do
    seconds = seconds + (seconds_to_kill(group, rec.name, live_hp(rec, group)) or 0)
    if rec.type == "unit-spawner" then
      local dearest = 0
      for _, unit in ipairs(spawned(rec.name, evo)) do
        local one = seconds_to_kill(group, unit, (group[1].nums.by_name[unit] or {}).hp) or 0
        dearest = math.max(dearest, one)
      end
      local proto = prototypes.entity[rec.name]
      local owned = (proto.max_count_of_owned_units or 0) + (proto.max_count_of_owned_defensive_units or 0)
      seconds = seconds + dearest * owned
      local ticks = cooldown(proto, evo)
      respawn = respawn + (ticks and ticks > 0 and dearest * 60 / ticks or 0)
    end
  end
  -- (the seconds the respawns add each second of the fight: the fight's own length)
  return respawn < 1 and seconds / (1 - respawn) or nil
end

-- Why a member's rounds do not hold the fight (her keep raised), or nil; the turret creep's
-- holder carries its turrets' magazines on top.
local function ammo_short(group, seconds, technique)
  local why
  for _, m in ipairs(group) do
    local extra = technique and technique.holder == m.cid and technique.magazines or 0
    local need = math.ceil(seconds * m.nums.rate) + extra * m.nums.magazine
    if m.kit.rounds < need then
      local magazines = math.ceil(need / m.nums.magazine)
      ArmsKeep.for_clearing(m.c, magazines)
      why = why
        or string.format(
          "ammo: #%d needs %d magazines (%d rounds), holds %d (%d rounds)",
          m.cid,
          magazines,
          need,
          math.floor(m.kit.rounds / m.nums.magazine),
          m.kit.rounds
        )
    end
  end
  return why
end

function M.judge(group, parts, evo)
  if #group == 0 then
    return "no companion"
  end
  for _, m in ipairs(group) do
    if not m.kit then
      return "unarmed: #" .. m.cid
    end
  end
  local technique
  local why = worms_too_strong(group, parts)
  if why then
    technique, why = technique_rule.judge(group, parts, function(worm)
      return live_hp(worm, group)
    end, why)
  end
  why = why or units_too_strong(group, parts, evo)
  if why then
    return why
  end
  local seconds = fight_seconds(group, parts, evo)
  if not seconds then
    return "gun: the nest spawns faster than the group kills"
  end
  why = ammo_short(group, seconds, technique)
  if why then
    return why
  end
  return nil, seconds, technique
end

return M

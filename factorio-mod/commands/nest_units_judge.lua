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
-- - group_damage(group, seconds, at_nest, worm_fire): the damage a read group (combat_threat.read) does in a
--   fight of `seconds`: its units as a swarm, its worms the whole fight (no round of it is counted for them);
--   `at_nest`: as in pack_on_group; `worm_fire`(worm of it): the damage a second it really does, else whole;
-- - pack_on_group(group, name, count, beside, at_nest): the damage `count` units of kind `name` do to the
--   group -- all at once, in touch from the first second (kiting outruns no biter: they are faster) --
--   while its guns (and the turrets `beside` it, sharing the swarm) kill them one by one, and the
--   seconds one of them takes; or nil and why none is killed; `at_nest`: the units rest at their nest and
--   the guns alone fight them -- they do the share of it measured there (AT_NEST);
-- - in_parts(parts, near): whether the units the fight meets come so: a nest's own (`near.nest`: of an order
--   whose spawners may have fallen since) with no camp's among them, no more than were measured
--   (AT_NEST_MOST), at a nest whose units won no fight (`near.whole`: nest_strength.won);
-- - spare_health(e, health): one body's HP above RESERVE_SHARE of its max health -- of `health`,
--   its health now by default; below 0 under the reserve;
-- - killable(e, group, kit, nums, health): whether she kills a read `group` alone above her reserve, and the
--   seconds: her rounds cover it and its damage while they fall leaves her that;
-- - above_reserve(group, health): the weakest member's HP above RESERVE_SHARE -- of her max
--   health, or (`health`) of her health now (the units may all go for one member);
-- - kinds_of(parts, evo, near): the names of the unit kinds the fight meets: those the spawners of `parts`
--   spawn at `evo` and those seen near (`near.names`);
-- - counted(list): how many of each kind the units `list` are (name -> count);
-- - at_strength(count, strength): `count` units that proved so strong (nest_strength), as units;
-- - fought(parts, near): the units the fight meets -- the spawners' defenders (what they keep and
--   send again) or the units seen there (`near`: nest_crowd.near), whichever is more, and the booked
--   camps near -- at the strength they proved (`near.strength`; nil: as reckoned);
-- - at_worms(group, parts, evo, near): how many of them meet the group at the worms of `parts`, as they were
--   counted, no strength they proved in it: all of them (fought), but none where no spawner sends more and
--   each member's gun alone kills every one on its way in to her -- she goes on as if nobody were there;
-- - defenders_why(group, parts, evo, beside, near): why every unit the fight meets (fought) at
--   once -- each kind its spawners spawn or seen near it -- takes the group below its reserve (of
--   her max health; `near.now`: of her health now -- a fight met at once, no heal before it) or
--   destroys a turret `beside` it (the pack at the turret it reaches, less those killed on its way
--   in from beyond the turret's range: the units' speed and attack range), or nil, the
--   rounds the turrets fire, the damage each of them takes (the backline's repair packs) and the
--   seconds the units take to be killed;
-- - hold_alone(turret, crowd, count): whether `count` gun turrets, with no companion beside them, lose
--   none to the units `crowd` (name -> count) coming at once, each kind in its own number (the same
--   pack_damage; a kind their ammo cannot hurt is held by none) --, and the rounds the fight takes: a
--   place an unarmed flight may end at (commands/combat_refuge.lua saves_at);
-- - turrets_alone(turret, crowd, most): the fewest gun turrets that hold alone (hold_alone): what a side
--   of the base needs (commands/guard_need.lua); `most` when fewer do not;
-- - survives_beside(member, crowd, beside): whether `member` lives when the units `crowd` (name -> count)
--   come at once at her and the turrets `beside` her -- her share of the pack's bites (the same
--   pack_damage: those killed on their way in under the fire bite nothing) --, and the rounds the
--   fight takes: a place a flight from faster units may end at (commands/combat_refuge.lua saves_at);
-- - on_turret(turret): a unit or worm kind's damage a second to the gun turret (its resistances), without the
--   burn of its splash: an acid puddle hurts what walks alone (data/base: trigger_target_mask "ground-unit");
-- - cooldown(proto, evo), owned_of(proto), defenders(parts): a spawner's spawn cooldown at `evo`,
--   the units it keeps (owned and owned defensive), the nest's sum of them.
local faults = require("commands.faults")
local numbers = require("commands.combat_numbers")
local spawn_mix = require("commands.spawn_mix")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")

local M = {}

-- The share of the pack's reckoned damage the units of a nest really do, over a whole fight there, to a
-- group whose guns alone fight them: they come in parts, those shot or passed, never all at once. By kind,
-- measured in the combat arena (factorio-ai docs/combat.md 5: the worst-hit member at most 0.15 of it)
-- with up to AT_NEST_MOST units; a kind or a number not measured there counts whole.
M.AT_NEST = { ["small-biter"] = 0.2 }
local AT_NEST_MOST = 42

-- The unit kinds spawner `name` spawns at evolution `evo`, by name.
function M.spawned(name, evo)
  local out = {}
  for unit in pairs(spawn_mix.of(name, evo)) do
    out[#out + 1] = unit
  end
  table.sort(out)
  return out
end

-- The health of kind `name` to kill: `hp` when given (a structure's live health), else its
-- numbers' (combat_numbers: the prototype's), else its prototype's; or nil and why, logged -- an
-- unknown health is never a fight of no seconds.
function M.health_of(group, name, hp)
  local row = group[1] and group[1].nums.by_name[name] -- (no member: turrets alone)
  local proto = prototypes.entity[name]
  hp = hp or (row and row.hp) or (proto and proto.get_max_health())
  if hp then
    return hp
  end
  local why = "numbers: no health known for " .. name
  faults.play_fault(why, "clearing judge")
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

-- The damage a second of `group` its units of a measured kind do not do at their nest (AT_NEST).
local function held_back(group)
  local dps = 0
  for _, unit in ipairs(group.units) do
    dps = dps + (unit.row.dps or 0) * (1 - (M.AT_NEST[unit.entity.name] or 1))
  end
  return dps
end

function M.group_damage(group, seconds, at_nest, worm_fire)
  local worms, fire = 0, 0
  for _, one in ipairs(group.worms or {}) do
    worms = worms + (one.row.dps or 0)
    fire = fire + (worm_fire and worm_fire(one) or one.row.dps or 0)
  end
  local pack = (group.dps or 0) - worms - (at_nest and held_back(group) or 0)
  return M.swarm_damage(pack, seconds, #group.units) + fire * seconds
end

function M.spare_health(e, health)
  return (health or e.health) - threat.RESERVE_SHARE * e.max_health
end

function M.killable(e, group, kit, nums, health)
  if not (kit and nums) or group.immune or group.rounds > kit.rounds then
    return false
  end
  local seconds = group.rounds / nums.rate
  return M.group_damage(group, seconds) < M.spare_health(e, health), seconds
end

function M.above_reserve(group, health)
  local least = nil
  for _, m in ipairs(group) do
    local above = math.max(0, M.spare_health(m.e, health and m.e.health or m.e.max_health))
    least = math.min(least or above, above)
  end
  return least or 0
end

-- Of the pack's kind `kind` ({name, count, seconds}) those killed on their way in to the guns that reach
-- `range` tiles, from beyond them (the prototypes': the unit's speed, its attack's range), while the fire
-- is shared by the whole pack, killed in `total` seconds.
local function killed_on_way(range, kind, total)
  local proto = prototypes.entity[kind.name]
  local speed = proto and proto.speed or 0
  if speed <= 0 or total <= 0 then
    return kind.count
  end
  local reach = proto.attack_parameters and proto.attack_parameters.range or 0
  local seconds = math.max(0, range - reach) / (speed * 60)
  return math.min(kind.count, math.floor(seconds * kind.count / total))
end

-- The seconds the units of the pack `pack` take to be killed one after the other (pack_damage).
local function seconds_of(pack)
  local total = 0
  for _, kind in ipairs(pack) do
    total = total + kind.count * kind.seconds
  end
  return total
end

-- The damage a gun turret `beside` the fight takes from the pack `pack` -- a list of its kinds, {name,
-- count, seconds}: each unit of it killed in `seconds` by the turrets and the guns, one after the other
-- --, and how many are killed on their way in: the pack comes at it together; those killed on the way
-- bite nothing, the rest bite the turret they reach first, all of them on it (no turret repairs
-- itself), until each one's turn.
local function pack_damage(beside, pack)
  local total = seconds_of(pack)
  local left, dps, seconds, killed = 0, 0, 0, 0
  for _, kind in ipairs(pack) do
    local before = killed_on_way(beside.turret.range, kind, total)
    local biting = kind.count - before
    left, killed = left + biting, killed + before
    dps = dps + beside.on_turret({ name = kind.name }) * biting
    seconds = seconds + kind.seconds * biting
  end
  return M.swarm_damage(dps, seconds, left), killed
end

-- Why a gun turret `beside` the fight falls to `count` units of `name`, each killed in `seconds`
-- (pack_damage), or nil and the damage it takes.
local function turret_falls(beside, name, count, seconds)
  local on_one, before = pack_damage(beside, { { name = name, count = count, seconds = seconds } })
  if on_one < beside.turret.health then
    return nil, on_one
  end
  local text = "gun: %d %s destroy a gun turret of the backline (%d killed on their way in, %.0f "
    .. "damage, %.0f HP)"
  return string.format(text, count, name, before, on_one, beside.turret.health)
end

-- The units `crowd` (name -> count) as pack_damage's pack, killed by the guns of `group` and the turrets
-- `beside` it; nil when nothing there hurts one of them.
local function pack_of(group, crowd, beside)
  local pack = {}
  for name, count in pairs(crowd) do
    local seconds = M.seconds_to_kill(group, name, nil, beside)
    if not seconds then
      return nil
    end
    pack[#pack + 1] = { name = name, count = count, seconds = seconds }
  end
  return pack
end

-- The rounds fired until the pack `pack` is dead: by guns of `rate` rounds a second and `count` gun
-- turrets `turret` beside them.
local function rounds_for(pack, rate, turret, count)
  return seconds_of(pack) * (rate + count * turret.rate)
end

function M.hold_alone(turret, crowd, count)
  local beside = { turret = turret, count = count, on_turret = M.on_turret(turret) }
  local pack = pack_of({}, crowd, beside)
  if not pack then
    return false, 0
  end
  return pack_damage(beside, pack) < turret.health, rounds_for(pack, 0, turret, count)
end

function M.survives_beside(member, crowd, beside)
  local pack = pack_of({ member }, crowd, beside)
  if not pack then
    return false, 0
  end
  local bites = pack_damage({ turret = beside.turret, on_turret = function(unit)
    return (member.nums.by_name[unit.name] or {}).dps or 0
  end }, pack) / (1 + beside.count)
  return bites < member.e.health, rounds_for(pack, member.nums.rate, beside.turret, beside.count)
end

-- The fewest by halving: more turrets kill each unit sooner, so a number that holds is held by every
-- larger one.
function M.turrets_alone(turret, crowd, most)
  local too_few, enough = 0, most
  while enough - too_few > 1 do
    local middle = math.floor((too_few + enough) / 2)
    if M.hold_alone(turret, crowd, middle) then
      enough = middle
    else
      too_few = middle
    end
  end
  return enough
end

function M.pack_on_group(group, name, count, beside, at_nest)
  local seconds, why = M.seconds_to_kill(group, name, nil, beside)
  if not seconds then
    return nil, why
  end
  local dps = 0
  for _, m in ipairs(group) do
    dps = math.max(dps, (m.nums.by_name[name] or {}).dps or 0)
  end
  local share = beside and 1 / (1 + beside.count) or at_nest and M.AT_NEST[name] or 1
  return M.swarm_damage(dps * count, seconds * count, count) * share, seconds
end

-- Why `count` defenders of kind `name` (pack_on_group) take the group below its reserve, or nil, the
-- seconds one of them takes to be killed and the damage each turret beside it takes; `now`: the reserve
-- from her health now (above_reserve); `at_nest`: they rest at their nest (pack_on_group).
local function kind_too_strong(group, name, count, beside, now, at_nest)
  local damage, seconds = M.pack_on_group(group, name, count, beside, at_nest)
  if not damage then
    return seconds -- (why nothing there kills it)
  end
  local hp = M.above_reserve(group, now)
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

-- The kinds the fight meets: each kind the nest's spawners spawn at `evo` and each kind of the
-- units seen near it (`near.names`), once each.
function M.kinds_of(parts, evo, near)
  local out, seen = {}, {}
  local function add(name)
    if not seen[name] then
      seen[name], out[#out + 1] = true, name
    end
  end
  for _, rec in ipairs(parts) do
    for _, name in ipairs(rec.type == "unit-spawner" and M.spawned(rec.name, evo) or {}) do
      add(name)
    end
  end
  for name in pairs(near and near.names or {}) do
    add(name)
  end
  return out
end

function M.at_strength(count, strength)
  return math.ceil(count * strength - 1e-9)
end

function M.fought(parts, near)
  local live = near and near.live or 0
  local count = math.max(M.defenders(parts), live) + (near and near.booked or 0)
  return M.at_strength(count, near and near.strength or 1)
end

-- Whether member `m` alone kills all `count` units of kind `name` before one of them reaches her.
local function none_reaches(m, name, count)
  local seconds = M.seconds_to_kill({ m }, name)
  local kind = { name = name, count = count, seconds = seconds }
  return seconds ~= nil and killed_on_way(m.nums.range, kind, count * seconds) == count
end

function M.at_worms(group, parts, evo, near)
  local count = M.fought(parts, { live = near.live, booked = near.booked })
  if M.defenders(parts) > 0 then
    return count
  end
  for _, name in ipairs(M.kinds_of(parts, evo, near)) do
    for _, m in ipairs(group) do
      if not none_reaches(m, name, count) then
        return count
      end
    end
  end
  return 0
end

function M.in_parts(parts, near)
  if near and (near.whole or (near.booked or 0) > 0) then
    return false
  end
  local count = M.defenders(parts)
  return (near and near.nest or count > 0) and math.max(count, near and near.live or 0) <= AT_NEST_MOST
end

function M.defenders_why(group, parts, evo, beside, near)
  local count, longest, on_each = M.fought(parts, near), 0, 0
  local at_nest = M.in_parts(parts, near)
  for _, name in ipairs(M.kinds_of(parts, evo, near)) do
    local why, seconds, damage = kind_too_strong(group, name, count, beside, near and near.now, at_nest)
    if why then
      return why
    end
    longest, on_each = math.max(longest, count * seconds), math.max(on_each, damage)
  end
  return nil, beside and longest * beside.count * beside.turret.rate or 0, on_each, longest
end

function M.counted(list)
  local names = {}
  for _, unit in ipairs(list) do
    names[unit.name] = (names[unit.name] or 0) + 1
  end
  return names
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
    local row = numbers.kind(prototypes.entity[other.name], shot, turret.resistances)
    return (row.dps or 0) - (row.burn or 0)
  end
end

return M

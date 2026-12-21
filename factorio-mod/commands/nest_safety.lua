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
--   seconds the fight takes. Safe is all of: every member armed; a nest with a worm among its
--   parts only with a worm technique and its items in hand (below: never a gun fight in a worm's
--   range); every unit kind the spawners spawn at the enemy's evolution now, all the
--   nest's defenders of it at once, takes the group no lower than its reserve while its guns kill
--   them one by one (swarm_damage, above_reserve) -- the turret creep's turrets standing armed at
--   the nest now fighting them too (nest_technique.beside: their fire counted, the swarm shared
--   with them, none of them destroyed, their rounds holding their share); the fight's seconds --
--   each structure at its live max health, each spawner's owned and owned defensive units of its
--   dearest kind, and the units its spawn cooldown at that evolution adds while they fight --
--   held by each member's rounds at her rate; a member short of them has her keep raised to that
--   (arms_keep.for_clearing) and the nest waits ("ammo: ..."); every worm part is judged by the worm
--   techniques (commands/nest_technique.lua): judge returns the technique third, or their needs
--   as why ("grenade: ...", "turret: ...", "worm: ...") -- the missing items go into her keep;
-- - swarm_damage(dps, seconds, count): the damage `count` units dealing `dps` together do while
--   they are killed one by one over `seconds` (each lives until its turn: dps x seconds x
--   (count + 1) / (2 count));
-- - above_reserve(group, health): the weakest member's HP above RESERVE_SHARE -- of her max
--   health, or (`health`) of her health now (the units may all go for one member);
-- - UPGRADES: a refusal for the group's guns, or for a worm no technique covers by her armour,
--   asks for the first arms of these a member lacks whose recipe is unlocked ("arms: #cid needs 1
--   item (gun: ...)": SMG, light, heavy armour);
-- - judge_camp(group, names): the same judge for a camp (commands/roam_book.lua: units camped on
--   one place, `names` their counts by name): armed, the units' swarm, the rounds;
-- - note_stalemate(order, left): a fight that ended in a stalemate booked for the next judge of
--   its parts (P28: re-judged with the fight it measured): the ticks it fought over the ticks the
--   judge counted for it (order.span / ENGAGE_SLACK), scaled to the whole nest by the share of its
--   parts killed (at least one: the least that was about to fall) -- compounded onto the ratio
--   the span already held (storage.nest_measured[unit]); the judge's fight seconds are multiplied
--   by the largest ratio of its parts, so the rounds it asks for grow ("ammo: ..."). The
--   stalemates of each part are counted with the arms they were fought with
--   (storage.nest_stalemates[unit] = {count, arms}); a fight that would repeat one with nothing
--   changed -- every member's gun, ammo and armour the same, no more rounds, no higher damage or
--   shooting-speed research level of her ammo, the same worm technique -- is refused: the first
--   unlocked arms a member lacks ("arms: ..."), else "stuck: ..." (the controller wishes the
--   research that changes it);
-- - defenders(parts): the units the judge counts at the nest -- every spawner's owned and owned
--   defensive units (the clearing's expected fight: commands/nest_clear.lua expects).
local u = require("commands.init")
local numbers = require("commands.combat_numbers")
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")
local ArmsKeep = require("commands.arms_keep")
local technique_rule = require("commands.nest_technique")
local tools = require("commands.combat_tools")

local M = {}

-- (P28, his answer 5: a worm is killed by turret creep or by grenades and a timely retreat --
-- never by a gun fight in its range)
local WORM_RULE = "a worm is fought only by turret creep or grenades"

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

-- The health of kind `name` to kill: `hp` when given (a structure's live health), else its
-- numbers' (combat_numbers: the prototype's), else its prototype's; or nil and why, logged -- an
-- unknown health is never a fight of no seconds.
local function health_of(group, name, hp)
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

-- Seconds the group's guns -- and the turrets `beside` it (nest_technique.beside), when given --
-- take to kill `hp` (nil: its kind's, health_of) of kind `name` (whole rounds of their mean damage
-- a round, at their summed rate), or nil and why: none hurts it, or its health is unknown.
local function seconds_to_kill(group, name, hp, beside)
  local health, unknown = health_of(group, name, hp)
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

-- A structure's live max health (evolution raises it), else its kind's (health_of).
local function live_hp(rec, group)
  local entity = nest_book.entity_of(rec.unit)
  return entity and entity.valid and entity.max_health or health_of(group, rec.name)
end

-- Her stand off a structure: her gun's range less her walk's arrival (u.ARRIVE).
function M.stand_off(nums)
  return nums.range - u.ARRIVE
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
-- (each turret's share of their swarm, as the stand's judge shares it), or nil.
local function turret_falls(beside, name, count, seconds)
  local dps = beside.on_turret({ name = name }) * count
  local on_each = M.swarm_damage(dps, seconds * count, count) / (1 + beside.count)
  if on_each < beside.turret.health then
    return nil
  end
  local text = "gun: %d %s destroy a gun turret of the creep (%.0f damage, %.0f HP)"
  return string.format(text, count, name, on_each, beside.turret.health)
end

-- Why `count` defenders of kind `name` -- all at once, in touch from the first second (kiting
-- outruns no biter: they run faster than her) -- take the group below its reserve while its guns
-- (and the turrets `beside` it, sharing the swarm) kill them one by one, or nil and the fight's
-- seconds against them.
local function kind_too_strong(group, name, count, beside)
  local seconds, why = seconds_to_kill(group, name, nil, beside)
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
  return beside and turret_falls(beside, name, count, seconds) or nil, seconds
end

-- Why the nest's defenders of the kinds its spawners spawn -- all of them (M.defenders) at once --
-- are too strong for the group and the turrets `beside` it (kind_too_strong), or nil; and the
-- rounds the turrets fire (the dearest kind's).
local function defenders_why(group, parts, evo, beside)
  local count, turret_seconds = M.defenders(parts), 0
  for _, rec in ipairs(parts) do
    for _, name in ipairs(rec.type == "unit-spawner" and spawned(rec.name, evo) or {}) do
      local why, seconds = kind_too_strong(group, name, count, beside)
      if why then
        return why
      end
      turret_seconds = math.max(turret_seconds, count * seconds)
    end
  end
  return nil, beside and turret_seconds * beside.count * beside.turret.rate or 0
end

-- Why the nest's defenders are too strong for the group (defenders_why), or nil: with the turret
-- creep's turrets standing armed at the nest now (nest_technique.beside) while their rounds hold
-- their share, else with the group's guns alone.
local function units_too_strong(group, parts, evo)
  local beside = technique_rule.beside(group, parts)
  if beside then
    local why, rounds = defenders_why(group, parts, evo, beside)
    if not why and rounds <= beside.rounds then
      return nil
    end
  end
  return (defenders_why(group, parts, evo, nil))
end

-- A spawner's spawn cooldown (ticks) at evolution `evo`: its prototype's, linear from min at 0 to
-- max at 1 (lua-api EnemySpawnerPrototype spawning_cooldown).
local function cooldown(proto, evo)
  local span = proto.spawn_cooldown
  return span and span.min + (span.max - span.min) * evo or nil
end

-- The units a spawner `proto` keeps round it: its owned and owned defensive ones (module header).
local function owned_of(proto)
  return (proto.max_count_of_owned_units or 0) + (proto.max_count_of_owned_defensive_units or 0)
end

function M.defenders(parts)
  local count = 0
  for _, rec in ipairs(parts) do
    if rec.type == "unit-spawner" then
      count = count + owned_of(prototypes.entity[rec.name])
    end
  end
  return count
end

-- The seconds the guns take to kill kind `name` (`hp`: as seconds_to_kill) -- 0 for one they do
-- not hurt (a worm: its technique's seconds count it) --, or nil and why its health is unknown.
local function gun_seconds(group, name, hp)
  local seconds, why = seconds_to_kill(group, name, hp)
  if seconds or not why:find("^numbers:") then
    return seconds or 0
  end
  return nil, why
end

-- The seconds of the whole fight (module header), or nil and why: the spawners spawn faster than
-- the group kills, or a kind's health is unknown.
local function fight_seconds(group, parts, evo)
  local seconds, respawn = 0, 0
  for _, rec in ipairs(parts) do
    local own, why = gun_seconds(group, rec.name, live_hp(rec, group))
    if not own then
      return nil, why
    end
    seconds = seconds + own
    if rec.type == "unit-spawner" then
      local dearest = 0
      for _, unit in ipairs(spawned(rec.name, evo)) do
        local one, unknown = gun_seconds(group, unit, nil)
        if not one then
          return nil, unknown
        end
        dearest = math.max(dearest, one)
      end
      local proto = prototypes.entity[rec.name]
      seconds = seconds + dearest * owned_of(proto)
      local ticks = cooldown(proto, evo)
      respawn = respawn + (ticks and ticks > 0 and dearest * 60 / ticks or 0)
    end
  end
  -- (the seconds the respawns add each second of the fight: the fight's own length)
  if respawn >= 1 then
    return nil, "gun: the nest spawns faster than the group kills"
  end
  return seconds / (1 - respawn)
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

-- The arms that make a group refused for its guns stronger, in their order: her gun, then her
-- armour (light, then heavy); one is asked only when its recipe is unlocked and she has neither it
-- nor one that supersedes it (in her inventory or her slots).
M.UPGRADES = {
  { item = "submachine-gun" },
  { item = "light-armor", above = { "heavy-armor" } },
  { item = "heavy-armor" },
}

local function has(e, item)
  local n = 0
  for _, kind in ipairs({
    defines.inventory.character_main,
    defines.inventory.character_guns,
    defines.inventory.character_armor,
  }) do
    local inv = e.get_inventory(kind)
    n = n + (inv and inv.get_item_count(item) or 0)
  end
  return n > 0
end

local function lacks(m, upgrade)
  local recipe = m.e.force.recipes[upgrade.item]
  if not (recipe and recipe.enabled) or has(m.e, upgrade.item) then
    return false
  end
  for _, better in ipairs(upgrade.above or {}) do
    if has(m.e, better) then
      return false
    end
  end
  return true
end

-- A refusal for the group's guns (`why`), a stalemate with nothing changed, or for a worm no
-- technique covers by her armour, as the
-- first arms a member lacks ("arms: #cid needs 1 item (why)": made for her, clearing_kit), or nil
-- when every unlocked one is had.
local function arms_short(group, why)
  local armour = why:sub(1, 5) == "worm:" and why:find("(armour)", 1, true)
  if why:sub(1, 4) ~= "gun:" and why:sub(1, 6) ~= "stuck:" and not armour then
    return nil
  end
  for _, upgrade in ipairs(M.UPGRADES) do
    for _, m in ipairs(group) do
      if lacks(m, upgrade) then
        return string.format("arms: #%d needs 1 %s (%s)", m.cid, upgrade.item, why)
      end
    end
  end
  return nil
end

-- Whether a part of the fight is a worm.
local function has_worm(parts)
  for _, rec in ipairs(parts) do
    if rec.type == "turret" then
      return true
    end
  end
  return false
end

-- Why the group cannot fight at all (no member, one unarmed), or nil.
local function unarmed(group)
  if #group == 0 then
    return "no companion"
  end
  for _, m in ipairs(group) do
    if not m.kit then
      return "unarmed: #" .. m.cid
    end
  end
  return nil
end

-- The largest measured ratio of the parts (note_stalemate), 1 with none.
local function measured(parts)
  local book, ratio = storage.nest_measured or {}, 1
  for _, rec in ipairs(parts) do
    ratio = math.max(ratio, book[rec.unit] or 1)
  end
  return ratio
end

-- The force's damage and shooting-speed bonus of member `m`'s ammo category (research levels).
local function bonuses(m)
  local category = prototypes.item[m.kit.ammo] and prototypes.item[m.kit.ammo].ammo_category
  if not category then
    return 0, 0
  end
  return m.e.force.get_ammo_damage_modifier(category.name), m.e.force.get_gun_speed_modifier(category.name)
end

-- The arms of each member of `group` (cid -> {gun, ammo, armor, rounds, damage, speed}: damage and
-- speed the research bonuses of her ammo) and the worm technique's kind: what a fight is fought
-- with (an order's, booked at its start: order.arms).
function M.arms_of(group, technique)
  local arms = {}
  for _, m in ipairs(group) do
    if m.kit then
      local damage, speed = bonuses(m)
      arms[m.cid] = {
        gun = m.kit.gun,
        ammo = m.kit.ammo,
        armor = m.kit.armor,
        rounds = m.kit.rounds,
        damage = damage,
        speed = speed,
      }
    end
  end
  return { members = arms, technique = technique and technique.kind or nil }
end

-- The members of `order` (M.members) as they stand now.
local function members_of(order)
  local group = {}
  for _, m in ipairs(M.members()) do
    if order.members[m.cid] then
      group[#group + 1] = m
    end
  end
  return group
end

function M.note_stalemate(order, left)
  local planned = (order.span or 0) / threat.ENGAGE_SLACK
  local fought = order.fought and game.tick - order.fought or 0
  if not order.parts or #order.parts == 0 or planned <= 0 or fought <= 0 then
    return
  end
  local killed = math.max(#order.parts - (left or #order.parts), 1)
  -- (measured against the span the stored ratio already lengthened: compounded)
  local ratio = measured(order.parts) * math.max(fought * #order.parts / killed / planned, 1)
  local arms = order.arms or M.arms_of(members_of(order), order.technique)
  storage.nest_measured = storage.nest_measured or {}
  storage.nest_stalemates = storage.nest_stalemates or {}
  for _, rec in ipairs(order.parts) do
    storage.nest_measured[rec.unit] = ratio
    local count = (storage.nest_stalemates[rec.unit] or {}).count or 0
    storage.nest_stalemates[rec.unit] = { count = count + 1, arms = arms }
  end
end

-- Whether member `m`'s arms differ from `was` (her arms at the stalemate): another gun, ammo or
-- armour, more rounds, or a higher damage or shooting-speed research level.
local function changed(m, was)
  if not was or m.kit.gun ~= was.gun or m.kit.ammo ~= was.ammo or m.kit.armor ~= was.armor then
    return true
  end
  local damage, speed = bonuses(m)
  return m.kit.rounds > was.rounds or damage > (was.damage or 0) or speed > (was.speed or 0)
end

-- Why the fight would repeat a stalemate of a part with nothing changed (module header), or nil.
local function repeated(group, parts, technique)
  local book = storage.nest_stalemates or {}
  for _, rec in ipairs(parts) do
    local last = book[rec.unit]
    local same = last ~= nil and last.arms.technique == (technique and technique.kind or nil)
    for _, m in ipairs(group) do
      same = same and not changed(m, last.arms.members[m.cid])
    end
    if same then
      local text = "stuck: the fight at %s (%.0f,%.0f) stalemated %d time(s) and nothing has changed"
      return string.format(text .. " since (arms, rounds, technique)", rec.name, rec.x, rec.y, last.count)
    end
  end
  return nil
end

function M.judge(group, parts, evo)
  local why = unarmed(group)
  if why then
    return why
  end
  local technique
  why = has_worm(parts) and WORM_RULE or nil
  if why then
    technique, why = technique_rule.judge(group, parts, function(worm)
      return live_hp(worm, group)
    end, why)
  end
  why = why or units_too_strong(group, parts, evo)
  if why then
    return arms_short(group, why) or why
  end
  local seconds, unwon = fight_seconds(group, parts, evo)
  if not seconds then
    return unwon
  end
  seconds = seconds * measured(parts)
  why = ammo_short(group, seconds, technique)
  if why then
    return why
  end
  why = repeated(group, parts, technique)
  if why then
    return arms_short(group, why) or why
  end
  return nil, seconds, technique
end

-- Why the camp's units (`names`: their counts by name) -- all at once, in touch from the first
-- second -- take the group below its reserve while its guns kill them one by one, or nil and the
-- fight's seconds.
local function camp_fight(group, names)
  local count, seconds, dps = 0, 0, 0
  for name, n in pairs(names) do
    local one, why = seconds_to_kill(group, name, nil)
    if not one then
      return why
    end
    local most = 0
    for _, m in ipairs(group) do
      most = math.max(most, (m.nums.by_name[name] or {}).dps or 0)
    end
    count, seconds, dps = count + n, seconds + one * n, dps + most * n
  end
  local damage, hp = M.swarm_damage(dps, seconds, count), M.above_reserve(group, true)
  if damage >= hp then
    local text = "gun: the camp's %d units kill the group first (%.0f damage in %.1f s, "
      .. "%.0f HP above the reserve)"
    return string.format(text, count, damage, seconds, hp)
  end
  return nil, seconds
end

-- Why the group does not clear a camp of `names` (unit counts by name) safely together, or nil
-- and the fight's seconds -- armed, its units known, the units' swarm against the guns together,
-- each member's rounds for the whole fight (her keep raised when short), the arms that make it
-- safe asked.
function M.judge_camp(group, names)
  local why = unarmed(group)
  if why then
    return why
  end
  if next(names or {}) == nil then
    return "the camp's units are not known by name: no fight is judged on none"
  end
  local seconds
  why, seconds = camp_fight(group, names)
  if why then
    return arms_short(group, why) or why
  end
  why = ammo_short(group, seconds, nil)
  if why then
    return why
  end
  return nil, seconds
end

return M

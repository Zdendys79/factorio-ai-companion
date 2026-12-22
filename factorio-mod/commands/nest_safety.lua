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
-- - judge(members, parts, evo, gather): why the nest `parts` is not safe for the group now, or nil,
--   the seconds the fight takes, its worm technique and its backline. Safe is all of: every member
--   armed; a nest with a worm among its parts only with a worm technique and its items in hand
--   (commands/nest_technique.lua: circling with her gun, else grenades -- never a gun fight
--   standing in a worm's range, never static turrets: the needs as why, "grenade: ...", "worm:
--   ...", the missing items in her keep); the units: every unit kind the spawners spawn at the
--   enemy's evolution now, all the nest's defenders of it at once, take the group no lower than
--   its reserve while they are killed one by one -- by the backline's turrets beside its guns
--   (commands/nest_backline.lua: at least three, the fewest that win, none of them destroyed; its
--   needs as why, "turret: ..."); while the gun turret is neither researched nor held, never by
--   the guns alone (P28): NO_BACKLINE refuses, the guns' own cause in brackets; the fight's
--   seconds -- each structure at its live max health, each spawner's owned and owned defensive
--   units of its dearest kind, and the units its spawn cooldown at that evolution adds while they
--   fight -- held by each member's rounds at her rate, the backline's magazines of her spots on
--   top; a member short of them has her keep raised to that (arms_keep.for_clearing) and the nest
--   waits ("ammo: ..."); the rounds she holds beyond that may fill turrets inside the nest
--   (nest_backline.forward);
-- - swarm_damage, above_reserve, defenders: nest_units_judge's (the clearing's other readers);
-- - a refusal for the group's guns, or for a worm no technique covers by her armour, asks for the
--   first arms of arms_keep.UPGRADES a member lacks whose recipe is unlocked ("arms: #cid needs 1
--   item (gun: ...)": SMG, light, heavy armour);
-- - judge_camp(group, names): the same judge for a camp (commands/roam_book.lua: units camped on
--   one place, `names` their counts by name): armed, the gun turret researched or held (else
--   NO_BACKLINE: never her guns alone, P28), STAND_TURRETS of them in each member's hand (her stand
--   beside them: combat_stand; "turret: ..."), the units' swarm, the rounds;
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
local numbers = require("commands.combat_numbers")
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")
local ArmsKeep = require("commands.arms_keep")
local technique_rule = require("commands.nest_technique")
local units = require("commands.nest_units_judge")
local backline_rule = require("commands.nest_backline")

local M = {}

M.NO_BACKLINE = "backline: no gun turret researched" -- (the refusal's cause: its research)

M.swarm_damage, M.above_reserve, M.defenders = units.swarm_damage, units.above_reserve, units.defenders

-- (P28, his answer 5 and his words on the clearing: a worm is fought on the move, circling it with
-- her gun, or by grenades and a timely retreat -- never standing in its range, never by turrets)
local WORM_RULE = "a worm is fought only on the move or by grenades"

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

-- A structure's live max health (evolution raises it), else its kind's (health_of).
local function live_hp(rec, group)
  local entity = nest_book.entity_of(rec.unit)
  return entity and entity.valid and entity.max_health or units.health_of(group, rec.name)
end

-- The backline the nest's units are fought beside (nest_backline.judge), or nil with none; why the
-- units are too strong: the backline's needs or cause, or -- with no gun turret to be had -- a
-- refusal naming the backline's research (P28: a nest's units are fought from a backline, never by
-- the guns alone; the guns' own cause in brackets when they would lose too).
local function units_judged(group, parts, evo, gather)
  local backline, why = backline_rule.judge(group, parts, evo, gather)
  if backline or why or units.defenders(parts) == 0 then
    return backline, why
  end
  local lose = units.defenders_why(group, parts, evo, nil)
  return nil, string.format("%s (%s)", M.NO_BACKLINE, lose or "P28: no fight of the guns alone")
end

-- The seconds the guns take to kill kind `name` (`hp`: as seconds_to_kill) -- 0 for one they do
-- not hurt (a worm: its technique's seconds count it) --, or nil and why its health is unknown.
local function gun_seconds(group, name, hp)
  local seconds, why = units.seconds_to_kill(group, name, hp)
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
      for _, unit in ipairs(units.spawned(rec.name, evo)) do
        local one, unknown = gun_seconds(group, unit, nil)
        if not one then
          return nil, unknown
        end
        dearest = math.max(dearest, one)
      end
      local proto = prototypes.entity[rec.name]
      seconds = seconds + dearest * units.owned_of(proto)
      local ticks = units.cooldown(proto, evo)
      respawn = respawn + (ticks and ticks > 0 and dearest * 60 / ticks or 0)
    end
  end
  -- (the seconds the respawns add each second of the fight: the fight's own length)
  if respawn >= 1 then
    return nil, "gun: the nest spawns faster than the group kills"
  end
  return seconds / (1 - respawn)
end

-- Why a member's rounds do not hold the fight (her keep raised), or nil; the magazines of her
-- backline spots on top. Second: each member's magazines beyond her need (cid -> magazines).
local function ammo_short(group, seconds, backline)
  local why, spare = nil, {}
  for _, m in ipairs(group) do
    local extra = backline_rule.magazines(backline, m.cid)
    local need = math.ceil(seconds * m.nums.rate) + extra * m.nums.magazine
    spare[m.cid] = math.max(0, math.floor((m.kit.rounds - need) / m.nums.magazine))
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
  return why, spare
end

-- Whether member `m` lacks the arms `upgrade` (arms_keep.UPGRADES): its recipe unlocked, and
-- neither it nor one that supersedes it in her inventory or her slots.
local function lacks(m, upgrade)
  local recipe = m.e.force.recipes[upgrade.item]
  if not (recipe and recipe.enabled) or ArmsKeep.carries(m.e, upgrade.item) then
    return false
  end
  for _, better in ipairs(upgrade.above or {}) do
    if ArmsKeep.carries(m.e, better) then
      return false
    end
  end
  return true
end

-- A refusal for the group's guns (`why`), a lure a unit's range wins, a stalemate with nothing
-- changed, or for a worm no technique covers by her armour, as the
-- first arms a member lacks ("arms: #cid needs 1 item (why)": made for her, clearing_kit), or nil
-- when every unlocked one is had.
local function arms_short(group, why)
  local armour = why:sub(1, 5) == "worm:" and why:find("(armour)", 1, true)
  local guns = why:sub(1, 4) == "gun:" or (why:sub(1, 9) == "backline:" and why:find("(gun:", 1, true) ~= nil)
    or (why:sub(1, 5) == "lure:" and why:find("(range ", 1, true) ~= nil) -- (a unit outranges her gun)
  if not guns and why:sub(1, 6) ~= "stuck:" and not armour then
    return nil
  end
  for _, upgrade in ipairs(ArmsKeep.UPGRADES) do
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

function M.judge(group, parts, evo, gather)
  local why = unarmed(group)
  if why then
    return why
  end
  local technique, backline
  why = has_worm(parts) and WORM_RULE or nil
  if why then
    technique, why = technique_rule.judge(group, parts, function(worm)
      return live_hp(worm, group)
    end, why)
  end
  if not why then
    backline, why = units_judged(group, parts, evo, gather)
  end
  if why then
    return arms_short(group, why) or why
  end
  local seconds, unwon = fight_seconds(group, parts, evo)
  if not seconds then
    return unwon
  end
  seconds = seconds * measured(parts)
  local spare
  why, spare = ammo_short(group, seconds, backline)
  if why then
    return why
  end
  why = repeated(group, parts, technique)
  if why then
    return arms_short(group, why) or why
  end
  if backline then
    backline_rule.forward(group, parts, backline, spare)
  end
  return nil, seconds, technique, backline
end

-- Why the camp's units (`names`: their counts by name) -- all at once, in touch from the first
-- second -- take the group below its reserve while its guns kill them one by one, or nil and the
-- fight's seconds.
local function camp_fight(group, names)
  local count, seconds, dps = 0, 0, 0
  for name, n in pairs(names) do
    local one, why = units.seconds_to_kill(group, name, nil)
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
  if not backline_rule.usable(group) then
    return M.NO_BACKLINE .. " (P28: a camp's units fall to gun turrets, never her guns alone)"
  end
  why = backline_rule.camp_kit(group, backline_rule.STAND_TURRETS) -- (her stand's turrets, in hand)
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

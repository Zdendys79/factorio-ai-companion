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
-- - judge(members, parts, evo, gather, area): why the nest `parts` is not safe for the group now and
--   what a member lacks for it (step_cause.need), or nil,
--   the seconds the fight takes, its worm technique and its backline; the units seen near the nest
--   are those in `area` (nest_gather.nest_area). Safe is all of: every member
--   armed; a nest with a worm among its parts only with a worm technique and its items in hand
--   (commands/nest_technique.lua: circling with her gun, else grenades -- never a gun fight
--   standing in a worm's range, never static turrets: the needs as why, "grenade: ...", "worm:
--   ...", the missing items noted: arms_keep); the units: every unit kind the spawners spawn at the
--   enemy's evolution now, all the nest's defenders of it at once, take the group no lower than
--   its reserve while they are killed one by one -- by the backline's turrets beside its guns
--   (commands/nest_backline.lua: at least three, the fewest that win, none of them destroyed; its
--   needs as why, "turret: ..."); while the gun turret is neither researched nor held, never by
--   the guns alone (P28): NO_BACKLINE refuses, the guns' own cause in brackets; the fight's
--   seconds -- each structure at its live max health, each spawner's owned and owned defensive
--   units of its dearest kind, and the units its spawn cooldown at that evolution adds while they
--   fight -- held by each member's rounds at her rate, the backline's magazines of her spots on
--   top; a member short of them has that noted (arms_keep.for_clearing) and the nest
--   waits ("ammo: ..."); the rounds she holds beyond that may fill turrets inside the nest
--   (nest_backline_forward.forward);
-- - reload_short(group, parts, evo, magazines): whether the group's rounds do not hold the fight with
--   `parts` once its members load `magazines` (cid -> count) more into the backline (noted then); second
--   why, in the words of that wait ("ammo: #cid needs ..."), third the need's record (step_cause.need) --
--   both also when they hold it: the first member's need with what she holds;
-- - swarm_damage, group_damage, above_reserve, spare_health, defenders: nest_units_judge's (the
--   clearing's and the fight's other readers);
-- - a refusal for the group's guns, or for a worm no technique covers by her armour, asks for the
--   first arms of arms_keep.UPGRADES a member lacks whose recipe is unlocked ("arms: #cid needs N
--   item (gun: ...)": SMG, light, heavy armour);
-- - judge_camp(group, names): the same judge for a camp (commands/roam_book.lua: units camped on
--   one place, `names` their counts by name): armed, the gun turret researched or held (else
--   NO_BACKLINE: never her guns alone, P28), the fewest turrets with which the guns and they win
--   the fight of all its units at once (one to STAND_TURRETS a member, each member's stand beside
--   them: combat_stand; nest_units_judge.defenders_why), those in the members' hands ("turret:
--   ..."), the rounds of her gun and of her stand's turrets (camp_stand: her share, whole
--   magazines); a fight lost only for a hurt member's health now (won at her max health), or one
--   whose turrets the group lacks but holds those it takes at her max health, is "busy: #cid
--   heals first (...)" -- her healing, no arms, no research and no more turrets asked (short of
--   even those: the kit of the fewer); camp_at(group, names,
--   turrets, healed, ammo) and camp_fight(group, names, healed): that fight's one reckoning, the
--   order's and each member's stand's at the camp (combat_stand);
-- - note_stalemate(order, left, too_strong): a fight that ended in a stalemate booked for the next judge of
--   its parts (P28: re-judged with the fight it measured; whether it was booked returned: a
--   camp's, or one not fought yet, books nothing): the ticks it fought over the ticks the judge
--   counted for it (order.span / ENGAGE_SLACK), scaled to the whole nest by the share of its
--   parts killed (at least one: the least that was about to fall) -- compounded onto the ratio
--   the span already held (storage.nest_measured[unit]); the judge's fight seconds are multiplied
--   by the largest ratio of its parts, so the rounds it asks for grow ("ammo: ..."). The
--   stalemates of each part are counted with the arms they were fought with
--   (storage.nest_stalemates[unit] = {count, arms}); a fight that would repeat one with nothing
--   changed -- every member's gun, ammo and armour the same, no more rounds, no higher damage or
--   shooting-speed research level of her ammo, the same worm technique -- is refused: the first
--   unlocked arms a member lacks ("arms: ..."), else "stuck: ..." (the controller wishes the
--   research that changes it); a fight that ended for units too strong (`too_strong`: every member
--   fled them, clear_progress.too_strong) ran out of no rounds: more of them change nothing there;
local nest_book = require("commands.nest_book")
local combat_arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")
local ArmsKeep = require("commands.arms_keep")
local ArmsKept = require("commands.arms_kept")
local technique_rule = require("commands.nest_technique")
local units = require("commands.nest_units_judge")
local tools = require("commands.combat_tools")
local backline_rule = require("commands.nest_backline")
local forward_rule = require("commands.nest_backline_forward")
local camp_stand = require("commands.camp_stand")
local step_cause = require("commands.step_cause")

local M = {}

M.NO_BACKLINE = "backline: no gun turret researched" -- (the refusal's cause: its research)

M.swarm_damage, M.group_damage, M.defenders = units.swarm_damage, units.group_damage, units.defenders
M.above_reserve, M.spare_health = units.above_reserve, units.spare_health

-- (P28, his answer 5 and his words on the clearing: a worm is fought on the move, circling it with
-- her gun, or by grenades and a timely retreat -- never standing in its range, never by turrets)
local WORM_RULE = "a worm is fought only on the move or by grenades"

function M.members()
  local out = {}
  for cid, c in pairs(storage.companions or {}) do
    local e = c.entity
    if e and e.valid and threat.role(c) then
      local kit, nums = combat_arms.armed(e)
      out[#out + 1] = { cid = cid, c = c, e = e, kit = kit, nums = nums }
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
local function units_judged(group, parts, evo, gather, area)
  local backline, why, need = backline_rule.judge(group, parts, evo, gather, area)
  if backline or why or units.defenders(parts) == 0 then
    return backline, why, need
  end
  local lose = units.defenders_why(group, parts, evo, nil, units.near(group[1].e.surface, area))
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

-- The need of member `m` for `rounds` in the words of a refusal ("ammo: #cid needs N magazines ...") and
-- its record (step_cause.need).
local function ammo_need(m, rounds)
  local per_magazine = m.nums.magazine
  local text = "ammo: #%d needs %d magazines (%d rounds), holds %d (%d rounds)"
  local magazines, held = math.ceil(rounds / per_magazine), math.floor(m.kit.rounds / per_magazine)
  return string.format(text, m.cid, magazines, rounds, held, m.kit.rounds),
    step_cause.need("ammo", m.cid, ArmsKept.AMMO, magazines, held)
end

-- Why a member's rounds do not hold the fight (what she needs noted: arms_keep), or nil; the magazines of her
-- backline spots, or the rounds she loads turrets with (`loads`: cid -> rounds), on
-- top. Second: that need's record (step_cause.need). Third: each member's
-- magazines beyond her need (cid -> magazines).
local function ammo_short(group, seconds, backline, loads)
  local why, short, spare = nil, nil, {}
  for _, m in ipairs(group) do
    local extra = backline_rule.magazines(backline, m.cid)
    local need = math.ceil(seconds * m.nums.rate) + extra * m.nums.magazine + (loads and loads[m.cid] or 0)
    spare[m.cid] = math.max(0, math.floor((m.kit.rounds - need) / m.nums.magazine))
    if m.kit.rounds < need then
      ArmsKeep.for_clearing(m.c, math.ceil(need / m.nums.magazine))
      if not why then
        why, short = ammo_need(m, need)
      end
    end
  end
  return why, short, spare
end

-- The largest measured ratio of the parts (note_stalemate), 1 with none.
local function measured(parts)
  local book, ratio = storage.nest_measured or {}, 1
  for _, rec in ipairs(parts) do
    ratio = math.max(ratio, book[rec.unit] or 1)
  end
  return ratio
end

function M.reload_short(group, parts, evo, magazines)
  local seconds, unwon = fight_seconds(group, parts, evo)
  if not seconds then
    return true, unwon
  end
  seconds = seconds * measured(parts)
  local loads, first = {}, group[1]
  for _, m in ipairs(group) do
    loads[m.cid] = (magazines[m.cid] or 0) * m.nums.magazine
  end
  local why, need, spare = ammo_short(group, seconds, nil, loads)
  if why then
    return true, why, need
  end
  why, need = ammo_need(first, math.ceil(seconds * first.nums.rate) + loads[first.cid])
  return false, why, need, spare
end

-- Whether member `m` lacks the arms `upgrade` (arms_keep.UPGRADES): its recipe unlocked, and
-- neither its keep nor one that supersedes it in her inventory or her slots.
local function lacks(m, upgrade)
  local recipe = m.e.force.recipes[upgrade.item]
  if not (recipe and recipe.enabled) or ArmsKept.carried(m.e, upgrade.item) >= (upgrade.keep or 1) then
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
-- first arms a member lacks ("arms: #cid needs N item (why)": made for her, clearing_kit) and their
-- record (step_cause.need); `why` itself with its own (`need`) when every unlocked one is had.
local function arms_short(group, why, need)
  local armour = why:sub(1, 5) == "worm:" and why:find("(armour)", 1, true)
  local guns = why:sub(1, 4) == "gun:" or (why:sub(1, 9) == "backline:" and why:find("(gun:", 1, true) ~= nil)
    or (why:sub(1, 5) == "lure:" and why:find("(range ", 1, true) ~= nil) -- (a unit outranges her gun)
  if not guns and why:sub(1, 6) ~= "stuck:" and not armour then
    return why, need
  end
  for _, upgrade in ipairs(ArmsKeep.UPGRADES) do
    for _, m in ipairs(group) do
      if lacks(m, upgrade) then
        local keep = upgrade.keep or 1
        return string.format("arms: #%d needs %d %s (%s)", m.cid, keep, upgrade.item, why),
          step_cause.need("arms", m.cid, upgrade.item, keep, 0)
      end
    end
  end
  return why, need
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

function M.note_stalemate(order, left, too_strong)
  local planned = (order.span or 0) / threat.ENGAGE_SLACK
  local fought = order.fought and game.tick - order.fought or 0
  if not order.parts or #order.parts == 0 or planned <= 0 or fought <= 0 then
    return false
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
    storage.nest_stalemates[rec.unit] = { count = count + 1, arms = arms, too_strong = too_strong == true }
  end
  return true
end

-- Whether member `m`'s arms differ from `was` (her arms at the stalemate): another gun, ammo or
-- armour, more rounds (never after units `too_strong` for the group), or a higher damage or
-- shooting-speed research level.
local function changed(m, was, too_strong)
  if not was or m.kit.gun ~= was.gun or m.kit.ammo ~= was.ammo or m.kit.armor ~= was.armor then
    return true
  end
  local damage, speed = bonuses(m)
  local more = not too_strong and m.kit.rounds > was.rounds
  return more or damage > (was.damage or 0) or speed > (was.speed or 0)
end

-- Why the fight would repeat a stalemate of a part with nothing changed (module header), or nil.
local function repeated(group, parts, technique)
  local book = storage.nest_stalemates or {}
  for _, rec in ipairs(parts) do
    local last = book[rec.unit]
    local same = last ~= nil and last.arms.technique == (technique and technique.kind or nil)
    for _, m in ipairs(group) do
      same = same and not changed(m, last.arms.members[m.cid], last.too_strong)
    end
    if same then
      local text = "stuck: the fight at %s (%.0f,%.0f) stalemated %d time(s) and nothing has changed"
      local what = last.too_strong and " since (arms, technique; its units too strong, whatever her rounds)"
        or " since (arms, rounds, technique)"
      return string.format(text .. what, rec.name, rec.x, rec.y, last.count)
    end
  end
  return nil
end

function M.judge(group, parts, evo, gather, area)
  local why = unarmed(group)
  if why then
    return why
  end
  local technique, backline, need
  why = has_worm(parts) and WORM_RULE or nil
  if why then
    technique, why, need = technique_rule.judge(group, parts, function(worm)
      return live_hp(worm, group)
    end, why)
  end
  if not why then
    backline, why, need = units_judged(group, parts, evo, gather, area)
  end
  if why then
    return arms_short(group, why, need)
  end
  local seconds, unwon = fight_seconds(group, parts, evo)
  if not seconds then
    return unwon
  end
  seconds = seconds * measured(parts)
  local spare
  why, need, spare = ammo_short(group, seconds, backline)
  if why then
    return why, need
  end
  why = repeated(group, parts, technique)
  if why then
    return arms_short(group, why)
  end
  if backline then
    forward_rule.forward(group, parts, backline, spare)
  end
  return nil, seconds, technique, backline
end

-- Why the camp's units (`names`: their counts by name) win the fight against the group's guns
-- with `turrets` gun turrets beside it -- all at once, before their swarm takes a member below her
-- reserve (from her health now: the camp's fight starts as she comes; `healed`: from her max
-- health) or destroys a turret (nest_units_judge.defenders_why) --, or nil, the fight's seconds,
-- the rounds the turrets fire and the turret's numbers. `ammo`: the magazines in turrets that stand
-- already; nil: the first member's, who loads them.
function M.camp_at(group, names, turrets, healed, ammo)
  ammo = ammo or group[1].kit.ammo
  local turret = tools.turret(group[1].e.force, ammo)
  if not turret then
    return "ammo: a gun turret does not fire " .. tostring(ammo)
  end
  local count = 0
  for _, n in pairs(names) do
    count = count + n
  end
  local near = { live = count, booked = 0, names = names, now = not healed }
  local beside = { turret = turret, on_turret = units.on_turret(turret), count = turrets }
  local why, rounds = units.defenders_why(group, {}, 0, beside, near)
  if why then
    return why
  end
  return nil, rounds / (turrets * turret.rate), rounds, turret
end

-- The one reckoning of a camp's fight (the order's and each member's stand at the camp:
-- combat_stand): the fewest gun turrets beside the group -- one to STAND_TURRETS a member, each
-- member's stand -- with which its guns and they win it (camp_at), the fight's seconds, the rounds
-- the turrets fire and the turret's numbers; or nil and why (more turrets help only against the
-- units' strength: "gun: ..."); `healed` as camp_at's.
function M.camp_fight(group, names, healed)
  local why
  for turrets = 1, backline_rule.STAND_TURRETS * #group do
    local seconds, rounds, turret
    why, seconds, rounds, turret = M.camp_at(group, names, turrets, healed)
    if not why then
      return turrets, seconds, rounds, turret
    elseif why:sub(1, 4) ~= "gun:" then
      return nil, why
    end
  end
  return nil, why
end

-- The member of `group` with the least share of her max health.
local function most_hurt(group)
  local least, out = nil, group[1]
  for _, m in ipairs(group) do
    local share = m.e.health / m.e.max_health
    if not least or share < least then
      least, out = share, m
    end
  end
  return out
end

-- The camp's reckoning (camp_fight) with its turrets in the members' hands (nest_backline.
-- camp_kit): nil, the turrets, the fight's seconds, the rounds they fire and the turret's numbers;
-- or why not -- a fight lost, or short of turrets, only for a hurt member's health now: she heals
-- first (short of even the turrets it takes at her max health: their kit).
local function camp_in_hand(group, names)
  local turrets, seconds, rounds, turret = M.camp_fight(group, names)
  local function healed() -- (the turrets it takes at their max health: asked only when it counts)
    return M.camp_fight(group, names, true)
  end
  local function heals(why)
    return string.format("busy: #%d heals first (%s)", most_hurt(group).cid, why)
  end
  if not turrets then
    if seconds:sub(1, 4) == "gun:" and healed() then
      return heals(seconds)
    end
    return arms_short(group, seconds)
  end
  local why, need = backline_rule.camp_kit(group, turrets) -- (her stand's turrets, in hand)
  local fewer = why and healed()
  if fewer and fewer < turrets then -- (fewer once she heals: no turret asked for more)
    local still, lacking = backline_rule.camp_kit(group, fewer)
    return still or heals(why), lacking
  end
  if why then
    return why, need
  end
  return nil, turrets, seconds, rounds, turret
end

-- Why the group does not clear a camp of `names` (unit counts by name) safely together, or nil
-- and the fight's seconds -- armed, its units known, the units' swarm against the guns and the
-- turrets of the members' stands together (camp_fight; a fight lost only for a hurt
-- member's health now waits while she heals -- "busy: #cid heals first (...)": no arms and no
-- research asked), those turrets in their hands
-- (nest_backline.camp_kit), each member's rounds for the whole fight and her stand's turrets'
-- loads (camp_stand: her share of the turrets, whole magazines each), noted (arms_keep) when short,
-- the arms that make it safe asked.
function M.judge_camp(group, names)
  local why = unarmed(group)
  if why then
    return why
  end
  if not backline_rule.usable(group) then
    return M.NO_BACKLINE .. " (P28: a camp's units fall to gun turrets, never her guns alone)"
  end
  if next(names or {}) == nil then
    return "the camp's units are not known by name: no fight is judged on none"
  end
  local turrets, seconds, rounds, turret
  why, turrets, seconds, rounds, turret = camp_in_hand(group, names)
  if why then
    return why, turrets -- (refused: the second value is what a member lacks)
  end
  local shares = camp_stand.shares(group, turrets, backline_rule.free_turrets)
  local per_turret = camp_stand.magazines(rounds, turrets, turret.magazine) * turret.magazine
  local loads = {}
  for cid, n in pairs(shares) do
    loads[cid] = n * per_turret
  end
  local need
  why, need = ammo_short(group, seconds, nil, loads)
  if why then
    return why, need
  end
  return nil, seconds
end

return M

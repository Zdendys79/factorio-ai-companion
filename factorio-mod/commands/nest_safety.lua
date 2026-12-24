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
--   what the members lack for it -- the whole of it at once: grenades, turrets, repair packs and the
--   magazines of both, of every member (step_cause.need, also) --, or nil,
--   the seconds the fight takes, its worm technique and its backline; the units seen near the nest
--   are those in `area` (nest_gather.nest_area). Safe is all of: every member
--   armed; a nest with a worm among its parts only with a worm technique and its items in hand
--   (commands/nest_technique.lua: circling with her gun, else grenades -- never a gun fight
--   standing in a worm's range, never static turrets: the needs as why, "grenade: ...", "worm:
--   ...", the missing items noted: arms_keep); the units: every unit kind the spawners spawn at the
--   enemy's evolution now, all the nest's defenders of it at once, take the group no lower than
--   its reserve while they are killed one by one -- by the backline's turrets beside its guns
--   (commands/nest_backline.lua: at least three, the fewest that win, none of them destroyed; its
--   needs as why, "turret: ..."), else by the guns alone where they win (P28: turrets make it surer,
--   no attack waits for them; neither wins and the gun turret is neither researched nor held:
--   NO_BACKLINE, the guns' own cause in brackets); the fight's
--   seconds -- each structure at its live max health, each spawner's owned and owned defensive
--   units of its dearest kind, and the units its spawn cooldown at that evolution adds while they
--   fight, and what each structure heals while it is shot -- held by each member's rounds at her rate, the
--   backline's magazines of her spots on top; what each takes is asked of her
--   (arms_asks) and the nest waits for a member short of them ("ammo: ...");
--   the rounds she holds beyond that may fill turrets inside the nest
--   (nest_backline_forward.forward); after a lost fight the units, the worms and the seconds count at the
--   strength they proved there (nest_strength), so what lost it wins it no more;
-- - fight_seconds(group, parts, evo, strength), rounds_for(m, seconds, loads): that fight's seconds and
--   what it takes of one member's rounds;
-- - dry(group, parts, evo, backline): what the fight, should a member's rounds run out in it, teaches
--   (nest_strength.dry_lesson), or nil;
-- - reload_short(group, parts, evo, magazines): whether the group's rounds do not hold the fight with
--   `parts` once its members load `magazines` (cid -> count) more into the backline; second
--   why, in the words of that wait ("ammo: #cid needs ..."), third the need's record (step_cause.need) --
--   both also when they hold it: the first member's need with what she holds;
-- - swarm_damage, group_damage, above_reserve, spare_health, defenders: nest_units_judge's (the
--   clearing's and the fight's other readers);
-- - a refusal for the group's guns, or for a worm no technique covers by her armour, asks for the
--   first arms of arms_keep.UPGRADES a member lacks whose recipe is unlocked ("arms: #cid needs N
--   item (gun: ...)": SMG, light, heavy armour);
-- - judge_camp(group, names): the same judge for a camp (roam_book: units camped on one place, `names` their
--   counts by name), before the fight and in it, and of each member's stand there (combat_stand): why the
--   group does not clear it and what a member lacks, or nil, the fight's seconds and its plan (camp_plan).
--   Safe is: armed; the guns win against all its units at once, alone or with the fewest turrets that do
--   (camp_fight; else NO_BACKLINE), which the stands hold ("turret: ...": camp_stand.holds); the rounds of
--   her gun and of her stand's turrets -- as many of those held as they load. A fight lost, or short of
--   turrets, only for a hurt member's health now is "busy: #cid heals first (...)": nothing asked for her;
-- - camp_at(group, names, turrets, healed, ammo), camp_fight(group, names, healed): that fight's reckoning;
local nest_book = require("commands.nest_book")
local combat_arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")
local ArmsKeep = require("commands.arms_keep")
local ArmsKept = require("commands.arms_kept")
local Asks = require("commands.arms_asks")
local technique_rule = require("commands.nest_technique")
local units = require("commands.nest_units_judge")
local crowds = require("commands.nest_crowd")
local tools = require("commands.combat_tools")
local backline_rule = require("commands.nest_backline")
local forward_rule = require("commands.nest_backline_forward")
local camp_stand = require("commands.camp_stand")
local step_cause = require("commands.step_cause")
local strengths = require("commands.nest_strength")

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

-- The backline the nest's units are fought beside (nest_backline.judge), or nil where the guns win
-- without one (P28: no attack waits for turrets); else why the units are too strong: the backline's
-- needs (with them the backline they are for) or cause, or -- with no gun turret to be had -- a refusal
-- naming the backline's research.
local function units_judged(group, parts, evo, gather, near)
  local backline, why, need, lacking = backline_rule.judge(group, parts, evo, gather, near)
  if backline or units.defenders(parts) == 0 then
    return backline, why, need
  end
  local lose = units.defenders_why(group, parts, evo, nil, near)
  if not lose then
    return nil
  end
  return nil, why or string.format("%s (%s)", M.NO_BACKLINE, lose), need, lacking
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

-- ... and the structure `rec`, which heals while it is shot (its prototype's healing), or nil and why not.
local function structure_seconds(group, rec)
  local hp = live_hp(rec, group)
  local own, why = gun_seconds(group, rec.name, hp)
  if not own then
    return nil, why
  end
  local healed = (prototypes.entity[rec.name].healing_per_tick or 0) * 60 * own / hp
  if healed >= 1 then
    return nil, "gun: " .. rec.name .. " heals faster than the group hurts it"
  end
  return own / (1 - healed)
end

-- The seconds of the whole fight (module header) `strength` times over, or nil and why: a structure heals
-- or the spawners spawn faster than the group kills, or a kind's health is unknown.
function M.fight_seconds(group, parts, evo, strength)
  local seconds, respawn = 0, 0
  for _, rec in ipairs(parts) do
    local own, why = structure_seconds(group, rec)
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
  return strength * seconds / (1 - respawn)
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

-- The rounds a fight of `seconds` takes of member `m`: her gun's, and those she loads turrets with (`loads`).
function M.rounds_for(m, seconds, loads)
  return math.ceil(seconds * m.nums.rate) + (loads and loads[m.cid] or 0)
end

-- Why a member's rounds do not hold the fight (what it takes of each asked of her: arms_asks), or nil; the
-- magazines of her backline spots, or the rounds she loads turrets with (`loads`: cid -> rounds), on
-- top. Second: the records of all who are short (step_cause.need, also). Third: each member's
-- magazines beyond her need (cid -> magazines).
local function ammo_short(group, seconds, backline, loads)
  local why, short, spare = nil, nil, {}
  for _, m in ipairs(group) do
    local need = M.rounds_for(m, seconds, loads) + backline_rule.magazines(backline, m.cid) * m.nums.magazine
    spare[m.cid] = math.max(0, math.floor((m.kit.rounds - need) / m.nums.magazine))
    local held = math.floor(m.kit.rounds / m.nums.magazine)
    Asks.want(m, ArmsKept.AMMO, math.ceil(need / m.nums.magazine), held)
    if m.kit.rounds < need then
      local words, record = ammo_need(m, need)
      why, short = why or words, step_cause.also(short, record)
    end
  end
  return why, short, spare
end

function M.dry(group, parts, evo, backline)
  local plain = M.fight_seconds(group, parts, evo, 1)
  local brought = math.huge
  for _, m in ipairs(group) do
    local loaded = backline_rule.magazines(backline, m.cid) * m.nums.magazine
    brought = math.min(brought, (m.kit.rounds - loaded) / m.nums.rate)
  end
  return plain and strengths.dry_lesson(brought / plain)
end

function M.reload_short(group, parts, evo, magazines)
  local seconds, unwon = M.fight_seconds(group, parts, evo, strengths.of(parts, evo))
  if not seconds then
    return true, unwon
  end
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

-- The refusal `why` that no item changes: the fight asks for none any more (arms_asks.none) -- but one the
-- next order may lift, another gather point or the arc's search carried on (nest_approach).
local function no_item(group, why)
  if not (why:find("^home: ") or why:find("^lure: ") or why:find("carried on)", 1, true)) then
    Asks.none(group)
  end
  return why
end

-- A refusal for the group's guns (`why`), a lure a unit's range wins, or for a worm no technique covers
-- by her armour, as the first arms a member lacks ("arms: #cid needs N item (why)": made for her,
-- clearing_kit) and the records of that item for all who lack it (step_cause.need, also); else `why`
-- itself (no_item).
local function arms_short(group, why)
  local armour = why:sub(1, 5) == "worm:" and why:find("(armour)", 1, true)
  local guns = why:sub(1, 4) == "gun:" or (why:sub(1, 9) == "backline:" and why:find("(gun:", 1, true) ~= nil)
    or (why:sub(1, 5) == "lure:" and why:find("(range ", 1, true) ~= nil) -- (a unit outranges her gun)
  if not guns and not armour then
    return no_item(group, why)
  end
  for _, upgrade in ipairs(ArmsKeep.UPGRADES) do
    local words, short
    for _, m in ipairs(group) do
      if lacks(m, upgrade) then
        local keep = upgrade.keep or 1
        words = words or string.format("arms: #%d needs %d %s (%s)", m.cid, keep, upgrade.item, why)
        short = step_cause.also(short, step_cause.need("arms", m.cid, upgrade.item, keep, 0))
      end
    end
    if words then
      return words, short
    end
  end
  return no_item(group, why)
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

-- What the members' rounds lack for the fight of `seconds` beside `backline`, or beside the one the members
-- lack turrets or packs for (`lacking`): ammo_short's answers, and the backline they hold.
local function rounds_short(group, seconds, backline, lacking, guns_win)
  local why, need, spare = ammo_short(group, seconds, backline or lacking)
  if why and backline and guns_win() then
    backline = nil -- (her rounds do not fill its turrets too: the guns win without it)
    why, need = ammo_short(group, seconds)
  end
  return why, need, spare, backline
end

-- What wins the fight against the nest's worms and units, before any round is counted: the technique, the
-- backline, or why not with every need of it (step_cause.also) and the backline that lacks them.
local function plan_of(group, parts, evo, gather, near)
  local technique, why, need
  if has_worm(parts) then
    technique, why, need = technique_rule.judge(group, parts, function(worm)
      return live_hp(worm, group)
    end, WORM_RULE, strengths.of_worms(parts, evo))
  end
  if why and not need then
    return nil, nil, why
  end
  local backline, unwon, short, lacking = units_judged(group, parts, evo, gather, near)
  if unwon and not short then
    return nil, nil, unwon -- (no kit wins it)
  end
  return technique, backline, why or unwon, step_cause.also(need, short), lacking
end

function M.judge(group, parts, evo, gather, area)
  local cannot = unarmed(group)
  if cannot then
    return cannot
  end
  local near = crowds.near(group[1].e.surface, area)
  near.strength, near.whole = strengths.of(parts, evo), strengths.won(evo, group[1].e.surface, area)
  local technique, backline, why, need, lacking = plan_of(group, parts, evo, gather, near)
  if why and not need then
    return arms_short(group, why)
  end
  local seconds, unwon = M.fight_seconds(group, parts, evo, strengths.of(parts, evo))
  if not seconds then
    return arms_short(group, unwon)
  end
  local no_rounds, rounds, spare
  no_rounds, rounds, spare, backline = rounds_short(group, seconds, backline, lacking, function()
    return not units.defenders_why(group, parts, evo, nil, near)
  end)
  if why or no_rounds then
    return why or no_rounds, step_cause.also(need, rounds)
  end
  if backline then
    forward_rule.forward(group, parts, backline, spare)
  end
  return nil, seconds, technique, backline
end

-- Why the camp's units (`names`: their counts by name) win the fight against the group's guns with `turrets`
-- gun turrets (0: none) beside it -- all at once, before their swarm takes a member below her reserve (from
-- her health now; `healed`: from her max health) or destroys a turret (nest_units_judge.defenders_why) --, or
-- nil, the fight's seconds, the rounds the turrets fire and the turret's numbers (nil with none). `ammo`: the
-- magazines in turrets that stand already; nil: the first member's, who loads them.
function M.camp_at(group, names, turrets, healed, ammo)
  ammo = ammo or group[1].kit.ammo
  local turret = turrets > 0 and tools.turret(group[1].e.force, ammo) or nil
  if turrets > 0 and not turret then
    return "ammo: a gun turret does not fire " .. tostring(ammo)
  end
  local count = 0
  for _, n in pairs(names) do
    count = count + n
  end
  local near = { live = count, booked = 0, names = names, now = not healed }
  local beside = turret and { turret = turret, on_turret = units.on_turret(turret), count = turrets }
  local why, rounds, _, seconds = units.defenders_why(group, {}, 0, beside, near)
  if why then
    return why
  end
  return nil, seconds, rounds, turret
end

-- The fewest gun turrets, to STAND_TURRETS a member, with which the group wins a camp's fight, and camp_at's
-- answers; or nil and why (more turrets help only against the units' strength: "gun: ..."); `healed`: as its.
function M.camp_fight(group, names, healed)
  local why
  for turrets = 0, backline_rule.STAND_TURRETS * #group do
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

-- The refusal of a fight lost only for a hurt member's health now (`why`: what it is lost to).
local function heals_first(group, why)
  return string.format("busy: #%d heals first (%s)", most_hurt(group).cid, why)
end

-- Why the group does not win a camp of `names` while no gun turret is to be had, or nil: its guns lose
-- alone -- a hurt member heals first where they win at the members' max health.
local function guns_only(group, names)
  local lose = not backline_rule.usable(group) and M.camp_at(group, names, 0) or nil
  if not lose then
    return nil
  elseif not M.camp_at(group, names, 0, true) then
    return heals_first(group, lose)
  end
  return arms_short(group, string.format("%s (%s)", M.NO_BACKLINE, lose))
end

-- Why the stands of `group` hold fewer than `count` turrets together and what a member lacks, or nil.
local function stands_short(group, count)
  local why, need = backline_rule.camp_kit(group, count, camp_stand.holds) -- (asked of them, short or not)
  local _, held = camp_stand.shares(group, count)
  if held >= count then
    return nil
  end
  return why, need
end

-- The camp's fight (camp_fight) with its turrets at the members' stands or in their hands: nil, the turrets
-- and its seconds; or why not -- one lost, or short of turrets, only for a hurt member's health now: she
-- heals first (short of even those it takes at her max health: their kit).
local function camp_in_hand(group, names)
  local turrets, seconds = M.camp_fight(group, names)
  local function healed() -- (the turrets it takes at their max health: asked only when it counts)
    return M.camp_fight(group, names, true)
  end
  if not turrets then
    if seconds:sub(1, 4) == "gun:" and healed() then
      return heals_first(group, seconds)
    end
    return arms_short(group, seconds)
  end
  local why, need = stands_short(group, turrets)
  local fewer = why and healed()
  if fewer and fewer < turrets then -- (fewer once she heals: no turret asked for more)
    local still, lacking = stands_short(group, fewer)
    return still or heals_first(group, why), lacking
  end
  if why then
    return why, need
  end
  return nil, turrets, seconds
end

-- The camp's fight won with `turrets` at the members' stands: {turrets, seconds, magazines (each turret's),
-- parts, loads (cid -> camp_stand.part, and its rounds)}, or nil: lost.
local function camp_plan(group, names, turrets)
  local lost, seconds, rounds, turret = M.camp_at(group, names, turrets)
  if lost then
    return nil
  end
  local each = turret and camp_stand.magazines(rounds, turrets, turret.magazine) or 0
  local plan = { turrets = turrets, seconds = seconds, magazines = each, parts = {}, loads = {} }
  local shares = camp_stand.shares(group, turrets)
  for _, m in ipairs(group) do
    local part = camp_stand.part(m, shares[m.cid], each)
    plan.parts[m.cid], plan.loads[m.cid] = part, turret and part.load * turret.magazine or 0
  end
  return plan
end

-- Whether every member's rounds hold her part of `plan`.
local function holds_plan(group, plan)
  for _, m in ipairs(group) do
    if m.kit.rounds < M.rounds_for(m, plan.seconds, plan.loads) then
      return false
    end
  end
  return true
end

function M.judge_camp(group, names)
  local why = unarmed(group)
  if why then
    return why
  end
  if next(names or {}) == nil then
    return "the camp's units are not known by name: no fight is judged on none"
  end
  local least, seconds, need
  why, need = guns_only(group, names)
  if why then
    return why, need
  end
  why, least, seconds = camp_in_hand(group, names)
  if why then
    return why, least -- (refused: the second value is what a member lacks)
  end
  local _, held = camp_stand.shares(group, backline_rule.STAND_TURRETS * #group)
  for turrets = held, least, -1 do
    local plan = camp_plan(group, names, turrets)
    if plan and holds_plan(group, plan) then
      return nil, seconds, plan
    end
  end
  return ammo_short(group, seconds, nil, camp_plan(group, names, least).loads)
end

return M

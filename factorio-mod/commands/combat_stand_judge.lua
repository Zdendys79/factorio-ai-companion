-- The stand's judge (factorio-ai docs/combat.md 3.4, the stand beside her turrets; P28): whether a
-- group she cannot kill alone falls to her gun and one or two of the gun turrets she carries.
--
-- Why: a player outnumbered while carrying turrets and magazines sets one or two down, loads them
-- and fights beside them. She does so only when the arithmetic says the group dies first -- never
-- in a wave too big for that; every number comes from the prototypes (commands/combat_numbers.lua,
-- commands/combat_tools.lua).
-- What:
-- - MAX_TURRETS: the most turrets one stand sets down (his order: one or two);
-- - fires(ammo): whether a gun turret fires `ammo` (its ammo category);
-- - holds_out(e, group, nums, guns): the seconds in which another can still help her against `group`: until
--   it is at her and has bitten her down to what she may lose (bar) beside `guns` turrets, its bites shared
--   as in judge, or she alone has killed it;
-- - bitten(group, guns, run): what it has bitten her beside `guns` turrets when, after `run` seconds, the
--   last who helps her is there;
-- - spread(group, kit, nums, turret, stand): judge's plan whoever wins: the rounds the fight takes, or,
--   where she holds fewer, those, shared by her gun and the turrets at their rates; nil: no gun hurts a
--   unit, or not a magazine for each turret;
-- - judge(e, group, kit, nums, turret, stand): with the turrets `stand.healths` beside her (each
--   turret's health: a placed one's live, a carried one's max), the first #`stand.loads` of them
--   standing already with those rounds in each --
--   true and {seconds, rounds, magazines, tops} (magazines: each new turret's load; tops: the
--   magazines each placed turret is topped up with), else false and why ("gun: ...", "strong: ...",
--   "ammo: ..."; the last only when her rounds alone keep her from a fight her strength wins, with
--   the rounds it takes third). The fight: the units killed one by one, each by every gun at once (her gun's
--   and the turrets' damage a round against its resistances, at their rates) from its live health,
--   each of the other guns spending up to one round more on it as it dies; the rounds it takes --
--   her share, the new turrets' whole magazines and the top-up of a placed turret below its share
--   -- within her rounds less one magazine (its margin: magazine_size from the prototype); the units' swarm
--   (nest_safety.swarm_damage: every unit in touch until its turn) shared evenly by her and the
--   turrets, so that her share leaves her above RESERVE_SHARE -- above nothing when the units
--   outrun her (combat_flight.escapes: no flight succeeds, the stand is where she loses least) --
--   and each turret's share leaves it standing.
local numbers = require("commands.combat_numbers")
local tools = require("commands.combat_tools")
local safety = require("commands.nest_safety")
local backline = require("commands.nest_backline")
local flight_way = require("commands.combat_flight")

local M = {}

M.MAX_TURRETS = backline.STAND_TURRETS

function M.fires(ammo)
  local proto, item = prototypes.entity[tools.TURRET], prototypes.item[ammo]
  local attack = proto and proto.attack_parameters
  if not (attack and item and item.ammo_category) then
    return false
  end
  for _, category in pairs(attack.ammo_categories or {}) do
    if category == item.ammo_category.name then
      return true
    end
  end
  return false
end

-- The damage a second one unit of `row` (prototype `proto`) does to a turret of `resistances`.
local function on_turret(row, proto, resistances)
  local attack = proto and proto.attack_parameters
  if not attack then
    return 0
  end
  local hit = numbers.shot_damage(attack.ammo_type, attack.damage_modifier).damage
  return numbers.hit_against(hit, resistances) * (row.per_second or 0)
end

-- The fight's sums over the group: seconds to kill it, rounds fired, and its damage a second on her
-- and on a turret; or nil and why when no gun hurts a unit.
local function sums(group, nums, turret, guns)
  local rate = nums.rate + guns * turret.rate
  local out = { seconds = 0, rounds = 0, on_her = 0, on_turret = 0, rate = rate }
  for _, one in ipairs(group.units) do
    local name, row = one.entity.name, one.row
    local proto = prototypes.entity[name]
    local damage = nums.rate * (row.per_round or 0) + guns * turret.rate * tools.per_hit(turret.round, proto)
    if damage <= 0 then
      return nil, "gun: neither her ammo nor a turret's hurts " .. name
    end
    local hp = one.entity.health or row.hp
    out.seconds = out.seconds + hp / damage
    -- (every gun fires at it at once: each of the others may spend one round on it as it dies)
    out.rounds = out.rounds + math.ceil(hp / (damage / rate) - 1e-9) + guns
    out.on_her = out.on_her + (row.dps or 0)
    out.on_turret = out.on_turret + on_turret(row, proto, turret.resistances)
  end
  return out
end

-- The rounds of hers the fight takes, one magazine to spare among them (the judge's margin); each new
-- turret's magazines and each placed one's top-up (magazines). Her rounds feed her gun, the new turrets'
-- whole magazines and the top-up of every placed turret whose load is below its share.
local function rounds_of(fight, turret, stand)
  local share = fight.rounds * turret.rate / fight.rate -- (one turret's rounds)
  local per_turret = math.ceil(share / turret.magazine)
  local hers = math.ceil(fight.rounds * (fight.rate - #stand.healths * turret.rate) / fight.rate)
  local needed = hers + (#stand.healths - #stand.loads) * per_turret * turret.magazine
  local tops = {}
  for i, load in ipairs(stand.loads) do
    tops[i] = math.max(0, math.ceil((share - load) / turret.magazine - 1e-9))
    needed = needed + tops[i] * turret.magazine
  end
  return needed + turret.magazine, per_turret, tops
end

-- What she may lose in a fight with `group`, and whether its units outrun her: no flight succeeds then, the
-- stand is where she loses least -- her whole health the bar, not what is above her reserve.
local function bar(e, group)
  local outrun = not flight_way.escapes(e, group)
  return outrun and e.health or math.max(0, safety.spare_health(e)), outrun
end

-- The seconds until `group` is at her.
local function run_up(group)
  return group.speed > 0 and group.nearest.distance / (group.speed * 60) or 0
end

function M.bitten(group, guns, run)
  return group.dps / (1 + guns) * math.max(0, run - run_up(group))
end

function M.holds_out(e, group, nums, guns)
  local bites, alone = group.dps / (1 + guns), group.rounds / nums.rate
  return run_up(group) + (bites > 0 and math.min(alone, bar(e, group) / bites) or alone)
end

function M.spread(group, kit, nums, turret, stand)
  local fight = sums(group, nums, turret, #stand.healths)
  if not fight then
    return nil
  end
  local needed, magazines, tops = rounds_of(fight, turret, stand)
  if needed > kit.rounds then
    local held = kit.rounds
    for _, load in ipairs(stand.loads) do
      held = held + load
    end
    magazines = math.floor(held * turret.rate / fight.rate / turret.magazine)
    for i, load in ipairs(stand.loads) do
      tops[i] = math.max(0, magazines - math.ceil(load / turret.magazine))
    end
  end
  return magazines > 0 and { seconds = fight.seconds, magazines = magazines, tops = tops } or nil
end

function M.judge(e, group, kit, nums, turret, stand)
  local guns, count = #stand.healths, #group.units
  local fight, why = sums(group, nums, turret, guns)
  if not fight then
    return false, why
  end
  local share = 1 / (1 + guns)
  local on_her = safety.swarm_damage(fight.on_her, fight.seconds, count) * share
  local above, outrun = bar(e, group)
  if on_her >= above then
    return false,
      string.format(
        "strong: %d units take her below her %s beside %d turret(s) (%.0f damage, %.0f HP above it)",
        count,
        outrun and "health" or "reserve",
        guns,
        on_her,
        above
      )
  end
  local on_each = safety.swarm_damage(fight.on_turret, fight.seconds, count) * share
  for _, health in ipairs(stand.healths) do
    if on_each >= health then
      return false,
        string.format("strong: %d units destroy a turret (%.0f damage, %.0f HP)", count, on_each, health)
    end
  end
  local needed, magazines, tops = rounds_of(fight, turret, stand)
  if needed > kit.rounds then
    local text = "ammo: the fight takes %d of her rounds and one magazine (%d) to spare, she holds %d"
    return false, string.format(text, needed - turret.magazine, turret.magazine, kit.rounds), needed
  end
  return true, { seconds = fight.seconds, rounds = fight.rounds, magazines = magazines, tops = tops }
end

return M

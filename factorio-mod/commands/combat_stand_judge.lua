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
-- - judge(e, group, kit, nums, turret, stand): with the turrets `stand.healths` beside her (each
--   turret's health: a placed one's live, a carried one's max), the first #`stand.loads` of them
--   standing already with those rounds in each --
--   true and {seconds, rounds, magazines} (magazines: each new turret's load), else false and
--   why ("gun: ...", "ammo: ...", "strong: ..."). The fight: the units killed one by one, each by
--   every gun at once (her gun's and the turrets' damage a round against its resistances, at their
--   rates) from its live health; the rounds it takes -- her share and the new turrets' whole
--   magazines -- within her rounds, each placed turret's share within its own load; the units' swarm
--   (nest_safety.swarm_damage: every unit in touch until its turn) shared evenly by her and the
--   turrets, so that her share leaves her above RESERVE_SHARE and each turret's share leaves it
--   standing.
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local safety = require("commands.nest_safety")

local M = {}

M.MAX_TURRETS = 2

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
    out.rounds = out.rounds + math.ceil(hp / (damage / rate) - 1e-9)
    out.on_her = out.on_her + (row.dps or 0)
    out.on_turret = out.on_turret + on_turret(row, proto, turret.resistances)
  end
  return out
end

-- Why the fight's rounds are short, or nil; each new turret's magazines. Her rounds feed her gun
-- and the new turrets' whole magazines; a placed turret's load feeds only its own share.
local function short_of_rounds(fight, kit, turret, stand)
  local share = fight.rounds * turret.rate / fight.rate -- (one turret's rounds)
  local per_turret = math.ceil(share / turret.magazine)
  local hers = math.ceil(fight.rounds * (fight.rate - #stand.healths * turret.rate) / fight.rate)
  local needed = hers + (#stand.healths - #stand.loads) * per_turret * turret.magazine
  if needed > kit.rounds then
    local why = string.format("ammo: the fight takes %d of her rounds, she holds %d", needed, kit.rounds)
    return why, per_turret
  end
  for _, load in ipairs(stand.loads) do
    if load < share then
      local why = "ammo: a turret of hers holds %d rounds, its share is %d"
      return string.format(why, load, math.ceil(share)), per_turret
    end
  end
  return nil, per_turret
end

function M.judge(e, group, kit, nums, turret, stand)
  local guns, count = #stand.healths, #group.units
  local fight, why = sums(group, nums, turret, guns)
  if not fight then
    return false, why
  end
  local short, magazines = short_of_rounds(fight, kit, turret, stand)
  if short then
    return false, short
  end
  local share = 1 / (1 + guns)
  local on_her = safety.swarm_damage(fight.on_her, fight.seconds, count) * share
  local above = math.max(0, e.health - threat.RESERVE_SHARE * e.max_health)
  if on_her >= above then
    return false,
      string.format(
        "strong: %d units take her below her reserve beside %d turret(s) (%.0f damage, %.0f HP above it)",
        count,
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
  return true, { seconds = fight.seconds, rounds = fight.rounds, magazines = magazines }
end

return M

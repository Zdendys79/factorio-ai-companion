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
--   true and {seconds, rounds, magazines, tops} (magazines: each new turret's load; tops: the
--   magazines each placed turret is topped up with), else false and why ("gun: ...", "ammo: ...",
--   "strong: ..."). The fight: the units killed one by one, each by every gun at once (her gun's
--   and the turrets' damage a round against its resistances, at their rates) from its live health,
--   each of the other guns spending up to one round more on it as it dies; the rounds it takes --
--   her share, the new turrets' whole magazines and the top-up of a placed turret below its share
--   -- within her rounds less one magazine (its margin: magazine_size from the prototype); the units' swarm
--   (nest_safety.swarm_damage: every unit in touch until its turn) shared evenly by her and the
--   turrets, so that her share leaves her above RESERVE_SHARE -- above nothing when the units
--   outrun her (combat_flight.escapes: no flight succeeds, the stand is where she loses least) --
--   and each turret's share leaves it standing.
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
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

-- Why the fight's rounds are short, or nil; each new turret's magazines and each placed one's
-- top-up (magazines). Her rounds feed her gun, the new turrets' whole magazines and the top-up of
-- every placed turret whose load is below its share.
local function short_of_rounds(fight, kit, turret, stand)
  local share = fight.rounds * turret.rate / fight.rate -- (one turret's rounds)
  local per_turret = math.ceil(share / turret.magazine)
  local hers = math.ceil(fight.rounds * (fight.rate - #stand.healths * turret.rate) / fight.rate)
  local needed = hers + (#stand.healths - #stand.loads) * per_turret * turret.magazine
  local tops = {}
  for i, load in ipairs(stand.loads) do
    tops[i] = math.max(0, math.ceil((share - load) / turret.magazine - 1e-9))
    needed = needed + tops[i] * turret.magazine
  end
  if needed + turret.magazine > kit.rounds then -- (one magazine to spare: the judge's margin)
    local text = "ammo: the fight takes %d of her rounds and one magazine (%d) to spare, she holds %d"
    local why = string.format(text, needed, turret.magazine, kit.rounds)
    return why, per_turret, tops
  end
  return nil, per_turret, tops
end

function M.judge(e, group, kit, nums, turret, stand)
  local guns, count = #stand.healths, #group.units
  local fight, why = sums(group, nums, turret, guns)
  if not fight then
    return false, why
  end
  local short, magazines, tops = short_of_rounds(fight, kit, turret, stand)
  if short then
    return false, short
  end
  local share = 1 / (1 + guns)
  local on_her = safety.swarm_damage(fight.on_her, fight.seconds, count) * share
  -- (units that outrun her: no flight succeeds, the stand is where she loses least -- her whole
  -- health its bar, not her reserve)
  local outrun = not flight_way.escapes(e, group)
  local floor = outrun and 0 or threat.RESERVE_SHARE * e.max_health
  local above = math.max(0, e.health - floor)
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
  return true, { seconds = fight.seconds, rounds = fight.rounds, magazines = magazines, tops = tops }
end

return M

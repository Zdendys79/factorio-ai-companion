-- Which fights at worms the combat arena measured as won (factorio-ai docs/combat.md 7.6; P28: the balance of
-- a fight, by which weapon it is fought, is learnt in the arena) -- the one table of it, asked by the judge
-- of the worm techniques (nest_technique).
--
-- Why: a reckoning says what a fight costs where its shares were measured; at more or harder worms, with
-- poorer arms or another weapon it is a guess, and a wrong yes costs a companion her life.
-- What:
-- - unmeasured(kind, group, parts, crowd): why the fight of `group` by the technique `kind` ("circle",
--   "grenade") at the worms of `parts` among `crowd` units (nest_units_judge.at_worms: a nest's defenders or
--   those seen, whatever stands there) rests on nothing measured, or nil: a row of WON covers it -- no more
--   worms than the row's, none harder (max health) than its kind, no more units, no fewer members, every
--   member's arms no worse (the damage she does the worm, her range, the worm's to her). The words name the
--   companions, for more of them may be what the row takes, and end in "(arms)" where better arms bring the
--   fight under a row, so the judge asks for them. A lone companion needs no row: she attacks nothing
--   (nest_gather.alone);
-- - forced(): the one technique a trial of the arena lets the judge use ("circle", "grenade"), or nil.
--   On trial (storage.technique_trial: technique_trial.lua) no row is asked.
local numbers = require("commands.combat_numbers")
local toll = require("commands.worm_toll")
local units_judge = require("commands.nest_units_judge")

local M = {}

local SMALL, MEDIUM = "small-worm-turret", "medium-worm-turret"
local PLAIN, PIERCING = "firearm-magazine", "piercing-rounds-magazine"
local SMG, LIGHT, HEAVY = "submachine-gun", "light-armor", "heavy-armor"

-- won with nobody fallen: `most` worms, the hardest a `worm`, by members with these arms at least;
-- `members`: the fewest that won so (none named: any group); `units`: the most that were among them, as the
-- judge counts them (none named: any number); `seen`: the most where more stand than the spawners there
-- keep, for half of what those keep stood in the arena and the rest came out one by one. The medium
-- worms with no units were played beside spawners alone, the harder scene, with nobody fallen: two in light
-- armour, three in heavy; to small ones alone the grenades were thrown with no round fired, so any gun does.
-- Nine small worms among 28 standing units have no row: in either armour one of the fights played cost a
-- companion; by three they won beside a small guard too, one down to 14 health: too near to be a row.
local SMALL_GUARD = 14 -- the units that stood beside two spawners: so many seen, or one spawner's to keep
local THREE_SPAWNERS = 42 -- the units three biter spawners keep, as the judge counts them (28 stood there)
local FIVE_SPAWNERS, TEN_SPAWNERS = 70, 140 -- those of five and ten (35 and 70 stood there)
local WON = {
  { kind = "circle", worm = SMALL, most = 1, gun = "pistol", ammo = PLAIN },
  { kind = "circle", worm = SMALL, most = 3, gun = SMG, ammo = PLAIN, armour = LIGHT },
  { kind = "circle", worm = SMALL, most = 4, gun = SMG, ammo = PIERCING, armour = HEAVY,
    members = 2, units = TEN_SPAWNERS, seen = FIVE_SPAWNERS },
  { kind = "circle", worm = SMALL, most = 6, gun = SMG, ammo = PIERCING, armour = HEAVY,
    members = 3, units = 0 },
  { kind = "circle", worm = MEDIUM, most = 1, gun = SMG, ammo = PIERCING, armour = LIGHT },
  { kind = "grenade", worm = SMALL, most = 4, gun = SMG, ammo = PLAIN, armour = LIGHT,
    members = 2, units = FIVE_SPAWNERS, seen = THREE_SPAWNERS },
  { kind = "grenade", worm = SMALL, most = 6, gun = SMG, ammo = PLAIN, armour = LIGHT,
    members = 3, units = THREE_SPAWNERS },
  { kind = "grenade", worm = SMALL, most = 7, gun = SMG, ammo = PIERCING, armour = HEAVY,
    members = 2, units = THREE_SPAWNERS },
  { kind = "grenade", worm = SMALL, most = 8, gun = SMG, ammo = PLAIN, armour = LIGHT,
    members = 4, units = THREE_SPAWNERS },
  { kind = "grenade", worm = SMALL, most = 4, gun = SMG, ammo = PIERCING, armour = HEAVY,
    members = 2, units = TEN_SPAWNERS, seen = FIVE_SPAWNERS },
  { kind = "grenade", worm = SMALL, most = 7, gun = SMG, ammo = PIERCING, armour = HEAVY,
    members = 4, units = TEN_SPAWNERS, seen = FIVE_SPAWNERS },
  { kind = "grenade", worm = SMALL, most = 7, gun = SMG, ammo = PLAIN, armour = LIGHT,
    members = 2, units = SMALL_GUARD },
  { kind = "grenade", worm = SMALL, most = 9, gun = SMG, ammo = PLAIN, armour = LIGHT,
    members = 4, units = SMALL_GUARD },
  { kind = "grenade", worm = SMALL, most = 3, gun = "pistol", ammo = PLAIN, armour = LIGHT, units = 0 },
  { kind = "grenade", worm = MEDIUM, most = 2, gun = SMG, ammo = PIERCING, armour = HEAVY },
  { kind = "grenade", worm = MEDIUM, most = 2, gun = SMG, ammo = PIERCING, armour = LIGHT, members = 3 },
  { kind = "grenade", worm = MEDIUM, most = 2, gun = "pistol", ammo = PLAIN, armour = LIGHT, units = 0 },
  { kind = "grenade", worm = MEDIUM, most = 3, gun = "pistol", ammo = PLAIN, armour = HEAVY, units = 0 },
}

local function max_health(name)
  local proto = prototypes.entity[name]
  return proto and proto.get_max_health() or 0
end

-- The worms of `parts`: how many, and the hardest one's name.
local function worms_of(parts)
  local count, hardest = 0, nil
  for _, rec in ipairs(parts) do
    if rec.type == "turret" then
      count = count + 1
      if not hardest or max_health(rec.name) > max_health(hardest) then
        hardest = rec.name
      end
    end
  end
  return count, hardest
end

-- Whether the arms of `nums` are no worse against the worm `name` than those of the numbers `least`.
local function no_worse(nums, least, name)
  local hers, theirs = nums.by_name[name] or {}, least.by_name[name] or {}
  return nums.range >= least.range
    and nums.rate * (hers.per_round or 0) >= least.rate * (theirs.per_round or 0)
    and toll.at_stand(hers) <= toll.at_stand(theirs)
end

-- Whether every member of `group` fights with the arms of the row `won` at least.
local function armed_as(won, group)
  local least = numbers.for_her(won.gun, won.ammo, won.armour, group[1].e.force)
  for _, m in ipairs(group) do
    if not (least and no_worse(m.nums, least, won.worm)) then
      return false
    end
  end
  return true
end

-- Whether `crowd` units round the worms of `parts` are no more than the row `won` was won among.
local function so_many_met(won, parts, crowd)
  local kept = crowd <= units_judge.defenders(parts)
  return crowd <= ((kept and won.units or won.seen or won.units) or crowd)
end

function M.unmeasured(kind, group, parts, crowd)
  if storage.technique_trial then
    return nil
  end
  local count, hardest = worms_of(parts)
  local by_arms = false
  for _, won in ipairs(WON) do
    local covers = won.kind == kind and count <= won.most and max_health(hardest) <= max_health(won.worm)
    if covers and #group >= (won.members or 0) and so_many_met(won, parts, crowd) then
      if armed_as(won, group) then
        return nil
      end
      by_arms = true
    end
  end
  local text = "%s: not measured as won in the arena: %d worm(s), the hardest a %s, by %d companion(s)%s%s"
  local among = crowd > 0 and string.format(", among %d units", crowd) or ""
  return string.format(text, kind, count, hardest, #group, among, by_arms and " (arms)" or "")
end

function M.forced()
  local trial = storage.technique_trial
  return trial ~= "any" and trial or nil
end

return M

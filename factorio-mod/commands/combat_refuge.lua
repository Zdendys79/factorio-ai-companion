-- The fight at a place a flight ends at (factorio-ai docs/combat.md 3.4, 3.7; P28: a flight goes to our
-- turrets, all fight together) -- for commands/combat_engage_rule.lua and commands/combat_aside.lua.
--
-- Why: judged for one companion alone, a turret place all of them win at was no refuge, or was one
-- where each fell in her turn; and once there the turrets in their hands stayed in their hands, while one
-- held the rounds the turrets and the other lacked.
-- What: one reckoning, any camp's fight (nest_camp_judge.at), of those who are there with the gun turrets
-- that fire on what comes there and the rounds of all together --
-- - saves_at(cid, e, at, group, kit, nums): whether a flight from `group` goes to the place `at`, or stays
--   there: those who come (comers: she, and every armed companion there or on the same flight) win with the
--   turrets there and those they carry; from units faster than her (combat_flight.faster) also where
--   each of them lives through it beside those turrets, though one may fall (nest_units_judge.
--   survives_beside): caught on open ground she would not; unarmed (no `kit`): the turrets there lose none
--   to it, their rounds enough (nest_units_judge.hold_alone);
-- - holds_at(cid, e, at, group, kit, nums): whether she alone wins there with the turrets that stand: another
--   may be called off them any time, and a step aside too many costs less than a fight lost;
-- - stand_with(party, at, group): the fight of the members `party` with `group` at `at` once they are all
--   there, by the same bar as saves_at, or nil: who is called to a flight that ends there (combat_allies);
-- - settle(cid, e, at, group, kit, nums): what makes it so, at every look at the place: the turrets she
--   carries set down (combat_stand.set_beside), each turret there loaded with its share of the rounds the
--   fight takes, and what a companion lacks for her own gun put into the turret nearest to `at`, out of which
--   she takes it (no player can put an item into another's hands).
local u = require("commands.init")
local arms_kept = require("commands.arms_kept")
local camp_judge = require("commands.nest_camp_judge")
local camp_stand = require("commands.camp_stand")
local command_args = require("commands.command_args")
local flight_way = require("commands.combat_flight")
local guard_need = require("commands.guard_need")
local havens = require("commands.combat_haven")
local machine_empty = require("commands.machine_empty")
local nearest = require("commands.nearest")
local roam_members = require("commands.roam_members")
local safety = require("commands.nest_safety")
local stand = require("commands.combat_stand")
local tools = require("commands.combat_tools")
local turret_place = require("commands.turret_place")
local units = require("commands.nest_units_judge")

local M = {}

local function is_there(e, at)
  return u.distance(e.position, at) <= flight_way.STAND
end

-- Whether the companion `m` fights `group` at `at` too: she is there, or flees from it to no other turrets.
local function comes(m, at, group)
  if is_there(m.e, at) then
    return true
  end
  local rec = storage.combat_loop and storage.combat_loop[m.cid]
  local goal = havens.flees_from(rec, group) and rec.flight.armed_refuge
  return goal == nil or (goal and is_there({ position = goal }, at))
end

-- The armed ones who fight `group` at `at`, she first ({cid, e, kit, nums}).
local function comers(cid, e, at, group, kit, nums)
  local out = { { cid = cid, e = e, kit = kit, nums = nums } }
  for _, m in ipairs(safety.members()) do
    if m.cid ~= cid and m.kit and comes(m, at, group) then
      out[#out + 1] = m
    end
  end
  return out
end

-- The gun turrets member `m` still has to set down for her stand.
local function in_hand(m)
  return camp_stand.holds(m) - #camp_stand.standing(m.cid, m.e)
end

local function carried(party)
  local count = 0
  for _, m in ipairs(party) do
    count = count + in_hand(m)
  end
  return count
end

-- The fight of `party` with `group` at the place `at` of `surface` beside our loaded gun turrets that fire on
-- what comes there and `new` more of theirs, a round of anybody's fired by whichever gun needs it (settle):
-- {seconds, rounds (the turrets'), guns, magazine}; nil: no turret stands there loaded, or it is lost.
local function fight_at(surface, party, group, at, new)
  local count, held, ammo = guard_need.loaded_at(surface, at)
  if count == 0 then
    return nil
  end
  local rate = 0
  for _, m in ipairs(party) do
    held, rate = held + m.kit.rounds, rate + m.nums.rate
  end
  local beside = { count = count, rounds = held, magazine = ammo }
  local names = roam_members.names_of(group)
  local lost, seconds, rounds, turret = camp_judge.at(party, names, new, false, beside)
  if lost or rounds + seconds * rate > held then
    return nil
  end
  return { seconds = seconds, rounds = rounds, guns = count + new, magazine = turret.magazine }
end

-- The same where `party` need only live through it (module header: saves_at), one after the other as each is
-- bitten alone; nil: one of them does not, or the rounds of all are too few.
local function last_stand(surface, party, group, at, new)
  local count, held, ammo = guard_need.loaded_at(surface, at)
  if count == 0 then
    return nil
  end
  local names, rounds = roam_members.names_of(group), 0
  local beside = { turret = tools.turret(party[1].e.force, ammo), count = count + new }
  for _, m in ipairs(party) do
    local lives, needed = units.survives_beside(m, names, beside)
    if not lives then
      return nil
    end
    held, rounds = held + m.kit.rounds, math.max(rounds, needed)
  end
  local seconds = 0
  for name, n in pairs(names) do
    seconds = seconds + n * units.seconds_to_kill(party, name, nil, beside)
  end
  return rounds <= held and { seconds = seconds, rounds = rounds, guns = beside.count,
    magazine = beside.turret.magazine } or nil
end

-- The fight of `party` with `group` at `at` beside the turrets there and all they carry, as `e` would have it
-- (module header: saves_at) -- the whole health of those at bay there is the bar (combat_flight.at_bay):
-- fight_at's answer, or nil: `at` is no place for her.
local function stand_of(e, party, group, at)
  local new, bodies = carried(party), {}
  for i, m in ipairs(party) do
    local body = is_there(m.e, at) and flight_way.at_bay(m.e, group) or m.e
    bodies[i] = { cid = m.cid, e = body, kit = m.kit, nums = m.nums }
  end
  return fight_at(e.surface, bodies, group, at, new)
    or flight_way.faster(e, group) and last_stand(e.surface, party, group, at, new)
    or nil
end

function M.holds_at(cid, e, at, group, kit, nums)
  local her = { cid = cid, e = flight_way.at_bay(e, group), kit = kit, nums = nums }
  return fight_at(e.surface, { her }, group, at, 0) ~= nil
end

function M.stand_with(party, at, group)
  return stand_of(party[1].e, party, group, at)
end

function M.saves_at(cid, e, at, group, kit, nums)
  if not (kit and nums) then
    local count, loaded, ammo = guard_need.loaded_at(e.surface, at)
    if count == 0 then
      return false
    end
    local hold, needed = units.hold_alone(tools.turret(e.force, ammo), (roam_members.names_of(group)), count)
    return hold and needed <= loaded
  end
  return stand_of(e, comers(cid, e, at, group, kit, nums), group, at) ~= nil
end

-- The magazines member `m` has beyond what her own gun fires in the `fight`; below 0: she lacks so many.
local function spare_of(m, fight)
  return arms_kept.carried(m.e, m.kit.ammo) - math.ceil(fight.seconds * m.nums.rate / m.nums.magazine)
end

-- Our turrets round `at` in the reach of her body `e`.
local function turrets_there(e, at)
  local out, reach = {}, command_args.reach(e) - 0.5
  for _, turret in pairs(havens.guns(e, at, flight_way.STAND)) do
    out[#out + 1] = u.distance(turret.position, e.position) <= reach and turret or nil
  end
  return out
end

-- The `lack` magazines of member `m` taken out of the turret `hoard`, which keeps `each`.
local function take(m, hoard, each, lack)
  local held, kind = arms_kept.loaded(hoard)
  local count = math.min(lack, held - each)
  if count > 0 then
    local inside = hoard.get_inventory(defines.inventory.turret_ammo)
    machine_empty.move({ entity = m.e }, inside, hoard, kind, count)
  end
end

-- What the others of `party` at `at` lack for their guns in the `fight`, magazines.
local function lacked(m, party, at, fight)
  local count = 0
  for _, other in ipairs(party) do
    if other.cid ~= m.cid and is_there(other.e, at) then
      count = count + math.max(0, -spare_of(other, fight))
    end
  end
  return count
end

-- Member `m`'s part of the sharing at `at` (module header: settle), `each`: a turret's magazines.
local function share(m, party, at, fight, each)
  local there, spare = turrets_there(m.e, at), spare_of(m, fight)
  local hoard = nearest.closest_in(there, at)
  if hoard and spare < 0 then
    return take(m, hoard, each, -spare)
  end
  for _, turret in ipairs(there) do
    local held, kind = arms_kept.loaded(turret)
    local due = each + (turret == hoard and lacked(m, party, at, fight) or 0) - held
    local count = (kind == nil or kind == m.kit.ammo) and math.min(due, spare) or 0
    if count > 0 then
      turret_place.fill(m.e, turret, m.kit.ammo, count)
      spare = spare - count
    end
  end
end

function M.settle(cid, e, at, group, kit, nums)
  local party = comers(cid, e, at, group, kit, nums)
  local fight = stand_of(e, party, group, at)
  if not fight then
    return -- (no place for her: she leaves it)
  end
  local each = camp_stand.magazines(fight.rounds, fight.guns, fight.magazine)
  local new = in_hand(party[1])
  if new > 0 then
    local plan = { near = {}, tops = {}, magazines = each, seconds = fight.seconds }
    stand.set_beside(cid, e, group, kit, plan, new)
  end
  share(party[1], party, at, fight, each)
end

return M

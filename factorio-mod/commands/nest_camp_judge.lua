-- Whether the companions win against a camp, units on one place with no nest (factorio-ai docs/combat.md 3.5,
-- 3.6; P28), before the fight and in it.
--
-- Why: the order for a camp, the defence of the base and each member's stand must say the same of one crowd;
-- asked each by its own reckoning they sent her where the other fled.
-- What:
-- - judge(group, names, kit, beside): why the group does not clear a camp (roam_book: units camped on one
--   place, `names` their counts by name; `kit`: how many such fights' rounds they carry, fight_kit; 1 in an
--   open order; `beside`: the base's turrets that reach it, guard_need.standing_at's, or nil) and what a
--   member lacks, or nil, the fight's seconds and its plan (camp_plan).
--   Safe is: armed; the guns win against all its units at once, alone or with the fewest turrets that do
--   (fight; else NO_BACKLINE), which the stands hold (camp_stand.holds), of a whole kit the spare ones too
--   (nest_backline.oversized; "turret: #cid needs N ...": her share of them, with the magazines they and the
--   guns take asked at once); the rounds of
--   her gun and of her stand's turrets -- of those held as many as they load, up to the spare (most_set).
--   A fight lost, or short of turrets, only for a hurt member's health now is "busy: #cid heals first
--   (...)": nothing asked for her;
-- - at(group, names, turrets, healed, beside), fight(group, names, healed, beside): that fight's reckoning;
-- - dry(group, names, plan): what the fight, should a member's rounds run out in it, teaches
--   (nest_strength.dry_lesson), or nil.
local ArmsKept = require("commands.arms_kept")
local fight_kit = require("commands.fight_kit")
local backline_rule = require("commands.nest_backline")
local camp_stand = require("commands.camp_stand")
local safety = require("commands.nest_safety")
local step_cause = require("commands.step_cause")
local tools = require("commands.combat_tools")
local units = require("commands.nest_units_judge")

local M = {}

-- Why the camp's units (`names`: their counts by name) win the fight against the group's guns with `turrets`
-- gun turrets (0: none) beside it -- all at once, before their swarm takes a member below her reserve (from
-- her health now; `healed`: from her max health) or destroys a turret (nest_units_judge.defenders_why) --, or
-- nil, the fight's seconds, the rounds the turrets fire and the turret's numbers (nil with none). `turrets`
-- are the members' own, `beside` those that stand there loaded: all fire the weakest of their magazines.
function M.at(group, names, turrets, healed, beside)
  local ammo, guns = group[1].kit.ammo, turrets + (beside and beside.count or 0)
  if beside and (turrets == 0 or ArmsKept.stronger(ammo, beside.magazine) == ammo) then
    ammo = beside.magazine
  end
  local turret = guns > 0 and tools.turret(group[1].e.force, ammo) or nil
  if guns > 0 and not turret then
    return "ammo: a gun turret does not fire " .. tostring(ammo)
  end
  local count = 0
  for _, n in pairs(names) do
    count = count + n
  end
  local near = { live = count, booked = 0, names = names, now = not healed }
  local line = turret and { turret = turret, on_turret = units.on_turret(turret), count = guns }
  local why, rounds, _, seconds = units.defenders_why(group, {}, 0, line, near)
  if why then
    return why
  elseif beside and rounds * beside.count / guns > beside.rounds then
    return "ammo: the turrets that stand there hold too few rounds"
  end
  return nil, seconds, rounds, turret
end

-- The fewest gun turrets with which the group wins a camp's fight, and at's answers; or nil and why the most
-- its stands take (backline_rule.MOST) lose it: fewer never win then. `healed`, `beside`: as at's.
function M.fight(group, names, healed, beside)
  local most = backline_rule.MOST * #group
  local lost = M.at(group, names, 0, healed, beside) and M.at(group, names, most, healed, beside)
  if lost then
    return nil, lost
  end
  for turrets = 0, most do
    local why, seconds, rounds, turret = M.at(group, names, turrets, healed, beside)
    if not why then
      return turrets, seconds, rounds, turret
    end
  end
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

-- The camp's fight as nest_arms asks it of a better armed group: why it is lost (`beside`: at's), beside
-- turrets of its own where the group may have them, or nil.
local function camp_lost(names, beside)
  return function(armed)
    if not backline_rule.usable(armed) then
      return (M.at(armed, names, 0, false, beside))
    end
    local won, why = M.fight(armed, names, false, beside)
    return not won and why or nil
  end
end

-- Why the group does not win a camp of `names` while no gun turret is to be had, or nil: its guns lose
-- alone -- a hurt member heals first where they win at the members' max health. `fight`: as camp_in_hand's.
local function guns_only(group, fight)
  local names, beside = fight.names, fight.beside
  local lose = not backline_rule.usable(group) and M.at(group, names, 0, false, beside) or nil
  if not lose then
    return nil
  elseif not M.at(group, names, 0, true, beside) then
    return heals_first(group, lose)
  end
  local why = string.format("%s (%s)", safety.NO_BACKLINE, lose)
  return safety.arms_short(group, why, camp_lost(names, beside), nil, fight.rest)
end

-- The magazines each of the `turrets` of the members' own is loaded with for `kit` fights of `rounds` fired
-- by them and those `beside` them.
local function each_of(turrets, rounds, turret, kit, beside)
  local guns = turrets + (beside and beside.count or 0)
  return turret and camp_stand.magazines(kit * rounds, guns, turret.magazine) or 0
end

-- `count` less the turrets the members of `group` left standing off their stands: those are of the spare.
local function less_left(group, count)
  for _, m in ipairs(group) do
    local _, off = camp_stand.standing(m.cid, m.e)
    count = count - off
  end
  return count
end

-- Why the stands of `group` hold fewer turrets than the `fight` ({names, kit, beside}: judge's) takes that
-- `count` of them win, with the spare of its kit, and all each member lacks for it -- her even share of them,
-- the magazines they and her gun take --, or nil.
local function stands_short(group, count, fight)
  local asked = math.max(count, less_left(group, backline_rule.oversized(count, group, fight.kit)))
  local why, need = backline_rule.camp_kit(group, asked, camp_stand.holds) -- (asked of them, short or not)
  local _, held = camp_stand.shares(group, asked)
  if held >= asked then
    return nil
  end
  local _, seconds, rounds, turret = M.at(group, fight.names, count, true, fight.beside)
  local each, loads = each_of(count, rounds, turret, fight.kit, fight.beside), {}
  for _, m in ipairs(group) do
    loads[m.cid] = math.ceil(count / #group) * each * turret.magazine
  end
  local _, magazines = safety.ammo_short(group, { seconds = seconds, loads = loads, kit = fight.kit })
  return why, step_cause.also(need, magazines)
end

-- The camp's `fight` ({names, kit, beside}: judge's; rest: safety.arms_short's) with its turrets at the
-- members' stands or in their hands: nil, the turrets and its seconds; or why not -- one lost, or short of
-- turrets, only for a hurt member's health now: she heals first (short of even those it takes at her max
-- health: their kit).
local function camp_in_hand(group, fight)
  local names, beside = fight.names, fight.beside
  local turrets, seconds = M.fight(group, names, false, beside)
  local function healed() -- (the turrets it takes at their max health: asked only when it counts)
    return M.fight(group, names, true, beside)
  end
  if not turrets then
    if seconds:sub(1, 4) == "gun:" and healed() then
      return heals_first(group, seconds)
    end
    return safety.arms_short(group, seconds, camp_lost(names, beside), nil, fight.rest)
  end
  local why, need = stands_short(group, turrets, fight)
  local fewer = why and healed()
  if fewer and fewer < turrets then -- (fewer once she heals: no turret asked for more)
    local still, lacking = stands_short(group, fewer, fight)
    return still or heals_first(group, why), lacking
  end
  if why then
    return why, need
  end
  return nil, turrets, seconds
end

-- The camp's fight won with `turrets` at the members' stands: {turrets, seconds, beside, magazines (each of
-- their turrets', for `kit` such fights), parts, loads (cid -> camp_stand.part, and its rounds)}, or nil:
-- lost.
local function camp_plan(group, names, turrets, kit, beside)
  local lost, seconds, rounds, turret = M.at(group, names, turrets, false, beside)
  if lost then
    return nil
  end
  local each = each_of(turrets, rounds, turret, kit, beside)
  local plan = { turrets = turrets, seconds = seconds, beside = beside, magazines = each }
  plan.parts, plan.loads = {}, {}
  local shares = camp_stand.shares(group, turrets)
  for _, m in ipairs(group) do
    local part = camp_stand.part(m, shares[m.cid], each)
    plan.parts[m.cid], plan.loads[m.cid] = part, turret and part.load * turret.magazine or 0
  end
  return plan
end

function M.dry(group, names, plan)
  local lost, plain = M.at(group, names, plan.turrets, false, plan.beside)
  return not lost and safety.dry_of(group, plain, plan.loads) or nil
end

-- The most turrets the stands of `group` have in a fight won with `least` of them: fight_kit's share of
-- those, one or two a member in any case (a fight won without them is surer beside them), as far as held --
-- those left standing farther off are of that spare: a fight that moves scatters no more.
local function most_set(group, least)
  local spare = less_left(group, math.max(fight_kit.SHARE * least, backline_rule.STAND_TURRETS * #group))
  local _, held = camp_stand.shares(group, math.max(least, spare))
  return held
end

-- judge's answers (module header) with the turrets `beside` counted.
local function camp_judged(group, names, kit, beside)
  local fight = { names = names, kit = kit, beside = beside }
  function fight.rest(fighters)
    local short, need = camp_judged(fighters, names, kit, beside)
    return not short or need ~= nil, short and need or nil
  end
  local why = safety.unarmed(group)
  if why then
    return why
  end
  if next(names or {}) == nil then
    return "the camp's units are not known by name: no fight is judged on none"
  end
  local least, seconds, need
  why, need = guns_only(group, fight)
  if why then
    return why, need
  end
  why, least, seconds = camp_in_hand(group, fight)
  if why then
    return why, least -- (refused: the second value is what a member lacks)
  end
  for turrets = most_set(group, least), least, -1 do
    local plan = camp_plan(group, names, turrets, kit, beside)
    if plan and safety.holds_rounds(group, { seconds = plan.seconds, loads = plan.loads, kit = kit }) then
      return nil, seconds, plan
    end
  end
  local loads = camp_plan(group, names, least, kit, beside).loads
  return safety.ammo_short(group, { seconds = seconds, loads = loads, kit = kit })
end

function M.judge(group, names, kit, beside)
  if beside then
    local why, seconds, plan = camp_judged(group, names, kit or 1, beside)
    if not why then
      return nil, seconds, plan
    end
  end
  return camp_judged(group, names, kit or 1) -- (lost beside them: what the members lack is theirs to have)
end

return M

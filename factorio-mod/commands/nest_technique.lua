-- Whether a worm technique covers the worms of a nest (factorio-ai docs/combat.md 3.5; P28, his
-- answer to question 5 and his words on the clearing: a worm is never fought with static turrets;
-- it hits only a target that keeps one direction, so she fights it on the move -- circling it with
-- her gun -- or by grenades thrown from the edge of its range and a timely retreat) -- every number
-- from the prototypes (commands/combat_tools.lua, commands/combat_numbers.lua).
--
-- Why: a worm outranges her gun, so a gun fight standing in its range is refused; a technique turns
-- that refusal into a fight on the move or its needs (grenades), which the clearing's kit then gets.
-- What: judge(group, parts, live_hp, crowd, strength, kit) -> technique, or nil and why (`crowd`: the units
-- that meet them there, nest_units_judge.at_worms; `strength`: what its worms proved in a lost fight,
-- nest_strength.of_worms: the seconds and the grenades times that; `kit`: how many such fights' grenades they
-- carry, fight_kit). What a worm does to a member on the move and the health she leaves its range with are
-- worm_toll's, the fight's own bar:
-- - circling first (it needs nothing but her rounds): the whole group at one worm after the other, each
--   member on the move at her gun's range less her walk's arrival, inside the other worms' reach too where
--   they stand close: per worm the seconds it takes to fall (nest_units_judge.seconds_to_kill at the part of
--   the group's rounds that are at it: ON_WORM) and her walk in and out, or over from the one before;
--   meanwhile every standing worm that reaches her there may spit at her alone. Every member, healed to
--   HEAL_SHARE, wins it
--   - in one go -- to a place no other worm reaches, where she heals -- never below the health she leaves
--     with;
--   - or in goes: each until the first member is at her reserve, all healed before the next, where that way
--     out never costs more than the reserve and what a go takes off the worm beyond what it regrows kills it
--     in GOES_MOST;
--   "circle: ... take #cid below the reserve ... (armour)" else; the seconds count the heals too;
-- - else grenades (her force's recipe unlocked, or a member holds some): her way in to a throw -- from the
--   worm's range to the grenade's range less her walk's arrival, and the throw's cooldown -- on the run under
--   every worm whose range covers that stand must leave each member, healed to HEAL_SHARE, the health she
--   goes out with (what her way out costs is in it); the grenades the worms' live health takes (one
--   grenade's area damage against their resistances, to every worm within its radius of the one it is thrown
--   at), with what they regrow from throw to throw: while the members go in and out and heal, among units as
--   long as the arena measured; short of them:
--   "grenade: #cid needs ..." -- every member throws, each holds her share, `kit` times over -- and it is
--   noted for each short member (arms_keep.for_items);
-- - a fight reckoned as won that no measured one covers is refused as not measured (technique_measured, which
--   also lets a trial of the arena judge without it, by one technique alone);
-- - neither: "worm: <WORM_RULE>; no technique covers it (<causes>)" -- the grenade's cause named before its
--   research too ("grenade: not researched" where the throws would win): what it could not win is no reason
--   to research it;
-- - the technique: {kind = "circle" | "grenade", worms = {{unit, fire, near, regrown}} (circling: the
--   damage a second it does to the member it hits most, no nearer than `near` tiles; the seconds the group's
--   guns take for what it regrows between the goes), grenades (its throws), seconds}.
local u = require("commands.init")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local Asks = require("commands.arms_asks")
local toll = require("commands.worm_toll")
local measured = require("commands.technique_measured")
local units = require("commands.nest_units_judge")
local step_cause = require("commands.step_cause")

local M = {}

-- measured in the combat arena (docs/combat.md 7.6): the part of the group's rounds that hit the worm it
-- circles, the rest its units; the most goes a worm fell in; the seconds from one round of grenades to the
-- next among units, the mean of 15 fights: they break the goes off, and the worm regrows meanwhile
local ON_WORM = 0.6
local GOES_MOST = 7
local ROUND_AMONG_UNITS = 29
local WORM_RULE = "a worm is fought only on the move or by grenades"

-- The seconds her healing of `damage` takes (her prototype's healing, after its time in combat).
local function heal_seconds(group, damage)
  local proto = prototypes.entity[group[1].e.name]
  local per_second = (proto.healing_per_tick or 0) * 60
  if damage <= 0 or per_second <= 0 then
    return 0
  end
  return damage / per_second + (proto.ticks_to_stay_in_combat or 0) / 60
end

-- The health her body `e` goes into a worm's range with: she heals to it first.
local function healed(e)
  return threat.HEAL_SHARE * e.max_health
end

-- The health the structure `name` regrows a second.
local function regrown(name)
  return (prototypes.entity[name].healing_per_tick or 0) * 60
end

-- The worms of `parts` as the group kills them: {rec, hp, kill = the seconds it takes to fall, reach = its
-- range}, the slowest first -- all that still stand spit meanwhile, so no order costs more: the fight may
-- take any --; or nil and why the guns do not kill one.
local function kills_of(group, parts, live_hp)
  local out = {}
  for _, rec in ipairs(parts) do
    if rec.type == "turret" then
      local hp = live_hp(rec)
      local kill, why = units.seconds_to_kill(group, rec.name, hp)
      if not kill then
        return nil, why
      end
      out[#out + 1] = { rec = rec, hp = hp, kill = kill / ON_WORM, reach = numbers.reach(rec.name) }
    end
  end
  table.sort(out, function(a, b)
    if a.kill ~= b.kill then
      return a.kill > b.kill
    end
    return a.rec.unit < b.rec.unit
  end)
  return out
end

-- Member `m`'s stand at the `i`-th of `worms`, those before it fallen: {fire = the damage a second the worms
-- that reach her there do to her circling, walk = the seconds of her way in and out, or over from the one
-- before where that is less, run = the damage of that way, leaves = the health she goes out with, held =
-- whether another worm than the `i`-th reaches her there}.
local function stand_of(m, worms, i)
  local off, worm, before = m.nums.range - u.ARRIVE, worms[i], worms[i - 1]
  local rows, fire, run = {}, 0, 0
  for k = i, #worms do
    if k == i or u.distance(worms[k].rec, worm.rec) <= worms[k].reach + off then
      local row = m.nums.by_name[worms[k].rec.name] or {}
      rows[#rows + 1], fire, run = row, fire + toll.at_stand(row), run + toll.on_the_run(row)
    end
  end
  local tiles = 2 * (threat.structure_reach(worm.rec.name, m.e) - off)
  tiles = math.max(0, before and math.min(tiles, u.distance(before.rec, worm.rec)) or tiles)
  local walk = tiles / (threat.run_speed(m.e) * 60)
  return { fire = fire, walk = walk, run = run * walk, leaves = toll.leaves_at(m.e, rows), held = #rows > 1 }
end

-- The fight in one go of member `m` with `worms` at her `stands`: whether she never falls below the health
-- she leaves with -- with a worm fallen and no other's reach on her there she heals before the next --, the
-- most damage she takes without a heal, and all of it.
local function one_go(m, worms, stands)
  local run, most, total, wins = 0, 0, 0, true
  for i, stand in ipairs(stands) do
    local damage = stand.run + stand.fire * worms[i].kill
    run, total = run + damage, total + damage
    wins, most = wins and healed(m.e) - run > stand.leaves, math.max(most, run)
    run = stand.held and run or 0
  end
  return wins, most, total
end

-- The seconds a go of the group at a stand of theirs lasts (`stands`: each member's): until the first of them
-- is at her reserve; nil where one's way out may cost more than that.
local function go_seconds(group, stands)
  local least = math.huge
  for i, m in ipairs(group) do
    local reserve, stand = threat.RESERVE_SHARE * m.e.max_health, stands[i]
    if stand.leaves > reserve then
      return nil
    end
    least = math.min(least, (healed(m.e) - reserve - stand.run) / stand.fire)
  end
  return least > 0 and least or nil
end

-- How the group kills `worms` in goes (module header) from its members' `stands` (one's a list): {seconds,
-- regrown = the seconds of its guns for what each worm regrows between them}, or nil: it does not.
local function in_goes(group, worms, stands)
  local seconds, between, e = 0, {}, group[1].e
  local heal = heal_seconds(group, healed(e) - threat.RESERVE_SHARE * e.max_health)
  for i, worm in ipairs(worms) do
    local here = {}
    for k = 1, #group do
      here[k] = stands[k][i]
    end
    local go = go_seconds(group, here)
    if not go then
      return nil
    end
    go = math.min(go, worm.kill)
    local round = go + here[1].walk + heal
    local again = regrown(worm.rec.name) * round / worm.hp
    local taken = go / worm.kill - again
    local goes = taken > 0 and math.ceil((1 - again) / taken - 1e-9) or math.huge
    if goes > GOES_MOST then
      return nil
    end
    seconds, between[i] = seconds + goes * round, (goes - 1) * again * worm.kill * ON_WORM
  end
  return { seconds = seconds, regrown = between }
end

-- How the group's guns kill `worms` with its members' `stands`: {seconds = its heals among them, regrown =
-- in_goes', nil: in one go}; or nil, the first member it takes below her reserve and the damage it does her.
local function circled(group, worms, stands)
  local lost, damage, worst, seconds = nil, 0, 0, 0
  for i, m in ipairs(group) do
    local wins, most, total = one_go(m, worms, stands[i])
    if not wins and not lost then
      lost, damage = m, most
    end
    worst = math.max(worst, total)
  end
  if lost then
    return in_goes(group, worms, stands), lost, damage
  end
  for _, worm in ipairs(worms) do
    seconds = seconds + worm.kill
  end
  return { seconds = seconds + heal_seconds(group, worst) }
end

-- The circling technique's plan (module header), or nil and the cause it covers the worms not.
local function circle_plan(group, parts, live_hp, crowd, strength)
  local worms, unhurt = kills_of(group, parts, live_hp)
  if not worms then
    return nil, "circle: " .. unhurt
  end
  local stands, near = {}, math.huge
  for i, m in ipairs(group) do
    stands[i], near = {}, math.min(near, m.nums.range - u.ARRIVE - threat.look_run(m.e))
    for k = 1, #worms do
      stands[i][k] = stand_of(m, worms, k)
    end
  end
  local fight, lost, damage = circled(group, worms, stands)
  if not fight then
    local text = "circle: %d worm(s), the hardest a %s, take #%d below the reserve (%.0f damage) (armour)"
    return nil, string.format(text, #worms, worms[1].rec.name, lost.cid, damage)
  end
  local unmeasured = measured.unmeasured("circle", group, parts, crowd)
  if unmeasured then
    return nil, unmeasured
  end
  local plan, between = {}, fight.regrown or {}
  for i, worm in ipairs(worms) do
    local fire = 0
    for _, m in ipairs(group) do
      fire = math.max(fire, toll.at_stand(m.nums.by_name[worm.rec.name] or {}))
    end
    plan[i] = { unit = worm.rec.unit, fire = fire, near = near, regrown = between[i] }
  end
  return { kind = "circle", worms = plan, seconds = fight.seconds * strength }
end

-- A throw of `grenade` at `worm`, one of `worms`, by the member of `group` it takes the most of (worm_toll's
-- throw) and that damage, her way out too; nil when one, healed, does not keep the health she goes out with.
local function throw_toll(group, worm, worms, grenade)
  local worst, most = nil, -1
  for _, m in ipairs(group) do
    local throw = toll.throw(m.e, m.nums, worm, worms, grenade)
    local damage = throw.fire * (throw.inside + throw.out)
    if healed(m.e) <= throw.needs then
      return nil
    elseif damage > most then
      worst, most = throw, damage
    end
  end
  return worst, most
end

-- The worm `rec` of `hp` as a round of the group's grenades, one of each member, finds it among `crowd`
-- units (`worms`: all of the nest): {rec, hp, left = the health it still has, hit = the damage of a round to
-- it, healing = what it regrows a second, seconds = from one round at it to the next}, or nil and why no
-- round is thrown at it.
local function target_of(group, worms, rec, hp, grenade, crowd)
  local hit = #group * tools.per_hit(grenade.damage, prototypes.entity[rec.name])
  if hit <= 0 then
    return nil, "grenade: a grenade does not hurt " .. rec.name
  end
  local throw, damage = throw_toll(group, rec, worms, grenade)
  if not throw then
    return nil, "grenade: a throw at " .. rec.name .. " takes a member below the reserve (armour)"
  end
  local seconds, healing = throw.inside + throw.out + heal_seconds(group, damage), regrown(rec.name)
  seconds = crowd > 0 and math.max(seconds, ROUND_AMONG_UNITS) or seconds
  if hit <= healing * seconds then
    return nil, "grenade: " .. rec.name .. " heals faster than the group's grenades hurt it"
  end
  return { rec = rec, hp = hp, left = hp, hit = hit, healing = healing, seconds = seconds }
end

-- Which of `targets` a grenade thrown at `target` hurts, each as much: those still standing within `radius`
-- tiles of it, itself among them ({[target] = true}; the game counts from a worm's edge, so never fewer), and
-- how many.
local function in_blast(targets, target, radius)
  local hurt, count = {}, 0
  for _, other in ipairs(targets) do
    if other.left > 0 and u.distance(other.rec, target.rec) <= radius then
      hurt[other], count = true, count + 1
    end
  end
  return hurt, count
end

-- The standing one of `targets` whose blast hurts the fewest, and those it hurts; nil: none stands. (The
-- fight goes at the worm nearest its home, which the judge does not know: the dear order is reckoned.)
local function loneliest(targets, radius)
  local first, hurt, fewest = nil, nil, math.huge
  for _, target in ipairs(targets) do
    if target.left > 0 then
      local others, count = in_blast(targets, target, radius)
      if count < fewest then
        first, hurt, fewest = target, others, count
      end
    end
  end
  return first, hurt
end

-- The rounds thrown at `target` until it falls; what they take off all they `hurt`, and what each of
-- `targets` regrows meanwhile and in the heal after them, booked.
local function thrown_at(targets, target, hurt)
  local between = target.healing * target.seconds
  local rounds = math.max(1, math.ceil((target.left - between) / (target.hit - between) - 1e-9))
  for _, other in ipairs(targets) do
    local healed_back = other.healing * target.seconds
    local left = other.left + (rounds - 1) * healed_back - (hurt[other] and rounds * other.hit or 0)
    other.left = other.left > 0 and left > 0 and math.min(other.hp, left + healed_back) or 0
  end
  return rounds
end

-- The worms the grenades are thrown at and how many (module header), or nil and why.
local function grenade_plan(group, parts, live_hp, grenade, crowd, strength)
  local unmeasured = measured.unmeasured("grenade", group, parts, crowd)
  if unmeasured then
    return nil, unmeasured
  end
  local worms, targets = {}, {}
  for _, rec in ipairs(parts) do
    worms[#worms + 1] = rec.type == "turret" and rec or nil
  end
  for i, rec in ipairs(worms) do
    local target, why = target_of(group, worms, rec, live_hp(rec) * strength, grenade, crowd)
    if not target then
      return nil, why
    end
    targets[i] = target
  end
  local plan, total, seconds = {}, 0, 0
  local target, hurt = loneliest(targets, grenade.radius)
  while target do
    local rounds = thrown_at(targets, target, hurt)
    plan[#plan + 1] = { unit = target.rec.unit }
    total, seconds = total + rounds * #group, seconds + rounds * target.seconds
    target, hurt = loneliest(targets, grenade.radius)
  end
  return { kind = "grenade", worms = plan, grenades = total, seconds = seconds }
end

-- Why a member lacks her share of `kit` times the grenades (every member throws: each holds her share, noted
-- as what the fight asks of her: arms_asks) and the records of all who do (step_cause.need, also), or nil.
local function grenades_short(group, plan, kit)
  local share = math.ceil(kit * plan.grenades / #group)
  local why, need
  for _, m in ipairs(group) do
    local have = tools.held(m.e, tools.GRENADE)
    Asks.want(m, tools.GRENADE, share, have)
    if have < share then
      why = why or string.format("grenade: #%d needs %d grenades, holds %d", m.cid, share, have)
      need = step_cause.also(need, step_cause.need("grenade", m.cid, tools.GRENADE, share, have))
    end
  end
  return why, need
end

-- The grenade technique's plan, ready (its grenades held, or thrown on trial) or nil and why; nil and nil
-- when the game has no grenade; the third value the cause it covers the worms not, the fourth what a member
-- lacks for it (step_cause.need).
local function grenade_technique(group, parts, live_hp, crowd, strength, kit)
  local grenade = tools.grenade(group[1].e.force)
  if not grenade then
    return nil, nil
  end
  local plan, cause = grenade_plan(group, parts, live_hp, grenade, crowd, strength)
  if plan and not tools.usable(group, tools.GRENADE) then
    plan, cause = nil, "grenade: not researched"
  end
  if not plan then
    return nil, nil, cause
  end
  local why, need = grenades_short(group, plan, kit)
  if not why or measured.forced() then
    return plan
  end
  return nil, why, nil, need
end

function M.judge(group, parts, live_hp, crowd, strength, kit)
  local forced = measured.forced()
  local plan, why, circle_cause, grenade_cause, need
  if forced ~= "grenade" then
    plan, circle_cause = circle_plan(group, parts, live_hp, crowd, strength)
  end
  if not plan and forced ~= "circle" then
    plan, why, grenade_cause, need = grenade_technique(group, parts, live_hp, crowd, strength, kit)
  end
  if plan or why then
    return plan, why, need
  end
  local causes = { circle_cause }
  causes[#causes + 1] = grenade_cause
  return nil, string.format("worm: %s; no technique covers it (%s)", WORM_RULE, table.concat(causes, "; "))
end

return M

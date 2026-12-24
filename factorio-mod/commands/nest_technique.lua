-- Whether a worm technique covers the worms of a nest (factorio-ai docs/combat.md 3.5; P28, his
-- answer to question 5 and his words on the clearing: a worm is never fought with static turrets;
-- it hits only a target that keeps one direction, so she fights it on the move -- circling it with
-- her gun -- or by grenades thrown from the edge of its range and a timely retreat) -- every number
-- from the prototypes (commands/combat_tools.lua, commands/combat_numbers.lua).
--
-- Why: a worm outranges her gun, so a gun fight standing in its range is refused; a technique turns
-- that refusal into a fight on the move or its needs (grenades), which the clearing's kit then gets.
-- What: judge(group, parts, live_hp, worm_why, strength) -> technique, or nil and why (`strength`: what its
-- worms proved in a lost fight, nest_strength.of_worms: the gun's seconds and the grenades times that):
-- - circling first (it needs nothing but her rounds): per worm the seconds the group's guns take
--   to kill it (nest_units_judge.seconds_to_kill, every member at the same worm) and her walk in
--   from its keep-off to her stand (her gun's range less her walk's arrival) and out; the worms
--   in their kill order of nest_worm_arc.order -- the outermost first, on its arc at her stand
--   out of every other standing worm's reach, the next once it is dead ("circle: no arc of ..."
--   when at some point none has an arc her zigzag needs: no neighbour's spit or body on it); the
--   worm's spit hits her only by its share against her turns (combat_dodge.hit_share), and that
--   damage over the fight takes no member below
--   RESERVE_SHARE ("circle: ... (armour)" else); the technique's seconds count her healing of that
--   damage too;
-- - else grenades (her force's recipe unlocked, or a member holds some): per worm the grenades its
--   live health takes (one grenade's area damage against its resistances); one throw's exposure --
--   her walk in from the worm's range to the grenade's range less her walk's arrival and out
--   again, and the throw's cooldown -- under the fire of every worm whose range covers that stand
--   must take her no lower than RESERVE_SHARE (she heals out of reach between throws); short of
--   them: "grenade: #cid needs ..." -- every member throws, each holds her share -- and it is
--   noted for each short member (arms_keep.for_items);
-- - neither: "worm: <worm_why>; no technique covers it (<causes>)" (the controller wishes the
--   grenade's research, then her armour and rounds);
-- - the technique: {kind = "circle" | "grenade", worms = {{unit, count, fire, near}} (circling: the damage
--   a second it does to the member it hits most, no nearer than `near` tiles), grenades, acts (its
--   throws; circling has none), seconds (the clearing's bound counts them)}.
local u = require("commands.init")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local Asks = require("commands.arms_asks")
local dodge = require("commands.combat_dodge")
local units = require("commands.nest_units_judge")
local arcs = require("commands.nest_worm_arc")
local step_cause = require("commands.step_cause")

local M = {}

-- The damage a second the worms of `parts` covering a point `off` tiles from `worm` do, by `dps`.
local function fire_at(parts, worm, off, dps)
  local fire = 0
  for _, other in ipairs(parts) do
    if other.type == "turret" and u.distance(worm, other) <= numbers.reach(other.name) + off then
      fire = fire + dps(other)
    end
  end
  return fire
end

-- Whether every member survives `seconds` in the fire of the worms covering a stand `off` tiles
-- from `worm`.
local function survives(group, parts, worm, off, seconds)
  for _, m in ipairs(group) do
    local fire = fire_at(parts, worm, off, function(other)
      return (m.nums.by_name[other.name] or {}).dps or 0
    end)
    if seconds * fire >= m.e.max_health * (1 - threat.RESERVE_SHARE) then
      return false
    end
  end
  return true
end

-- Seconds of her walk in and out over `tiles` of a worm's range.
local function walk_seconds(group, tiles)
  local speed = threat.run_speed(group[1].e) * 60
  return 2 * math.max(0, tiles) / speed
end

-- The seconds her healing of `damage` takes (her prototype's healing, after its time in combat).
local function heal_seconds(group, damage)
  local proto = prototypes.entity[group[1].e.name]
  local per_second = (proto.healing_per_tick or 0) * 60
  if damage <= 0 or per_second <= 0 then
    return 0
  end
  return damage / per_second + (proto.ticks_to_stay_in_combat or 0) / 60
end

-- The seconds one act at a stand `off` tiles from `worm` takes the group: her exposure there
-- (`exposed`) and her healing of the most fire a member takes in it before her next act.
local function act_seconds(group, parts, worm, off, exposed)
  local damage = 0
  for _, m in ipairs(group) do
    local fire = fire_at(parts, worm, off, function(other)
      return (m.nums.by_name[other.name] or {}).dps or 0
    end)
    damage = math.max(damage, fire * exposed)
  end
  return exposed + heal_seconds(group, damage)
end

-- The worms of `parts` in their kill order for the group (nest_worm_arc.order at the nearest
-- stand of any member: her arc there is the shortest), or nil and why no arc serves.
local function arc_order(group, parts)
  local worms, closest = {}, group[1]
  for _, rec in ipairs(parts) do
    worms[#worms + 1] = rec.type == "turret" and rec or nil
  end
  for _, m in ipairs(group) do
    closest = m.nums.range < closest.nums.range and m or closest
  end
  local radii = arcs.radii(closest.nums.range)
  local order, short = arcs.order(closest.e, worms, radii)
  if order then
    return order
  end
  local text = "circle: no arc of %.1f tiles %.0f-%.0f tiles round any of %d worms out of the other "
    .. "worms' reach (longest %.1f, round %s at (%.0f,%.0f))"
  local worm = short.worm
  return nil, string.format(text, arcs.needed(closest.e), radii[1], radii[#radii], short.left,
    short.length, worm.name, worm.x, worm.y)
end

-- The damage a second `worm` does to member `m` circling it `off` tiles round: its damage a
-- second by the share of its spits that land on her (combat_dodge.hit_share; every spit when
-- its spit is not known).
local function circle_fire(m, worm, off)
  local row = m.nums.by_name[worm.name] or {}
  local stream = tools.worm_stream(worm.name)
  local interval = (row.per_second or 0) > 0 and 60 / row.per_second or math.huge
  local share = stream and dodge.hit_share(m.e, stream, off, interval) or 1
  return (row.dps or 0) * share
end

-- The circling technique's plan (module header), or nil and the cause it covers the worms not.
local function circle_plan(group, parts, live_hp, strength)
  local order, refused = arc_order(group, parts)
  if not order then
    return nil, refused
  end
  local plan, seconds = {}, 0
  for _, worm in ipairs(order) do
    local kill, why = units.seconds_to_kill(group, worm.name, live_hp(worm))
    if not kill then
      return nil, "circle: " .. why
    end
    local worst, hits, near = 0, 0, math.huge
    for _, m in ipairs(group) do
      local off = m.nums.range - u.ARRIVE
      local exposed = kill + walk_seconds({ m }, threat.structure_reach(worm.name, m.e) - off)
      local fire = circle_fire(m, worm, off)
      local damage = fire * exposed
      if damage >= m.e.max_health * (1 - threat.RESERVE_SHARE) then
        local text = "circle: circling %s takes #%d below the reserve (%.0f damage in %.1f s) (armour)"
        return nil, string.format(text, worm.name, m.cid, damage, exposed)
      end
      worst, hits = math.max(worst, damage), math.max(hits, fire)
      near = math.min(near, off - threat.look_run(m.e))
    end
    plan[#plan + 1] = { unit = worm.unit, fire = hits, near = near }
    seconds = seconds + kill * strength + heal_seconds(group, worst)
  end
  return { kind = "circle", worms = plan, acts = 0, seconds = seconds }
end

-- The grenades each worm takes, or nil and why when a grenade hurts it not or a throw is not
-- survived.
local function grenade_plan(group, parts, live_hp, grenade, strength)
  local plan, total, seconds = {}, 0, 0
  local stand = grenade.range - u.ARRIVE
  for _, worm in ipairs(parts) do
    if worm.type == "turret" then
      local hit = tools.per_hit(grenade.damage, prototypes.entity[worm.name])
      local exposed = walk_seconds(group, numbers.reach(worm.name) - stand) + grenade.cooldown / 60
      if hit <= 0 then
        return nil, "grenade: a grenade does not hurt " .. worm.name
      end
      if not survives(group, parts, worm, stand, exposed) then
        return nil, "grenade: a throw at " .. worm.name .. " takes a member below the reserve (armour)"
      end
      local count = math.ceil(live_hp(worm) * strength / hit - 1e-9)
      plan[#plan + 1] = { unit = worm.unit, count = count }
      total = total + count
      seconds = seconds + count * act_seconds(group, parts, worm, stand, exposed)
    end
  end
  return { kind = "grenade", worms = plan, grenades = total, acts = total, seconds = seconds }
end

-- Why a member lacks her share of the grenades (every member throws: each holds her share, noted as
-- what the fight asks of her: arms_asks) and the records of all who do (step_cause.need, also), or nil.
local function grenades_short(group, plan)
  local share = math.ceil(plan.grenades / #group)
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

-- The grenade technique's plan, ready (its grenades held) or nil and why; nil and nil when no
-- grenade is usable; the third value the cause it covers the worms not, the fourth what a member
-- lacks for it (step_cause.need).
local function grenade_technique(group, parts, live_hp, strength)
  local grenade = tools.usable(group, tools.GRENADE) and tools.grenade(group[1].e.force)
  if not grenade then
    return nil, nil
  end
  local plan, cause = grenade_plan(group, parts, live_hp, grenade, strength)
  if not plan then
    return nil, nil, cause
  end
  local why, need = grenades_short(group, plan)
  return not why and plan or nil, why, nil, need
end

function M.judge(group, parts, live_hp, worm_why, strength)
  local plan, circle_cause = circle_plan(group, parts, live_hp, strength)
  if plan then
    return plan
  end
  local why, grenade_cause, need
  plan, why, grenade_cause, need = grenade_technique(group, parts, live_hp, strength)
  if plan or why then
    return plan, why, need
  end
  local causes = { circle_cause }
  causes[#causes + 1] = grenade_cause
  return nil, string.format("worm: %s; no technique covers it (%s)", worm_why, table.concat(causes, "; "))
end

return M

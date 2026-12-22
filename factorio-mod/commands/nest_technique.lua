-- Whether a worm technique covers the worms of a nest (factorio-ai docs/combat.md 3.5; P28, his
-- answer to question 5 and his words on the clearing: a worm is never fought with static turrets;
-- it hits only a target that keeps one direction, so she fights it on the move -- circling it with
-- her gun -- or by grenades thrown from the edge of its range and a timely retreat) -- every number
-- from the prototypes (commands/combat_tools.lua, commands/combat_numbers.lua).
--
-- Why: a worm outranges her gun, so a gun fight standing in its range is refused; a technique turns
-- that refusal into a fight on the move or its needs (grenades), which her keeps then get.
-- What: judge(group, parts, live_hp, worm_why) -> technique, or nil and why:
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
--   them: "grenade: #cid needs ..." -- every member throws, each holds her share -- and each short
--   member's keep (arms_keep.for_items) raised to her share;
-- - neither: "worm: <worm_why>; no technique covers it (<causes>)" (the controller wishes the
--   grenade's research, then her armour and rounds);
-- - the technique: {kind = "circle" | "grenade", worms = {{unit, count}}, grenades, acts (its
--   throws; circling has none), seconds (the clearing's bound counts them)}.
local u = require("commands.init")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local ArmsKeep = require("commands.arms_keep")
local dodge = require("commands.combat_dodge")
local units = require("commands.nest_units_judge")
local arcs = require("commands.nest_worm_arc")

local M = {}

-- The count of `item` the group holds in its main inventories.
local function held(group, item)
  local n = 0
  for _, m in ipairs(group) do
    local main = m.e.get_main_inventory()
    n = n + (main and main.get_item_count(item) or 0)
  end
  return n
end

-- Whether the group may use `item`: its recipe unlocked, or a member holds one.
local function usable(group, item)
  return tools.enabled(group[1].e.force, item) or held(group, item) > 0
end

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
local function circle_plan(group, parts, live_hp)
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
    local worst = 0
    for _, m in ipairs(group) do
      local off = m.nums.range - u.ARRIVE
      local exposed = kill + walk_seconds({ m }, threat.structure_reach(worm.name, m.e) - off)
      local damage = circle_fire(m, worm, off) * exposed
      if damage >= m.e.max_health * (1 - threat.RESERVE_SHARE) then
        local text = "circle: circling %s takes #%d below the reserve (%.0f damage in %.1f s) (armour)"
        return nil, string.format(text, worm.name, m.cid, damage, exposed)
      end
      worst = math.max(worst, damage)
    end
    plan[#plan + 1] = { unit = worm.unit }
    seconds = seconds + kill + heal_seconds(group, worst)
  end
  return { kind = "circle", worms = plan, acts = 0, seconds = seconds }
end

-- The grenades each worm takes, or nil and why when a grenade hurts it not or a throw is not
-- survived.
local function grenade_plan(group, parts, live_hp, grenade)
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
      local count = math.ceil(live_hp(worm) / hit - 1e-9)
      plan[#plan + 1] = { unit = worm.unit, count = count }
      total = total + count
      seconds = seconds + count * act_seconds(group, parts, worm, stand, exposed)
    end
  end
  return { kind = "grenade", worms = plan, grenades = total, acts = total, seconds = seconds }
end

-- Why a member lacks her share of the grenades (every member throws: each holds her share, her
-- keep raised to it), or nil.
local function grenades_short(group, plan)
  local share = math.ceil(plan.grenades / #group)
  local why
  for _, m in ipairs(group) do
    local main = m.e.get_main_inventory()
    local have = main and main.get_item_count(tools.GRENADE) or 0
    if have < share then
      ArmsKeep.for_items(m.c, { [tools.GRENADE] = share })
      why = why or string.format("grenade: #%d needs %d grenades, holds %d", m.cid, share, have)
    end
  end
  return why
end

-- The grenade technique's plan, ready (its grenades held) or nil and why; nil and nil when no
-- grenade is usable; the third value the cause it covers the worms not.
local function grenade_technique(group, parts, live_hp)
  local grenade = usable(group, tools.GRENADE) and tools.grenade(group[1].e.force)
  if not grenade then
    return nil, nil, nil, false
  end
  local plan, cause = grenade_plan(group, parts, live_hp, grenade)
  if not plan then
    return nil, nil, cause, true
  end
  local why = grenades_short(group, plan)
  return not why and plan or nil, why, nil, true
end

function M.judge(group, parts, live_hp, worm_why)
  local plan, circle_cause = circle_plan(group, parts, live_hp)
  if plan then
    return plan
  end
  local why, grenade_cause
  plan, why, grenade_cause = grenade_technique(group, parts, live_hp)
  if plan or why then
    return plan, why
  end
  local causes = { circle_cause }
  causes[#causes + 1] = grenade_cause
  return nil, string.format("worm: %s; no technique covers it (%s)", worm_why, table.concat(causes, "; "))
end

return M

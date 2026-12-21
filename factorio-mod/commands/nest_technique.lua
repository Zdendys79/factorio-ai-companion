-- Whether a worm technique covers the worms of a nest the group's guns cannot clear (factorio-ai
-- docs/combat.md 3.5; P28, his answer to question 5: turret creep; grenades thrown from the edge
-- of a worm's range, then out of it at once; circling, never a constant direction) -- every
-- number from the prototypes (commands/combat_tools.lua, commands/combat_numbers.lua).
--
-- Why: a worm outranges her gun, so the guns alone refuse every nest with one; a technique turns
-- that refusal into its needs (grenades, or turrets and their magazines), which her keeps then get.
-- What: judge(group, parts, live_hp) -> technique, or nil and why:
-- - grenades (her force's recipe unlocked, or a member holds some): per worm the grenades its live
--   health takes (one grenade's area damage against its resistances); one throw's exposure -- her
--   walk in from the worm's range to the grenade's range less her walk's arrival and out again,
--   and the throw's cooldown -- under the fire of every worm whose range covers that stand must
--   take her no lower than RESERVE_SHARE (she heals out of reach between throws);
-- - turret creep (the gun turret's recipe unlocked, or a member holds one): turrets set at their
--   range less her walk's arrival off the worm, as many as kill it before the worms covering
--   that spot destroy one (each turret's own health), each filled with its share of the rounds
--   the worm takes, on spots where a turret stands now or after she fells its trees and rocks
--   (commands/nest_turret_spots.lua; none nearer than a turret's side to another worm's: every
--   worm's turrets counted, they stand until it is dead); she places them from her reach off the
--   worm's range when it allows, else her walk in counts as a throw's; they are picked up once
--   the worm is dead; too few spots: "turret: no place for ...";
-- - grenades first (no structure to place), else turrets; the technique is {kind, per worm
--   {unit, count}, grenades | turrets, magazines, ammo and holder; acts: its throws or placings;
--   seconds: each act's exposure and the healing of its fire, a turret creep's turrets' time to
--   kill too -- the clearing's bound counts them}; short of its items: why
--   ("grenade: #cid needs ..." -- every member throws, each holds her share -- | "turret: ...") and
--   each short member's keep (arms_keep.for_items) raised to her share -- the turrets' magazines
--   are the holder's ammo (nest_safety's ammo rule);
--   neither unlocked nor held: "worm: ..." (the controller wishes the research);
-- - beside(group, parts): the turret creep's turrets standing armed at the nest now, as guns of
--   its defenders' fight (nest_safety's units rule).
local u = require("commands.init")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local ArmsKeep = require("commands.arms_keep")
local spots = require("commands.nest_turret_spots")
local turrets_left = require("commands.nest_turret_left")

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

-- The seconds one act at a stand `off` tiles from `worm` takes the group: her exposure there
-- (`exposed`) and her healing of the most fire a member takes in it (her prototype's healing, after
-- its time in combat) before her next act.
local function act_seconds(group, parts, worm, off, exposed)
  local damage = 0
  for _, m in ipairs(group) do
    local fire = fire_at(parts, worm, off, function(other)
      return (m.nums.by_name[other.name] or {}).dps or 0
    end)
    damage = math.max(damage, fire * exposed)
  end
  local proto = prototypes.entity[group[1].e.name]
  local per_second = (proto.healing_per_tick or 0) * 60
  if damage <= 0 or per_second <= 0 then
    return exposed
  end
  return exposed + damage / per_second + (proto.ticks_to_stay_in_combat or 0) / 60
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

-- The worms' damage a second against the gun turret (its resistances).
local function on_turret(turret)
  local shot = { round = {}, rate = 1, magazine = 1 }
  return function(other)
    return numbers.kind(prototypes.entity[other.name], shot, turret.resistances).dps or 0
  end
end

-- The spots of `count` turrets round `worm` (nest_turret_spots.pick), none nearer than a turret's
-- side to a spot already taken for another worm (`taken`); nil when fewer stand.
local function spots_of(group, worm, off, count, taken)
  local e = group[1].e
  return spots.pick(e.surface, e.force, worm, e.force.get_spawn_position(e.surface), off, count, taken)
end

-- The turrets, magazines and spots each worm takes; nil and why when too few spots stand; nil, nil
-- and the cause when its rounds hurt it not or her walk in to place them is not survived.
local function turret_plan(group, parts, live_hp, turret)
  local plan, turrets, magazines, taken, seconds = {}, 0, 0, {}, 0
  local off = turret.range - u.ARRIVE
  for _, worm in ipairs(parts) do
    if worm.type == "turret" then
      local proto = prototypes.entity[worm.name]
      local per_round = tools.per_hit(turret.round, proto)
      local reach = group[1].e.reach_distance or 10
      local inside = threat.structure_reach(worm.name, group[1].e) - off - reach
      local walk = walk_seconds(group, inside)
      if per_round <= 0 then
        return nil, nil, "turret: its rounds do not hurt " .. worm.name .. " (ammo)"
      end
      if not survives(group, parts, worm, off + reach, walk) then
        local text = "turret: placing them at %s takes a member below the reserve (armour)"
        return nil, nil, string.format(text, worm.name)
      end
      local hp = live_hp(worm)
      local fire = fire_at(parts, worm, off, on_turret(turret))
      local count = math.floor(fire * hp / (turret.rate * per_round * turret.health)) + 1
      local rounds = math.ceil(hp / per_round - 1e-9)
      local each = math.ceil(rounds / count / turret.magazine)
      local at = spots_of(group, worm, off, count, taken)
      if not at then
        return nil,
          string.format(
            "turret: no place for %d gun turrets round %s at (%.0f,%.0f)",
            count,
            worm.name,
            worm.x,
            worm.y
          )
      end
      for _, spot in ipairs(at) do
        taken[#taken + 1] = spot
      end
      plan[#plan + 1] = { unit = worm.unit, count = count, magazines = each, spots = at }
      turrets, magazines = turrets + count, magazines + count * each
      local placing = count * act_seconds(group, parts, worm, off + reach, walk)
      seconds = seconds + placing + rounds / (count * turret.rate)
    end
  end
  local technique = { kind = "turret", worms = plan, turrets = turrets, magazines = magazines }
  technique.acts, technique.seconds = turrets, seconds
  return technique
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

-- The member who places the turrets: the one holding the most, the first by cid on a tie.
local function holder_of(group)
  local best, most = group[1], -1
  for _, m in ipairs(group) do
    local main = m.e.get_main_inventory()
    local n = main and main.get_item_count(tools.TURRET) or 0
    if n > most then
      best, most = m, n
    end
  end
  return best
end

-- Why the holder lacks the turrets (her keep raised), or nil -- their magazines are her ammo's
-- (nest_safety's ammo rule counts them on her).
local function turrets_short(holder, plan)
  local main = holder.e.get_main_inventory()
  local turrets = main and main.get_item_count(tools.TURRET) or 0
  if turrets >= plan.turrets then
    return nil
  end
  ArmsKeep.for_items(holder.c, { [tools.TURRET] = plan.turrets })
  return string.format("turret: #%d needs %d gun turrets, holds %d", holder.cid, plan.turrets, turrets)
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

-- The turret creep's plan, as grenade_technique.
local function turret_technique(group, parts, live_hp)
  local ammo = group[1].kit.ammo
  local turret = usable(group, tools.TURRET) and tools.turret(group[1].e.force, ammo)
  if not turret then
    return nil, nil, nil, false
  end
  local plan, spot_why, cause = turret_plan(group, parts, live_hp, turret)
  if not plan then
    return nil, spot_why, cause, true
  end
  local holder = holder_of(group)
  plan.ammo, plan.holder = ammo, holder.cid
  local why = turrets_short(holder, plan)
  return not why and plan or nil, why, nil, true
end

-- The turret creep's turrets standing at the nest `parts` and armed now (an earlier order's, left
-- for this one: nest_turret_left.armed) as guns of the defenders' fight -- the turrets an order
-- places stand only for its worm step, so only these fight the defenders for certain:
-- {count, turret, on_turret, rounds} (on_turret: a unit kind's damage a second to one of them;
-- rounds: what they hold), or nil with none.
function M.beside(group, parts)
  local worms = {}
  for _, rec in ipairs(parts) do
    worms[rec.unit] = rec.type == "turret" or nil
  end
  local ammo = group[1].kit.ammo
  local armed = turrets_left.armed(worms, ammo)
  local turret = #armed > 0 and tools.turret(group[1].e.force, ammo)
  if not turret then
    return nil
  end
  local rounds = 0
  for _, one in ipairs(armed) do
    rounds = rounds + one.get_item_count(ammo) * turret.magazine
  end
  return { count = #armed, turret = turret, on_turret = on_turret(turret), rounds = rounds }
end

function M.judge(group, parts, live_hp, gun_why)
  local plan, why, grenade_cause, grenade = grenade_technique(group, parts, live_hp)
  if plan or why then
    return plan, why
  end
  local turret_cause, turret
  plan, why, turret_cause, turret = turret_technique(group, parts, live_hp)
  if plan or why then
    return plan, why
  end
  if not (grenade or turret) then
    return nil, string.format("worm: %s; no technique researched (gun turret, grenade)", gun_why)
  end
  local causes = {}
  causes[#causes + 1] = grenade_cause
  causes[#causes + 1] = turret_cause
  return nil, string.format("worm: %s; no technique covers it (%s)", gun_why, table.concat(causes, "; "))
end

return M

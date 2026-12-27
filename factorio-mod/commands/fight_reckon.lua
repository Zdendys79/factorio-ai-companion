-- What the companions' judges reckon of a fight with the units seen at one place, for a read-only console
-- command (factorio-ai docs/combat.md 7: the combat arena sets it beside what the fight then took).
--
-- Why: the judges say only whether a fight is taken; how far their reckoning is from the fight itself is
-- known only when the numbers they judged by are read before it.
-- What: remote interface fac_fights; it reads what a companion sees or the judge of the order read (P28), and
-- changes nothing:
-- - reckon(x, y) -> {members, guns, pack} for the units seen there, or {why} when none can be reckoned:
--   - members: a row each companion: {cid, gun, armour, rounds (held), health, spare (above her reserve),
--     alone (the combat loop's judge: she kills them all by herself, combat_engage_rule.killable), together
--     (with the companions who reach her in time, combat_allies.wins)};
--   - guns: the loop's reckoning at the guns of all of them: {units, rounds, seconds, damage (to all
--     together), immune (a unit none of their ammo hurts)};
--   - pack: a camp's reckoning (nest_units_judge.pack_on_group: every unit as the dearest kind there), beside
--     the loaded gun turrets that reach the first companion: {turrets, seconds, damage}, or {turrets, why};
-- - nest(x, y) -> what the judge of the order for the nest there reckoned, asked once the order is answered:
--   {ordered, units (the fight meets), turrets (of the backline), damage (of the units), seconds (the
--   whole fight's, the worm technique's too once ordered), rounds (the guns' and the turrets'), why (no
--   damage or no seconds could be reckoned), technique (its kind once ordered)}, or {why};
-- - phase() -> the open order's phase, or nil.
local allies = require("commands.combat_allies")
local backline_rule = require("commands.nest_backline")
local crowds = require("commands.nest_crowd")
local gathering = require("commands.nest_gather")
local guard_need = require("commands.guard_need")
local nest_book = require("commands.nest_book")
local rule = require("commands.combat_engage_rule")
local safety = require("commands.nest_safety")
local seen_map = require("commands.seen_map")
local strengths = require("commands.nest_strength")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local units = require("commands.nest_units_judge")

local M = {}

-- The row of the armed member `m` against `group`, as she reads it.
local function row_of(m, group)
  return {
    cid = m.cid,
    gun = m.kit.gun,
    armour = m.kit.armor or "none",
    rounds = m.kit.rounds,
    health = m.e.health,
    spare = units.spare_health(m.e),
    alone = (rule.killable(m.e, group, m.kit, m.nums)),
    together = allies.wins(m.cid, m.e, group, m.kit, m.nums) ~= nil,
  }
end

-- The loop's reckoning of `group` at `rate` rounds a second.
local function guns_on(group, rate)
  local seconds = group.rounds / rate
  return { units = #group.units, rounds = group.rounds, seconds = seconds,
    damage = units.group_damage(group, seconds), immune = group.immune == true }
end

-- The dearest of the kinds a fight meets (nest_units_judge.kinds_of), all `count` units taken as it, against
-- `group` and the turrets `beside` it.
local function pack_on(group, parts, evo, near, count, beside)
  local worst = { turrets = beside and beside.count or 0, damage = 0, seconds = 0 }
  for _, name in ipairs(units.kinds_of(parts, evo, near)) do
    local damage, seconds = units.pack_on_group(group, name, count, beside, units.in_parts(parts, near))
    if not damage then
      return { turrets = worst.turrets, why = seconds }
    end
    worst.damage = math.max(worst.damage, damage)
    worst.seconds = math.max(worst.seconds, seconds * count)
  end
  return worst
end

-- The units of `group` in sight against `members` and the turrets where they stand.
local function pack_in_sight(members, group)
  local first = members[1]
  local count, _, ammo = guard_need.loaded_at(first.e.surface, first.e.position)
  local beside = count > 0 and { count = count, turret = tools.turret(first.e.force, ammo) } or nil
  local list = {}
  for i, one in ipairs(group.units) do
    list[i] = one.entity
  end
  return pack_on(members, {}, 0, { names = units.counted(list) }, #list, beside)
end

function M.reckon(x, y)
  local members, rows, rate = safety.members(), {}, 0
  if #members == 0 then
    return { why = "no companion" }
  end
  local shared
  for i, m in ipairs(members) do
    if not m.kit then
      return { why = "unarmed: #" .. m.cid }
    end
    local seen = seen_map.seen_units(m.e.surface, { x = x, y = y }, threat.WATCH)
    local group = threat.group_from(m.e, seen, m.nums.by_name)
    if #group.units == 0 then
      return { why = string.format("no unit in sight at (%.0f,%.0f)", x, y) }
    end
    shared, rate = shared or group, rate + m.nums.rate
    rows[i] = row_of(m, group)
  end
  return { members = rows, guns = guns_on(shared, rate), pack = pack_in_sight(members, shared) }
end

-- The open order of a nest, or nil.
local function open_order()
  local _, order = next(storage.nest_clear or {})
  return order and not order.camp and order or nil
end

-- `count` gun turrets loaded with `ammo` as the judge sets them beside `group`; nil: none.
local function turrets_beside(group, count, ammo)
  local turret = count and tools.turret(group[1].e.force, ammo)
  return turret and { count = count, turret = turret, on_turret = units.on_turret(turret) } or nil
end

-- What the judge of the open `order` read: {parts, evo, near, beside, technique (nil: none), extra (its
-- seconds)}.
local function read_of(order, group)
  local backline = order.backline
  local near = { live = order.near.live, booked = order.near.booked, names = order.near.names }
  near.strength, near.whole = strengths.of_order(order, order.evo), not order.in_parts
  return { parts = order.parts, evo = order.evo, near = near, technique = order.technique,
    kind = (order.technique or {}).kind, extra = (order.technique or {}).seconds or 0,
    beside = backline and turrets_beside(group, backline.count, backline.ammo) }
end

-- The same of a refused order for the nest at (x, y), or nil: no nest there. (Beside the turrets its judge
-- sizes, held or not: nest_safety takes the guns alone only where they are not held.)
local function read_at(group, x, y)
  local e, ammo = group[1].e, group[1].kit.ammo
  local members = nest_book.members(e.surface.index, { x = x, y = y })
  if not members then
    return nil
  end
  local parts, evo = gathering.parts_of(e, members), game.forces.enemy.get_evolution_factor(e.surface)
  local area = gathering.nest_area(parts, x, y)
  local near = crowds.near(e.surface, area, parts)
  near.strength, near.whole = strengths.of(parts, evo), strengths.won(evo, e.surface, area)
  local turret = backline_rule.usable(group) and units.defenders(parts) > 0 and tools.turret(e.force, ammo)
  local count = turret and backline_rule.sized(group, parts, evo, turret, near) or nil
  return { parts = parts, evo = evo, near = near, extra = 0, beside = turrets_beside(group, count, ammo) }
end

function M.nest(x, y)
  local group, order = safety.members(), open_order()
  for _, m in ipairs(group) do
    if not m.kit then
      return { why = "unarmed: #" .. m.cid }
    end
  end
  local read = group[1] and (order and read_of(order, group) or read_at(group, x, y))
  if not read then
    return { why = group[1] and "no nest" or "no companion" }
  end
  local parts, evo, near, beside = read.parts, read.evo, read.near, read.beside
  near = beside and backline_rule.grown(parts, near) or near -- (as its judge sized the backline)
  local count = units.fought(parts, near)
  local pack = pack_on(group, parts, evo, near, count, beside)
  local seconds, unwon = safety.fight_seconds(group, parts, evo, near.strength, read.technique)
  local out = { ordered = order ~= nil, units = count, turrets = pack.turrets, damage = pack.damage,
    why = pack.why or unwon, technique = read.kind }
  if seconds then
    local _, fired = units.defenders_why(group, parts, evo, beside, near)
    out.seconds, out.rounds = seconds + read.extra, fired or 0
    for _, m in ipairs(group) do
      out.rounds = out.rounds + safety.rounds_for(m, seconds)
    end
  end
  return out
end

function M.phase()
  local order = open_order()
  return order and order.phase
end

remote.add_interface("fac_fights", { reckon = M.reckon, nest = M.nest, phase = M.phase })

return M

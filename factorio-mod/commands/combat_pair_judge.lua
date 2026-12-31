-- Whether companions who fight a group of enemies together win it (factorio-ai docs/combat.md 3.4, 7.5;
-- P28: neither fights nor flees alone while the other can help; asked by commands/combat_allies.lua).
--
-- Why: the answer must be one, whoever of them asks. A judge that let the asking one off her own run to the
-- fight, or counted only the units she sees, bound the other to a fight that one's judge had just refused --
-- and left her alone in it.
-- What (a member: {cid, e, kit, nums}, armed):
-- - winner(caller, helpers, group): the fight with `group` she wins with the fewest of `helpers`, the nearest
--   to it first, or nil: {party, seconds, last, group, front, life}. Its `group` is their common read
--   (seen), its `front` (her id) the member it is at -- whole on her for the `last` seconds till each of the
--   others has her gun in reach of it (arrival). Won: their rounds cover it, killed at their rates added, and
--   each keeps what she must when the pack goes for her (commands/combat_pair_cost.lua): her reserve, or --
--   `life`: the fight costs the one it is at less than her flight does (dearer) -- her life;
-- - beside(caller, helper, group): the same with the two side by side from the first shot on;
-- - in_time(caller, helpers, group, seconds): her party in the fight with `group`: she, and those of
--   `helpers` whose guns reach it within `seconds` (arrival), the soonest first, each with her `run` there;
-- - dearer(member, group, damage): whether a flight of `member` from `group` costs her more than `damage`:
--   its units see her and outrun her and no armed turret of ours is in her flight's reach, or their bites on
--   the rest of her way there, once they caught her, come to more;
-- - seen(members, group): the common read of `members` against `group`, whichever of them asks, and the
--   member it is at: every unit upon any of them (threat_course.upon) in her whole watch, with those that
--   join it (combat_threat.joined), as one read from where the member nearest to it stands -- and what of
--   `group` stands beyond the first one's watch (a wave she is asked about before she walks to it).
local u = require("commands.init")
local threat = require("commands.combat_threat")
local safety = require("commands.nest_safety")
local nest_clear = require("commands.nest_clear")
local still = require("commands.combat_still")
local course = require("commands.threat_course")
local flight_way = require("commands.combat_flight")
local rule = require("commands.combat_engage_rule")
local cost = require("commands.combat_pair_cost")

local M = {}

local ROUNDS_EPSILON = 1e-6 -- (seconds times a rate: float noise of whole rounds)

-- What member `m` sees at this tick, read once: `upon` her, the `worms` in whose reach she stands, and every
-- unit of her watch (`known`, a set).
local watches = { tick = -1 }
local function watch_of(m)
  if watches.tick ~= game.tick then
    watches = { tick = game.tick }
  end
  if not watches[m.cid] then
    local rec = storage.combat_loop and storage.combat_loop[m.cid]
    local near, wide = threat.read(m.e, nil, nil, rule.skipped(m.cid, rec))
    near, wide = threat.joined(m.e, near, wide)
    local upon, known = course.upon(m.cid, m.e, wide.units), {}
    for _, one in ipairs(wide.units) do
      known[threat.key_of(one.entity)] = true
    end
    watches[m.cid] = { upon = upon and upon.units or {}, worms = near.worms, known = known }
  end
  return watches[m.cid]
end

-- The enemies of the common read of `members` against `group` (module header: seen), each once.
local function enemies_of(members, group)
  local out, taken = {}, {}
  local function take(list, but)
    for _, one in ipairs(list) do
      local key = threat.key_of(one.entity)
      if one.entity.valid and not (taken[key] or but[key]) then
        taken[key] = true
        out[#out + 1] = one.entity
      end
    end
  end
  for _, m in ipairs(members) do
    local watch = watch_of(m)
    take(watch.upon, {})
    take(watch.worms, {})
  end
  take(group.units, watch_of(members[1]).known)
  return out
end

-- The tiles from her body `e` to the nearest unit of `enemies`.
local function gap_to(e, enemies)
  local gap = math.huge
  for _, enemy in ipairs(enemies) do
    gap = enemy.type == "unit" and math.min(gap, u.distance(e.position, enemy.position)) or gap
  end
  return gap
end

function M.seen(members, group)
  local enemies, front, least = enemies_of(members, group), nil, nil
  for _, m in ipairs(members) do
    local gap = gap_to(m.e, enemies)
    if not front or gap < least or (gap == least and m.cid < front.cid) then
      front, least = m, gap
    end
  end
  return threat.group_from(front.e, enemies, front.nums and front.nums.by_name), front
end

-- The longest attack range of `group`'s units: how far from her they stand when they fight her.
local function attack_reach(group)
  local reach = 0
  for _, one in ipairs(group.units) do
    reach = math.max(reach, one.row.range or 0)
  end
  return reach
end

-- The seconds member `m` takes to bring her gun's range to the fight of `front` with `group` -- to the group,
-- or to where it fights `front`: it comes to her --, or nil: her straight way there enters the keep-off of a
-- seen nest that is not her order's.
local function arrival(m, front, group)
  local p, at = m.e.position, front.e.position
  local far = math.min(u.distance(p, group), u.distance(p, at) + attack_reach(group)) - m.nums.range
  if m == front or far <= 0 then
    return 0
  elseif flight_way.nest_on_leg(m.e, p, at, nest_clear.fighting(m.cid)) then
    return nil
  end
  return far / threat.run_speed(m.e) / 60
end

-- The seconds until the last of `party` is in the fight of `front` with `group` (arrival), or nil.
local function last_arrival(party, front, group)
  local last = 0
  for _, m in ipairs(party) do
    local own = arrival(m, front, group)
    if not own then
      return nil
    end
    last = math.max(last, own)
  end
  return last
end

-- The seconds the guns of `party` take to kill `group`, or nil: a unit none of them hurts, or too few rounds.
local function seconds_of(party, group)
  local rate, rounds = 0, 0
  for _, m in ipairs(party) do
    rate, rounds = rate + m.nums.rate, rounds + m.kit.rounds
  end
  local seconds = cost.seconds(party, group)
  return seconds and seconds * rate <= rounds + ROUNDS_EPSILON and seconds or nil
end

-- The damage her flight from `group` costs her (module header: dearer).
local function flight_cost(member, group)
  local e = member.e
  if #still.seen_by(e, group.units) == 0 or flight_way.escapes(e, group) then
    return 0
  end
  local turret = flight_way.turret_near(e, group)
  if not turret then
    return math.huge
  end
  local run = math.max(0, u.distance(e.position, turret) - flight_way.STAND) / threat.run_speed(e)
  local free = group.nearest.distance / (group.speed - threat.run_speed(e)) -- (ticks before they catch her)
  return cost.bites(member, group, math.max(0, run - free) / 60)
end

function M.dearer(member, group, damage)
  local hers = threat.group_from(member.e, threat.entities_of(group.units), member.nums.by_name)
  hers.saves = rule.saves(member.cid, member.e, hers, member.kit, member.nums)
  return flight_cost(member, hers) > damage
end

-- The fight of `party` with `group` when they win it (module header: winner), or nil; `beside`: all of them
-- in it from the first shot on.
local function fight_of(party, group, beside)
  local read, front = M.seen(party, group)
  if #read.units == 0 or read.immune or read.dps <= 0 then
    return nil
  end
  local last = beside and 0 or last_arrival(party, front, read)
  local seconds = last and seconds_of(party, read)
  if not seconds then
    return nil
  end
  local life = M.dearer(front, read, cost.damage(front, read, seconds, last))
  for _, m in ipairs(party) do
    local may_lose = life and m.e.health - cost.last_bite(m, read) or safety.spare_health(m.e)
    if cost.damage(m, read, seconds, m == front and last or 0) >= may_lose then
      return nil
    end
  end
  return { party = party, seconds = seconds, last = last, group = read, front = front.cid, life = life }
end

function M.winner(caller, helpers, group)
  table.sort(helpers, function(a, b)
    local da, db = u.distance(a.e.position, group), u.distance(b.e.position, group)
    return da < db or (da == db and a.cid < b.cid)
  end)
  local party = { caller }
  for _, helper in ipairs(helpers) do
    party[#party + 1] = helper
    local fight = fight_of(party, group, false)
    if fight then
      return fight
    end
  end
  return nil
end

function M.in_time(caller, helpers, group, seconds)
  local party = { caller }
  for _, helper in ipairs(helpers) do
    helper.run = arrival(helper, caller, group)
    if helper.run and helper.run <= seconds then
      party[#party + 1] = helper
    end
  end
  caller.run = 0
  table.sort(party, function(a, b)
    if a == caller or b == caller then
      return a == caller and b ~= caller
    end
    return a.run < b.run or (a.run == b.run and a.cid < b.cid)
  end)
  return party
end

function M.beside(caller, helper, group)
  return fight_of({ caller, helper }, group, true)
end

return M

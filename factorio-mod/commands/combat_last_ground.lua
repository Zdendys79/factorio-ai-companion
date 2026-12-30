-- The last ground of a flight (factorio-ai docs/combat.md 3.7; P28: a flight goes to our turrets) -- for
-- commands/combat_stand.lua.
--
-- Why: units faster than her that overtake her on the way to her refuge arrive with her. The turrets she
-- sets down there unfold among them, nothing dies on its way in, and all of them bite her from the first
-- second. The same turrets set down while the units are still off kill them as they come.
-- What:
-- - plan(cid, e, group, kit, nums): the stand here and now of her and the companions who fight here within
--   STAND (combat_flight) of her, or nil. Asked in a flight of hers from units that see her; it is one when
--   - the units reach her before her turrets at the refuge could have unfolded (overtaken),
--   - what comes is about to enter the fire of turrets set down now, and those still unfold before it bites,
--   - each of them lives through it above her reserve, or below it where the run to the refuge, whose
--     loaded turrets fire at once, has her bitten no less (lived); counted are those who flee too and
--     can load their turrets beside their own gun's share, or fight at turrets that stand here, and the
--     rounds of all last (shared);
--   {seconds, magazines, near, new, tops}: her part of it, as combat_stand's check answers.
-- - UNFOLD_TICKS: from a gun turret's placing to its first shot;
-- - RING: the units of a crowd that bite one body at once, however many there are.
local u = require("commands.init")
local arms_kept = require("commands.arms_kept")
local camp_stand = require("commands.camp_stand")
local flight_way = require("commands.combat_flight")
local guard_need = require("commands.guard_need")
local roam_members = require("commands.roam_members")
local safety = require("commands.nest_safety")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local units = require("commands.nest_units_judge")

local M = {}

-- data/base turrets.lua: 5 frames of the preparing animation at preparing_speed 0.08 a tick; the run-time
-- prototype holds neither.
M.UNFOLD_TICKS = 63
-- Measured: companions with small biters all round them lost 69 to 96 health a second each, 13 to 18 bites at
-- once.
M.RING = 18
local MELEE = 3 -- tiles: units of no longer reach stand in that ring, all others hit over each other
local STEP = 0.1 -- seconds: the step of a fight's reckoning (bitten)

-- Whether member `m` fights here: she flees too and sets hers down, or fights at turrets of hers that stand.
local function fights_here(m)
  local rec = storage.combat_loop and storage.combat_loop[m.cid]
  local state = rec and rec.state
  return state == "flee" or state == "engage" and #camp_stand.standing(m.cid, m.e) > 0
end

-- Those who fight here, she first ({cid, e, kit, nums}).
local function beside_her(cid, e, kit, nums)
  local out = { { cid = cid, e = e, kit = kit, nums = nums } }
  for _, m in ipairs(safety.members()) do
    local near = m.cid ~= cid and m.kit and u.distance(m.e.position, e.position) <= flight_way.STAND
    if near and fights_here(m) then
      out[#out + 1] = m
    end
  end
  return out
end

-- The tiles from each unit of `group` to the nearest of `members`, the nearest unit first.
local function distances(members, group)
  local out = {}
  for _, one in ipairs(group.units) do
    local least = math.huge
    for _, m in ipairs(one.entity.valid and members or {}) do
      least = math.min(least, u.distance(one.entity.position, m.e.position))
    end
    out[#out + 1] = least < math.huge and least or nil
  end
  table.sort(out)
  return out
end

-- Whether units `gap` tiles off come within `lead` tiles of her before she is at the refuge of `flight`
-- (none: before any).
local function overtaken(e, flight, group, gap, lead)
  if not flight.refuge then
    return true
  end
  local her = threat.run_speed(e)
  local ticks = u.distance(e.position, flight.refuge) / her
  return gap - (group.speed - her) * ticks < lead
end

-- The crowd of `group`: {off (its units' distances), names (name -> count), range (its longest attack's),
-- speed (tiles a second)}.
local function crowd_of(group, off)
  local out = { off = off, names = roam_members.names_of(group), range = 0, speed = group.speed * 60 }
  for name in pairs(out.names) do
    local attack = prototypes.entity[name].attack_parameters
    out.range = math.max(out.range, attack and attack.range or 0)
  end
  return out
end

-- The units of `crowd` the guns of `members` and `count` turrets `turret` kill a second, or nil: none
-- hurts one.
local function kills(members, crowd, turret, count)
  local seconds, beside = 0, { turret = turret, count = count }
  for name, n in pairs(crowd.names) do
    local each = units.seconds_to_kill(members, name, nil, beside)
    if not each then
      return nil
    end
    seconds = seconds + n * each
  end
  return #crowd.off / seconds
end

-- The seconds the units of `crowd` bite one of `bodies`, all of them together: one now `off` tiles away is at
-- them `arrives(off)` seconds from now; they fall by `fires`, {from (seconds from now), rate}, each in the
-- place of the one before.
local function bitten(crowd, bodies, arrives, fires)
  local ring, sum = crowd.range <= MELEE and M.RING or math.huge, 0
  local come, off, killed, now = 0, crowd.off, 0, 0
  while killed < #off do
    now = now + STEP
    while come < #off and arrives(off[come + 1]) <= now do
      come = come + 1
    end
    local rate = 0
    for _, fire in ipairs(fires) do
      rate = now > fire.from and fire.rate or rate
    end
    killed = killed + rate * STEP
    sum = sum + math.min(ring, math.max(0, come - killed) / bodies) * STEP
  end
  return sum
end

-- The loaded turrets at the place `at` that hold their share of the rounds it takes to kill `crowd`.
local function firing_at(surface, at, members, crowd, turret)
  local count, rounds = guard_need.loaded_at(surface, at)
  while count > 0 do
    local rate = kills(members, crowd, turret, count)
    if rate and count * turret.rate * #crowd.off / rate <= rounds then
      return count, rate
    end
    count = count - 1
  end
  return 0
end

-- bitten where they run on to the refuge `at`: its loaded turrets fire as soon as the units come in their
-- range, the `carried` ones once set down and unfolded there; nil: no turret fires there.
local function bitten_there(e, members, crowd, turret, carried, at)
  local standing, rate = firing_at(e.surface, at, members, crowd, turret)
  if standing == 0 then
    return nil
  end
  local her, way = threat.run_speed(e) * 60, u.distance(e.position, at)
  local there, gain = way / her, crowd.speed - her
  local function arrives(off)
    local caught = (off - crowd.range) / gain
    return caught <= there and caught or there + (off - gain * there - crowd.range) / crowd.speed
  end
  return bitten(crowd, #members, arrives, {
    { from = (way + crowd.off[1] - turret.range) / crowd.speed, rate = rate },
    { from = there + M.UNFOLD_TICKS / 60, rate = kills(members, crowd, turret, standing + carried) },
  })
end

-- Whether each of `members` lives through `bites` seconds of a biter of `crowd`; second, above her reserve.
local function outlived(members, crowd, bites)
  local lives, whole = true, true
  for _, m in ipairs(members) do
    local dps = 0
    for name in pairs(crowd.names) do
      dps = math.max(dps, (m.nums.by_name[name] or {}).dps or 0)
    end
    lives = lives and bites * dps < m.e.health
    whole = whole and bites * dps < units.spare_health(m.e)
  end
  return lives, whole
end

-- The seconds the fight of `members` with `crowd` takes here beside `turrets` ({count, carried: those of them
-- still in their hands}) `turret`, or nil: one falls, or is taken below her reserve while the run to `refuge`
-- (nil: none) has them bitten less. The turrets draw no bite off them.
local function lived(members, crowd, turret, turrets, refuge)
  local e, rate = members[1].e, kills(members, crowd, turret, turrets.count)
  if not rate then
    return nil
  end
  local from = math.max(M.UNFOLD_TICKS / 60, (crowd.off[1] - turret.range) / crowd.speed)
  local bites = bitten(crowd, #members, function(off)
    return (off - crowd.range) / crowd.speed
  end, { { from = from, rate = rate } })
  local lives, whole = outlived(members, crowd, bites)
  if not whole then
    local there = lives and refuge and bitten_there(e, members, crowd, turret, turrets.carried, refuge)
    lives = lives and not (there and there < bites)
  end
  return lives and #crowd.off / rate or nil
end

-- Whether member `m` sets the turrets she carries down here: she flees (one who fights has set hers).
local function sets(m)
  return storage.combat_loop[m.cid].state == "flee"
end

-- The magazines in the turrets that stand beside `m`.
local function standing_in(m)
  local held, near = 0, camp_stand.standing(m.cid, m.e)
  for _, turret in ipairs(near) do
    held = held + arms_kept.loaded(turret)
  end
  return held, #near
end

-- The fight of `members`: {seconds, magazines (each turret's), short (the place in `members` of one who can
-- not load hers and keep her gun's share and a magazine)}, or nil: lost, or too few rounds.
local function fought(members, crowd, turret, refuge)
  local count, carried, rounds, rate = 0, 0, 0, 0
  for _, m in ipairs(members) do
    local held, near = standing_in(m)
    local new = sets(m) and camp_stand.holds(m) - near or 0
    count, carried = count + near + new, carried + new
    rounds, rate = rounds + m.kit.rounds + held * turret.magazine, rate + m.nums.rate
  end
  local seconds = count > 0 and lived(members, crowd, turret, { count = count, carried = carried }, refuge)
  if not seconds or seconds * (rate + count * turret.rate) > rounds then
    return nil
  end
  local out = { seconds = seconds }
  out.magazines = camp_stand.magazines(seconds * count * turret.rate, count, turret.magazine)
  for i, m in ipairs(members) do
    local load = sets(m) and camp_stand.part(m, camp_stand.holds(m), out.magazines).load or 0
    if sets(m) and (load + 1) * turret.magazine + seconds * m.nums.rate > m.kit.rounds then
      out.short = i
    end
  end
  return out
end

-- That fight with those of `members` who can load theirs, she (the first) among them; or nil.
local function shared(members, crowd, turret, refuge)
  local fight = fought(members, crowd, turret, refuge)
  while fight and fight.short do
    if fight.short == 1 then
      return nil
    end
    table.remove(members, fight.short) -- (she runs on: neither her gun nor her body is counted)
    fight = fought(members, crowd, turret, refuge)
  end
  return fight
end

function M.plan(cid, e, group, kit, nums)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  local flight = rec and rec.state == "flee" and rec.flight
  local turret = flight and flight_way.faster(e, group) and tools.turret(e.force, kit.ammo)
  if not turret then
    return nil
  end
  local members = beside_her(cid, e, kit, nums)
  local off, lead = distances(members, group), M.UNFOLD_TICKS * group.speed
  local gap = off[1] or 0
  if gap <= lead or gap > turret.range + lead or not overtaken(e, flight, group, gap, lead) then
    return nil
  end
  local fight = shared(members, crowd_of(group, off), turret, flight.refuge)
  if not fight then
    return nil
  end
  local part = camp_stand.part(members[1], camp_stand.holds(members[1]), fight.magazines)
  return { seconds = fight.seconds, magazines = fight.magazines, near = part.near, new = part.new,
    tops = part.tops }
end

return M

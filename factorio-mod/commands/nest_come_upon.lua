-- A nest's units that come at the group before its backline stands (factorio-ai docs/combat.md 3.5; P28: as
-- one group, neither fights nor flees alone; a turret is filled as it is placed and fights from then on, and
-- several set within a few seconds stand the first rush).
--
-- Why: judged by each member alone, without the turrets they carry for the backline, what comes at all of
-- them is fled by each in her turn, and the last is caught by herself.
-- What: one answer of the whole group, at one tick, before any member's own look --
-- - look(order): whether units come at a member now -- well into her gun's range, one within its own reach
--   of a member or a turret set, or most of her watch on its way to her (threat_course.coming) --, more
--   than she kills alone; nil when none do, else the answer;
-- - answer(order, cid, e, why, count): the group's answer to the `count` units that came at member `cid`
--   (body `e`; `why`: what tells it): the backline set at once where they stand, each member her share --
--   where that does not win, every turret she carries magazines for -- on the nest's side of her, out of
--   the worms' reach (nest_backline_longer.rows), their home behind them, when the judge of the order wins
--   against every unit they see beside those turrets and the armed ones that stand near: the fight has
--   begun, nil -- the members come to that home as to any backline's. Else why the order ends and what a
--   member lacks: all are called home at once (nest_clear's finish), none stands on alone;
-- - fled(order, cid, e, why, group): the same for a member's flight `why` from `group`, while the backline of
--   `order` is placed; nil at any other time.
local u = require("commands.init")
local arms_kept = require("commands.arms_kept")
local backline_of = require("commands.nest_backline")
local backline_line = require("commands.nest_backline_line")
local course = require("commands.threat_course")
local fight = require("commands.nest_fight")
local flight_way = require("commands.combat_flight")
local longer = require("commands.nest_backline_longer")
local nest_book = require("commands.nest_book")
local place = require("commands.nest_backline_place")
local reads = require("commands.nest_clear_reads")
local safety = require("commands.nest_safety")
local spots = require("commands.nest_turret_spots")
local strengths = require("commands.nest_strength")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local units_judge = require("commands.nest_units_judge")

local M = {}

-- The armed members of `order` ({cid, e, kit, nums}).
local function members_of(order)
  local out = {}
  for _, m in ipairs(safety.members()) do
    out[#out + 1] = order.members[m.cid] and m.nums and m or nil
  end
  return out
end

-- What member `m` watches (combat_threat.read).
local function watch_of(m)
  return (threat.read(m.e, m.nums.by_name, threat.WATCH))
end

-- Whether units of `group`, her watch, come at member `m` (module header: look).
local function comes_at(order, m, group)
  local function hers(units)
    return units_judge.killable(m.e, units, m.kit, m.nums)
  end
  if hers(group) then
    return false -- (her own loop's to shoot: the placing goes on)
  elseif reads.closed_in(group, m.nums) or reads.strikes(order, group) then
    return true
  end
  local coming = course.coming(m.cid, m.e, group.units, 0)
  return coming ~= nil and 2 * #coming.units > #group.units
    and not hers(coming)
end

-- Every unit the group has to do with, once each: those in the nest's area and in its `members`' watches.
local function units_seen(order, members)
  local out, known = {}, {}
  local function add(unit)
    if not known[unit.unit_number] then
      known[unit.unit_number] = true
      out[#out + 1] = unit
    end
  end
  for _, unit in ipairs(fight.units_of(order)) do
    add(unit)
  end
  for _, m in ipairs(members) do
    for _, one in ipairs(watch_of(m).units) do
      add(one.entity)
    end
  end
  return out
end

-- The places of the backline's armed turrets within `range` of `middle`.
local function standing_near(order, middle, range)
  local at = {}
  for _, rec in ipairs(order.placed or {}) do
    if place.armed_one(order, rec) and u.distance(rec.turret.position, middle) <= range then
      at[#at + 1] = { x = rec.turret.position.x, y = rec.turret.position.y }
    end
  end
  return at
end

-- Her home behind the turrets at `at`, off every danger but the nest's own spawners; or nil.
local function home_behind(order, e, at)
  local own = nest_book.units_of(order.parts)
  return backline_line.home_at(e, order.backline.centre, spots.middle_of(at), function(point)
    return flight_way.in_danger(e, point, nil, own) == nil
  end)
end

-- The turrets member `m` sets now, her open spots `due`: one for each she holds, or `all` she carries -- as
-- many as she fills with the backline's magazines, one share kept for her gun.
local function turrets_of(order, m, due, all)
  local free, backline = backline_of.free_turrets(m), order.backline
  if not all then
    return math.min(#due, free)
  end
  local filled = math.floor(arms_kept.carried(m.e, backline.ammo) / backline.each) - 1
  return math.max(0, math.min(free, filled))
end

-- The backline as `members` can set it where they stand (`all`: turrets_of): {sets = {{m, spot = the index
-- of hers it takes, nil: one more, x, y}}, at = every turret's place, home}; or nil and why not: one of
-- them out of the turrets' range of the others' middle, or no ground for a turret or for the home.
local function here(order, members, all)
  local bodies, sets = {}, {}
  for i, m in ipairs(members) do
    bodies[i] = m.e.position
  end
  local middle, range = spots.middle_of(bodies), tools.turret(members[1].e.force, order.backline.ammo).range
  for _, m in ipairs(members) do
    local off = u.distance(m.e.position, middle)
    if off > range then
      return nil, string.format("#%d stands %.0f tiles off the others' middle", m.cid, off)
    end
  end
  local at = standing_near(order, middle, range)
  for _, m in ipairs(members) do
    local due = place.open(order, m.cid, false)
    for i, spot in ipairs(longer.rows(order, m.e, turrets_of(order, m, due, all), at)) do
      sets[#sets + 1] = { m = m, spot = due[i], x = spot.x, y = spot.y }
    end
  end
  local home = #at > 0 and home_behind(order, members[1].e, at)
  if not home then
    return nil, string.format("%d turret(s) and no home fit where they stand", #at)
  end
  return { sets = sets, at = at, home = home }
end

-- The backline set as `plan` (here) has it, its other spots given up, and the fight begun with the `count`
-- units it was judged to win against.
local function set(order, plan, count)
  local backline = order.backline
  for _, one in ipairs(plan.sets) do
    local cid, index = one.m.cid, one.spot or #backline.spots + 1
    backline.spots[index] = { x = one.x, y = one.y, placer = cid }
    local turret, why = place.set_turret(order, cid, one.m.e, index)
    if not turret then
      log(string.format("[ai-companion] backline: #%d set none at (%.1f,%.1f): %s", cid, one.x, one.y, why))
    end
  end
  place.drop_open(order)
  backline.home, backline.radius, backline.wide = plan.home, math.huge, nil -- (within the units' sight)
  for _, p in ipairs(plan.at) do
    backline.radius = math.min(backline.radius, u.distance(backline.centre, p))
  end
  order.setting, order.reckoned, order.judged = true, math.max(reads.reckoned(order), count), nil
  strengths.begin(order)
end

-- Why the group does not win where it stands and what a member lacks for it; nil once its backline is set
-- there.
local function stand(order)
  if not place.unready(order) then -- (every turret stands armed: the fight has begun)
    strengths.begin(order)
    return nil
  end
  local members = members_of(order)
  if #members == 0 then
    return "unarmed: no member of the order"
  end
  local units, lost, need = units_seen(order, members), nil, nil
  for _, all in ipairs({ false, true }) do
    local plan, why = here(order, members, all)
    if not plan then
      return why
    end
    lost, need = reads.lost_beside(order, #plan.at, units)
    if not lost then
      set(order, plan, #units)
      local text = "[ai-companion] backline: %d unit(s) came: %d turret(s) set where they stand, %d in all"
      log(string.format(text, #units, #plan.sets, #plan.at))
      return nil
    end
  end
  return lost, need
end

function M.answer(order, cid, e, why, count)
  local lost, lacks = stand(order)
  if not lost then
    return nil
  end
  local over, need = reads.overrun(order)
  if over then
    return over, need
  end
  local text = "roused: %s -- %d unit(s) came at #%d at (%.0f,%.0f) before the backline stood armed; "
    .. "no stand there: %s"
  return string.format(text, why, count, cid, e.position.x, e.position.y, lost), lacks
end

function M.fled(order, cid, e, why, group)
  local units = group and group.units and #group.units or 0
  if not (order and order.phase == "backline" and units > 0) then
    return nil
  end
  return M.answer(order, cid, e, why, units)
end

function M.look(order)
  for _, m in ipairs(members_of(order)) do
    local group = watch_of(m)
    if #group.units > 0 and comes_at(order, m, group) then
      return M.answer(order, m.cid, m.e, "come upon", #group.units)
    end
  end
  return nil
end

return M

-- What a companion's combat loop reads of her open nest clearing (factorio-ai docs/combat.md 3.5;
-- the reads named in commands/nest_clear.lua's header, which re-exports them).
--
-- Why: the loop asks the order, each look, what of the nest is her fight, where her backline's
-- home is and whether a fight there is the one the judge expected; the order itself
-- (commands/nest_clear.lua) keeps its phases and bounds.
-- What: fighting(cid, stepping), fought_worm(cid, e, engaged) -- the one worm her technique's own step fights
-- while her body `e` moves on by it, or, `engaged`, by the steps of a fight with the nest's units on the way
-- of it: half a look's run in one of the last two looks (asked at every look, her place read there alone)
-- ({[unit] = true}; standing, blocked, walking straight, or a neighbour's spit on her, is a threat:
-- combat_worm_hit),
-- lets_rest(cid, e, group) (while her order's backline is set: units of the nest at home, none in its own
-- reach of a member or of a turret set -- her shot at them wakes the nest),
-- fights_nest(cid) (whether her order is in its nest's fight, no camp's),
-- unroused(cid, e, group) (also in the lure at the backline's home: units that stayed home),
-- at_nest(cid, e, group) (whether her order attacks the nest's structures and `group` is the nest's own at
-- home; not in the lure: she fights those she kills where they rest, fewer rounds and fewer bred meanwhile),
-- backed(cid)
-- (her order's backline's home once it stands armed: her flights' refuge), lined(cid) (whether her order
-- has a backline at all: its turrets are kept for it, no stand of her own), luring(cid),
-- round(cid, e, reach), expects(cid, e, group, kit), expected(cid, group) -- each nil or false with
-- no current order; refused(cid, group): why the order's own judge refuses the fight with `group`
-- as she sees it (a camp's: nest_safety.judge_camp again, the units seen by name and every armed
-- member of the order -- one unit more than it counted is no reason by itself; a nest's: more
-- units than it reckoned with and not won when judged anew: beyond) and what a member lacks for it
-- (step_cause.need; nil: none), or nil; once a camp's fight began only the members within reach of
-- it count (in_reach: one far off kills nothing there), before it all of them, who gather for it;
-- together(order, group): whether every member of the order is that near; beyond(order, seen,
-- names): why the order no longer wins once `seen` units (`names`: name -> count) pass its reckoning --
-- judged anew by the judge that gave it (nest_units_judge.defenders_why: its armed members, their
-- guns alone and their rounds with no backline, else beside it as it stands -- the planned turrets
-- and magazines before the fight, the armed
-- placed ones and the rounds they hold in it, at least nest_backline.MIN_TURRETS; turrets that win but
-- fire more than they hold are loaded with more before the fight while the members carry it (the backline
-- phase's deadline moved on by that loading), else the
-- cause is the member's need of magazines, as at the order: her kit, no fight lost) and that need's
-- record (step_cause.need; nil: none), nil when
-- still won (the reckoning raised to `seen`: no pause and no new judge for it); one judge per
-- seen count (order.judged[seen] = why or false, order.needs[seen] = its need: a nest spawns all the
-- time); flight_why(cid, why,
-- group, own): a flight's reason with both numbers and that judge's word (on its own units only:
-- nest_gather.its_units), and refused's need;
-- camp_members(cid, group): the armed members of her camp order near its fight with `group` (the
-- camp's one reckoning at her stand: combat_stand), else nil;
-- reckoned(order): the most units the order reckoned with;
-- overrun(order): why it meets more in the nest's area than it wins (beyond) and what a member lacks for
-- it, or nil (a camp's units are its members' looks' to judge: refused);
-- paused(cid, group): whether her flight from `group` is a pause of her order's backline method
-- (past its gather) -- never one from units it does not win (refused).
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local safety = require("commands.nest_safety")
local strengths = require("commands.nest_strength")
local backline_load = require("commands.nest_backline_load")
local backline_way = require("commands.nest_backline_way")
local forward_rule = require("commands.nest_backline_forward")
local place = require("commands.nest_backline_place")
local fight = require("commands.nest_fight")
local lures = require("commands.nest_lure")
local flight_way = require("commands.combat_flight")
local roam_members = require("commands.roam_members")
local units_judge = require("commands.nest_units_judge")
local crowds = require("commands.nest_crowd")
local gathering = require("commands.nest_gather")
local tools = require("commands.combat_tools")
local backline_rule = require("commands.nest_backline")

-- The tiles between two looks from which she moved: half a look's run at her slowest (0.4: her shots and a
-- worm's acid slow her together to 0.18 of her speed) -- her speed at the look itself may be back to full.
local STEPPED = 0.2

local M = {}

-- The open order of companion `cid`, or nil.
local function order_of(cid)
  return storage.nest_clear and storage.nest_clear[cid]
end

-- Whether the technique step `step` ({unit, x, y, off}) stands in worm `rec`'s range: its target,
-- or a worm whose range covers the stand `off` tiles from it.
local function stepped_in(step, rec)
  return rec.unit == step.unit or u.distance(rec, step) <= numbers.reach(rec.name) + step.off
end

-- Her technique's booked step in her order's fight (nest_fight), or nil.
local function step_of(order, cid)
  return order and order.phase == "fight" and order.technique_step and order.technique_step[cid]
end

-- Whether `tick` lies no more than one look back.
local function is_fresh(tick)
  return tick ~= nil and game.tick - tick <= threat.LOOK_TICKS
end

function M.fought_worm(cid, e, engaged)
  local step = step_of(order_of(cid), cid)
  if not step then
    return nil
  end
  if step.tick ~= game.tick then
    local at = { x = e.position.x, y = e.position.y }
    local moved = step.at ~= nil and u.distance(step.at, at) >= STEPPED
    if moved and is_fresh(step.tick) and (engaged or not step.line) then
      step.moving = game.tick
    end
    step.at, step.tick = at, game.tick
  end
  -- (a turn back leaves her near her last look's place: she stands once a second look finds her there)
  return is_fresh(step.moving) and { [step.unit] = true } or nil
end

function M.fighting(cid, stepping)
  local order = order_of(cid)
  if not (order and (order.phase == "fight" or order.phase == "backline")) then
    return nil
  end
  local step = stepping and order.technique_step and order.technique_step[cid]
  local out = backline_way.own_spawners(order)
  for _, rec in ipairs(order.parts) do
    if step and rec.type == "turret" and stepped_in(step, rec) then
      out[rec.unit] = true
    end
  end
  return out
end

-- The order's parts still standing, as the judge reads them ({type, name, unit}).
local function live_parts(order)
  local parts = {}
  for unit in pairs(order.units) do
    local part = nest_book.entity_of(unit)
    if part and part.valid then
      parts[#parts + 1] = { type = part.type, name = part.name, unit = unit }
    end
  end
  return parts
end

-- Whether member `m` is within reach of a fight with `group`: her watch of its centre plus its spread.
local function in_reach(m, group)
  return not group.x or u.distance(m.e.position, group) <= threat.WATCH + (group.spread or 0)
end

-- The armed members of `order` (nest_safety.members: kit and rounds read now), with `group` only those
-- within reach of a fight with it.
local function armed(order, group)
  local out = {}
  for _, m in ipairs(safety.members()) do
    if order.members[m.cid] and m.kit and m.nums and (not group or in_reach(m, group)) then
      out[#out + 1] = m
    end
  end
  return out
end

function M.together(order, group)
  for _, m in ipairs(safety.members()) do
    if order.members[m.cid] and not in_reach(m, group) then
      return false
    end
  end
  return true
end

-- What the judge takes of `seen` units (`names`: name -> count) the order meets at evolution `evo`
-- (nest_units_judge.fought): at the strength its nest or camp proved, in parts only where the order's own
-- judge took them so (order.in_parts).
local function near_of(order, seen, names, evo)
  local near = { live = seen, booked = 0, names = names }
  near.strength, near.whole = strengths.of_order(order, evo), not order.in_parts
  near.nest = order.in_parts
  return near
end

-- The damage a second a worm really does where she stands: what the order's own judge took of it where
-- its technique circles (nest_technique: reckoned at her run then -- her shots and the acid slow her for
-- moments), she no nearer than it reckoned; nil for any other worm: whole.
local function worm_fire(order)
  local taken = {}
  for _, rec in ipairs(order.technique and order.technique.worms or {}) do
    taken[rec.unit] = rec.fire and rec
  end
  return function(worm)
    local rec = taken[worm.entity.unit_number]
    return rec and worm.distance >= rec.near and rec.fire or nil
  end
end

-- Whether every one of `members` can still run from `group`, each from the unit nearest to herself: the
-- bar is the group's, and the one farther off must not end the order of the one who fights.
local function all_escape(members, group)
  for _, m in ipairs(members) do
    local gap = math.huge
    for _, one in ipairs(group.units) do
      gap = math.min(gap, u.distance(m.e.position, one.entity.position))
    end
    local hers = { speed = group.speed, pursue_ticks = group.pursue_ticks, nearest = { distance = gap } }
    if not flight_way.escapes(m.e, hers) then
      return false
    end
  end
  return true
end

-- Whether the order's members within reach of the fight, as they stand now, outlast `group` while
-- their guns kill it (nest_safety.group_damage against their HP above the reserve): every unit in touch,
-- but the units on the nest's ground (nest_gather.on_its_ground), its guns alone fight them, by the share
-- the order's judge took -- it was measured over whole fights, their run at her in it. Those are weighed
-- against the health left, not that above the reserve (as combat_engage_rule.survives does), once one
-- of them cannot escape: a flight only adds their bites; the reserve was the bar for going there, and ends
-- the fight (expects).
local function withstood(order, group)
  local members, rate = armed(order, group), 0
  for _, m in ipairs(members) do
    rate = rate + m.nums.rate
  end
  local seconds = rate > 0 and group.rounds / rate or math.huge
  local near = near_of(order, #group.units, nil, order.evo)
  local at_nest = not order.backline and gathering.on_its_ground(order, group)
    and units_judge.in_parts(order.parts, near)
  local damage = safety.group_damage(group, seconds, at_nest, worm_fire(order))
  if not at_nest or all_escape(members, group) then
    return damage < safety.above_reserve(members, true)
  end
  for _, m in ipairs(members) do
    if damage >= m.e.health then
      return false
    end
  end
  return #members > 0
end

-- The most units the order reckoned with: a camp's, else the reckoning made at the order and
-- held to its end (order.reckoned: a spawner killed leaves its units in the fight; with none made,
-- the defenders of its spawners standing).
function M.reckoned(order)
  if order.camp then
    return order.camp.units
  end
  return order.reckoned or safety.defenders(live_parts(order))
end

-- The turrets of the order's backline beside its guns now and the rounds they hold (beyond).
local function backline_now(order, turret)
  local backline = order.backline
  if order.phase ~= "fight" then
    return backline.count, backline.count * backline.each * turret.magazine
  end
  local count, rounds = 0, 0
  for _, rec in ipairs(order.placed or {}) do
    -- (the ones inside the nest too: they fire on its units as the others do)
    if backline_load.stands(order, rec, "forward") and tools.armed(rec.turret) then
      count = count + 1
      rounds = rounds + rec.turret.get_item_count(backline.ammo) * turret.magazine
    end
  end
  return count, rounds
end

-- Why the guns alone of `group` do not win the order's fight of the units `near` (nest_crowd.near)
-- and what a member lacks for it, or nil.
local function guns_anew(order, group, evo, near)
  local parts = live_parts(order)
  local why = units_judge.defenders_why(group, parts, evo, nil, near)
  if why then
    return why
  end
  local short, words, need = safety.reload_short(group, parts, evo, {})
  if short then
    return words, need
  end
  return nil
end

-- Why the order's fight of `seen` units (`names`: name -> count) is not won now and what a member lacks for
-- it (beyond), or nil.
local function judged_anew(order, seen, names)
  local group = armed(order)
  if #group == 0 then
    return "unarmed: no member of the order"
  end
  local evo = game.forces.enemy.get_evolution_factor(game.surfaces[order.si])
  local near = near_of(order, seen, names, evo)
  if not order.backline then
    return guns_anew(order, group, evo, near)
  end
  local turret = tools.turret(group[1].e.force, order.backline.ammo)
  local count, loaded = backline_now(order, turret)
  if count < backline_rule.MIN_TURRETS then
    return string.format("%d armed turret(s) of its backline, at least %d", count, backline_rule.MIN_TURRETS)
  end
  local beside = { count = count, turret = turret, on_turret = units_judge.on_turret(turret) }
  local why, rounds = units_judge.defenders_why(group, live_parts(order), evo, beside, near)
  if why or rounds <= loaded then
    return why
  end
  local each = math.ceil(rounds / count / turret.magazine)
  local left = backline_load.left(order, each)
  local short, words, need, spare = safety.reload_short(group, live_parts(order), evo, left)
  if short or order.phase == "fight" then
    return words, need -- (in the fight nobody loads: the next order's judge counts these units)
  end
  order.backline.each = each
  forward_rule.keep_filled(order.backline, spare)
  if order.phase == "backline" then
    order.deadline = math.max(order.deadline, place.deadline(order, group[1].e))
  end
  return nil
end

function M.beyond(order, seen, names)
  if seen <= M.reckoned(order) then
    return nil
  end
  order.judged, order.needs = order.judged or {}, order.needs or {}
  if order.judged[seen] == nil then
    crowds.near(game.surfaces[order.si], gathering.nest_area(order.parts, order.x, order.y)) -- (kept in mind)
    local why, need = judged_anew(order, seen, names)
    order.judged[seen], order.needs[seen] = why or false, need
    order.reckoned = not why and seen or order.reckoned
  end
  return order.judged[seen] or nil, order.needs[seen]
end

function M.overrun(order)
  local seen = order.camp and {} or fight.units_of(order)
  local holds = M.reckoned(order)
  local why, need = M.beyond(order, #seen, units_judge.counted(seen))
  local text = "units: %d in the nest, it reckoned %d; judged anew: %s"
  return why and string.format(text, #seen, holds, why) or nil, need
end

function M.camp_members(cid, group)
  local order = order_of(cid)
  return order and order.camp and order.phase == "fight" and armed(order, group) or nil
end

function M.refused(cid, group)
  local order = order_of(cid)
  if not order then
    return "no order"
  elseif order.camp then
    local fighters = armed(order, order.phase == "fight" and group or nil)
    return safety.judge_camp(fighters, (roam_members.names_of(group)))
  end
  local reckoned, seen = M.reckoned(order), #group.units
  local why, need = M.beyond(order, seen, (roam_members.names_of(group)))
  return why and string.format("%d units, it reckoned %d; judged anew: %s", seen, reckoned, why) or nil, need
end

function M.expected(cid, group)
  return order_of(cid) ~= nil and M.refused(cid, group) == nil
end

function M.paused(cid, group)
  local order = order_of(cid)
  local more = group and group.units and M.refused(cid, group)
  return order ~= nil and order.backline ~= nil and order.phase ~= "gather" and not more
end

function M.flight_why(cid, why, group, own)
  local order = order_of(cid)
  if not (order and group and group.units) then
    return why
  end
  local text = "%s: %d units seen, the order counted %d; its judge: %s"
  local function told(word)
    return string.format(text, why, #group.units, M.reckoned(order), word)
  end
  if not own then
    return told("not its units -- met on its way")
  end
  local refusal, need = M.refused(cid, group)
  if not refusal then
    return told("a fight")
  end
  return told(refusal), need
end

-- Whether no unit of `group` sees her `e` (combat_threat.sees).
local function unseen(e, group)
  for _, one in ipairs(group.units) do
    if threat.sees(e, one) then
      return false
    end
  end
  return true
end

-- Whether the nest's own units of `group` are no threat she flees or stands against (P28): before
-- the fight her walk, gather and backline go on past them at home; in the lure, at her armed
-- backline's home, units at home that do not see her there have not followed her -- the lure goes
-- out again (its flight to the turrets is the plan, never a stand she must win there).
function M.unroused(cid, e, group)
  local order = order_of(cid)
  local lure = order ~= nil
    and (order.phase ~= "fight" or (M.luring(cid) and place.at_backline(order, e) and unseen(e, group)))
  return lure and M.expected(cid, group) and fight.at_home(order, e, group)
end

local function placing(cid)
  local order = order_of(cid)
  return order ~= nil and order.phase == "backline"
end

-- Whether a unit of `group` is within its own reach of a member's body or of a turret set for the order.
local function strikes(order, group)
  local at = {}
  for member in pairs(order.members) do
    local e = u.body(member)
    at[#at + 1] = e and e.position or nil
  end
  for _, rec in ipairs(order.placed or {}) do
    at[#at + 1] = rec.turret.valid and rec.turret.position or nil
  end
  for _, one in ipairs(group.units) do
    for _, body in ipairs(at) do
      if u.distance(one.entity.position, body) <= (one.row.range or 0) + u.ARRIVE then
        return true
      end
    end
  end
  return false
end

function M.lets_rest(cid, e, group)
  return placing(cid) and M.unroused(cid, e, group) and not strikes(order_of(cid), group)
end

function M.fights_nest(cid)
  local order = order_of(cid)
  return order ~= nil and order.phase == "fight" and not order.camp
end

function M.backed(cid)
  local order = order_of(cid)
  return order ~= nil and place.armed(order) and order.backline.home or nil
end

-- Whether her order has a backline (planned, placed or armed): its turrets are kept for it.
function M.lined(cid)
  local order = order_of(cid)
  return order ~= nil and order.backline ~= nil
end

function M.luring(cid)
  local order = order_of(cid)
  return order ~= nil and order.phase == "fight" and fight.stage(order) == "units"
end

-- Whether a unit of `group` stands in the fire of an armed turret of the backline: it came there.
local function at_turrets(order, e, group)
  local range = tools.turret(e.force, order.backline.ammo).range
  for _, rec in ipairs(order.placed or {}) do
    for _, one in ipairs(place.armed_one(order, rec) and group.units or {}) do
      if u.distance(one.entity.position, rec.turret.position) <= range then
        return true
      end
    end
  end
  return false
end

-- Whether she is out to lure the nest's units and `group` has not left its home: she has to shoot first.
function M.to_rouse(cid, e, group)
  local order = order_of(cid)
  return M.luring(cid) and not lures.has_shot(order, cid) and fight.at_home(order, e, group)
    and not at_turrets(order, e, group)
end

function M.at_nest(cid, e, group)
  return M.fights_nest(cid) and not M.luring(cid) and fight.at_home(order_of(cid), e, group)
end

function M.round(cid, e, reach)
  local order = order_of(cid)
  if not (order and order.phase == "fight") then
    return nil
  end
  local move = place.round(order, cid, e, reach)
  return move and move.step
end

function M.expects(cid, e, group, kit)
  local order = order_of(cid)
  return order ~= nil
    and order.phase == "fight"
    and not (order.backline and not place.at_backline(order, e))
    and kit ~= nil
    and not group.immune
    and e.health >= threat.RESERVE_SHARE * e.max_health
    and M.expected(cid, group)
    and (order.camp ~= nil or (group.rounds <= kit.rounds and withstood(order, group)))
end

return M

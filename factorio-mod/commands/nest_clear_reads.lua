-- What a companion's combat loop reads of her open nest clearing (factorio-ai docs/combat.md 3.5;
-- the reads named in commands/nest_clear.lua's header, which re-exports them).
--
-- Why: the loop asks the order, each look, what of the nest is her fight, where her backline's
-- home is and whether a fight there is the one the judge expected; the order itself
-- (commands/nest_clear.lua) keeps its phases and bounds.
-- What: fighting(cid, stepping), fought_worm(cid, e, engaged) -- the worms whose spit on her the order's
-- judge reckoned with: the one her technique's own step fights and those that reach her stand there, while
-- her body `e` moves on by it, or, `engaged`, by the steps of a fight with the nest's units on the way of it:
-- half a look's run in one of the last two looks (asked at every look, her place read there alone)
-- ({[unit] = true}; standing, blocked, walking straight, or a farther worm's spit on her, is a threat:
-- combat_worm_hit),
-- lets_rest(cid, e, group) (while her order's backline is set: units of the nest at home, none in its own
-- reach of a member or of a turret set -- her shot at them wakes the nest),
-- fights_nest(cid) (whether her order is in its nest's fight, no camp's),
-- unroused(cid, e, group) (also in the lure at the backline's home: units that stayed home),
-- passes(cid, e, group) (whether the units of `group`, beyond her gun, do not hold her in her order's fight
-- at a nest; in the lure only those at rest in a worm's reach: any other she closes in on and kills where it
-- rests, fewer rounds and fewer bred meanwhile),
-- backed(cid)
-- (her order's backline's home once it stands armed: her flights' refuge), lined(cid) (whether her order
-- has a backline at all: its turrets are kept for it, no stand of her own), luring(cid),
-- round(cid, e, reach), expects(cid, e, group, kit) (whether her order's fight with `group` is hers to go
-- on with though she does not win it alone: a camp's; at a nest while her rounds last for it, anywhere on
-- its ground once the group goes at the structures themselves (assaults), else at the backline's home, or
-- with none, while the members near outlast it: withstood), expected(cid, group) -- each nil or false with
-- no current order; doing(cid, move): what the order has her do, for her loop's line -- its phase, or the
-- fight's stage, and the kind of its `move`;
-- refused(cid, group): why the order's own judge refuses the fight with `group` as she sees it (a camp's:
-- nest_camp_judge.judge again, the units seen by name and every armed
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
-- fire more than they hold are loaded with more while the members carry it, before the fight and in it
-- (nest_backline_rearm.load_up), else the
-- cause is the member's need of magazines, as at the order: her kit, no fight lost) and that need's
-- record (step_cause.need; nil: none), nil when
-- still won (the reckoning raised to `seen`: no pause and no new judge for it); one judge per
-- seen count (order.judged[seen] = why or false, order.needs[seen] = its need: a nest spawns all the
-- time); flight_why(cid, why,
-- group, own): a flight's reason with both numbers and that judge's word (on its own units only:
-- nest_gather.its_units), and refused's need;
-- beside(cid, group): the base's turrets that reach `group`, counted in the fight of her order when it is the
-- base's defence (guard_need.standing_at), else nil;
-- camp_members(cid, group): the armed members of her camp order near its fight with `group` (the
-- camp's one reckoning at her stand: combat_stand), else nil;
-- reckoned(order): the most units the order reckoned with;
-- lost_beside(order, turrets, units): why its members do not win against `units` (entities) beside so many
-- turrets of its backline (nil: as planned, in the fight those armed) and what a member lacks for it, or nil;
-- now(order): what its judge reads now: its armed members, the evolution, the units (entities) of its nest;
-- closed_in(group, nums): whether the nearest unit of `group` came well into her gun's range (`nums`);
-- strikes(order, group): whether a unit of `group` is within its own reach of a member's body or of a turret
-- set for the order; struck(e): whether a unit she sees is within its own reach of her;
-- overrun(order): why it meets more in the nest's area than it wins (beyond) and what a member lacks for
-- it, or nil (a camp's units are its members' looks' to judge: refused);
-- paused(cid, group): whether her flight from `group` is a pause of her order (past its gather): she heals
-- and the members go in again together -- never one from units the order does not win (refused).
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local numbers = require("commands.combat_numbers")
local arms = require("commands.combat_arms")
local threat = require("commands.combat_threat")
local camp_judge = require("commands.nest_camp_judge")
local safety = require("commands.nest_safety")
local strengths = require("commands.nest_strength")
local backline_load = require("commands.nest_backline_load")
local backline_way = require("commands.nest_backline_way")
local guard_need = require("commands.guard_need")
local forward_rule = require("commands.nest_backline_forward")
local place = require("commands.nest_backline_place")
local rearm = require("commands.nest_backline_rearm")
local fight = require("commands.nest_fight")
local longer = require("commands.nest_backline_longer")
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

-- The worms of `order` in whose range the technique step `step` stands, by unit number, added to `out`.
local function add_stepped(out, order, step)
  for _, rec in ipairs(order.parts) do
    if rec.type == "turret" and stepped_in(step, rec) then
      out[rec.unit] = true
    end
  end
  return out
end

function M.fought_worm(cid, e, engaged)
  local order = order_of(cid)
  local step = step_of(order, cid)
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
  return is_fresh(step.moving) and add_stepped({}, order, step) or nil
end

function M.fighting(cid, stepping)
  local order = order_of(cid)
  if not (order and (order.phase == "fight" or order.phase == "backline")) then
    return nil
  end
  local step = stepping and order.technique_step and order.technique_step[cid]
  local out = backline_way.own_spawners(order)
  return step and add_stepped(out, order, step) or out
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

-- Why the guns alone of `group` do not win the order's fight of the units `near` (nest_crowd.near)
-- and what a member lacks for it, or nil.
local function guns_anew(order, group, evo, near)
  local parts = live_parts(order)
  local why = units_judge.defenders_why(group, parts, evo, nil, near)
  if why then
    return why
  end
  local shared = order.phase == "fight"
  local short, words, need = safety.reload_short(group, parts, evo, {}, order.technique, shared)
  if short then
    return words, need
  end
  return nil
end

-- Why the members `group` of `order` do not hold the magazines its backline's turrets take to hold `each`,
-- with `more` of theirs set beside them in the fight (cid -> count), beside their own guns' rounds, and
-- what a member lacks for it; nil once the turrets are to be loaded so.
local function loaded_more(order, group, evo, each, more)
  local left = backline_load.left(order, each)
  for cid, count in pairs(more) do
    left[cid] = (left[cid] or 0) + count * each
  end
  local short, words, need, spare =
    safety.reload_short(group, live_parts(order), evo, left, order.technique, order.phase == "fight")
  if short then
    return words, need
  end
  order.backline.each = math.max(order.backline.each, each)
  forward_rule.keep_filled(order.backline, spare)
  if order.phase == "fight" then
    rearm.load_up(order, each, more)
  end
  return nil
end

-- Why the fight of the units `near` is lost beside `count` turrets `turret` of the backline, or nil and the
-- rounds they fire.
local function lost_with(group, parts, evo, near, turret, count)
  if count < backline_rule.MIN_TURRETS then
    return string.format("%d turret(s) of its backline, at least %d", count, backline_rule.MIN_TURRETS)
  end
  local beside = { count = count, turret = turret, on_turret = units_judge.on_turret(turret) }
  return units_judge.defenders_why(group, parts, evo, beside, near)
end

-- Why the order's fight of `seen` units (`names`: name -> count) is not won now and what a member lacks for
-- it (beyond), or nil; `turrets`: how many its backline has before the fight, when not as planned -- else a
-- line too short for them is made longer while the members hold its turrets.
local function judged_anew(order, seen, names, turrets)
  local group = armed(order)
  if #group == 0 then
    return "unarmed: no member of the order"
  end
  local evo = game.forces.enemy.get_evolution_factor(game.surfaces[order.si])
  local near = near_of(order, seen, names, evo)
  if not order.backline then
    return guns_anew(order, group, evo, near)
  end
  local parts, turret = live_parts(order), tools.turret(group[1].e.force, order.backline.ammo)
  local now = backline_load.now(order, turret, turrets or order.backline.count)
  local count, more = now.count, {}
  local why, rounds = lost_with(group, parts, evo, near, turret, count)
  if why and not turrets then
    local line, lack, need = longer.wanted(order, group, parts, evo, near, turret)
    if not line then
      return lack or why, need
    end
    why, count, rounds, more = nil, line.count, line.rounds, line.more
  end
  if why or (rounds <= now.rounds and not now.empty and next(more) == nil) then
    return why
  end
  local each = math.ceil((rounds - now.inside_rounds) / (count - now.inside) / turret.magazine)
  if order.phase ~= "fight" and next(more) then
    return longer.replan(order, count, each)
  end
  return loaded_more(order, group, evo, each, more)
end

function M.beyond(order, seen, names)
  if seen <= M.reckoned(order) then
    return nil
  end
  order.judged, order.needs = order.judged or {}, order.needs or {}
  if order.judged[seen] == nil then
    local area = gathering.nest_area(order.parts, order.x, order.y)
    crowds.near(game.surfaces[order.si], area, order.parts) -- (kept in mind)
    local why, need = judged_anew(order, seen, names)
    order.judged[seen], order.needs[seen] = why or false, need
    order.reckoned = not why and seen or order.reckoned
  end
  return order.judged[seen] or nil, order.needs[seen]
end

function M.now(order)
  return armed(order), game.forces.enemy.get_evolution_factor(game.surfaces[order.si]), fight.units_of(order)
end

function M.lost_beside(order, turrets, units)
  return judged_anew(order, #units, units_judge.counted(units), turrets)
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

function M.beside(cid, group)
  local order = order_of(cid)
  return order and order.defends and group.x and guard_need.standing_at(game.surfaces[order.si], group) or nil
end

function M.refused(cid, group)
  local order = order_of(cid)
  if not order then
    return "no order"
  elseif order.camp then
    local fighters = armed(order, order.phase == "fight" and group or nil)
    return camp_judge.judge(fighters, (roam_members.names_of(group)), 1, M.beside(cid, group))
  end
  local reckoned, seen = M.reckoned(order), #group.units
  local why, need = M.beyond(order, seen, (roam_members.names_of(group)))
  return why and string.format("%d units, it reckoned %d; judged anew: %s", seen, reckoned, why) or nil, need
end

function M.expected(cid, group)
  local order = order_of(cid)
  -- (waiting for its kit it meets none of them: how many rest at the nest is asked once it is judged anew)
  return order ~= nil and (order.short ~= nil or M.refused(cid, group) == nil)
end

function M.paused(cid, group)
  local order = order_of(cid)
  if not order or order.phase == "gather" then
    return false
  end
  return not (group and group.units and M.refused(cid, group))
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

function M.closed_in(group, nums)
  return group.nearest ~= nil and group.nearest.distance < nums.range - 2 * u.ARRIVE
end

-- Whether a unit of `group` is within its own reach of one of the places `at`.
local function in_own_reach(group, at)
  for _, one in ipairs(group.units) do
    for _, body in ipairs(at) do
      if u.distance(one.entity.position, body) <= (one.row.range or 0) + u.ARRIVE then
        return true
      end
    end
  end
  return false
end

function M.strikes(order, group)
  local at = {}
  for member in pairs(order.members) do
    local e = u.body(member)
    at[#at + 1] = e and e.position or nil
  end
  for _, rec in ipairs(order.placed or {}) do
    at[#at + 1] = rec.turret.valid and rec.turret.position or nil
  end
  return in_own_reach(group, at)
end

function M.struck(e)
  local _, nums = arms.armed(e)
  return in_own_reach(threat.read(e, nums and nums.by_name, threat.WATCH), { e.position })
end

function M.lets_rest(cid, e, group)
  return placing(cid) and M.unroused(cid, e, group) and not M.strikes(order_of(cid), group)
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
  return order ~= nil and order.phase == "fight" and fight.lured(order) ~= nil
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

-- Whether the nearest of `group`, all at home, rests in a danger she never closes in on it through.
local function under_a_worm(order, cid, e, group)
  return fight.at_home(order, e, group)
    and flight_way.nest_danger(e, group.nearest.entity.position, M.fighting(cid)) ~= nil
end

function M.passes(cid, e, group)
  return M.fights_nest(cid) and (not M.luring(cid) or under_a_worm(order_of(cid), cid, e, group))
end

function M.round(cid, e, reach)
  local order = order_of(cid)
  if not (order and order.phase == "fight") then
    return nil
  end
  local move = place.round(order, cid, e, reach)
  return move and move.step
end

-- Whether the nest's `order` goes at its structures themselves, a backline armed behind it
-- (nest_fight.rushes): the judge that gave it took the fight with all their units beside those turrets, and
-- its worms' fire, so a member fights them wherever they meet her, down to her reserve -- fled from, they
-- breed on.
local function assaults(order)
  return place.armed(order) and fight.rushes(order)
end

function M.expects(cid, e, group, kit)
  local order = order_of(cid)
  local able = kit ~= nil and not group.immune and e.health >= threat.RESERVE_SHARE * e.max_health
  if not (able and order and order.phase == "fight") then
    return false
  elseif order.camp then
    return M.expected(cid, group)
  elseif group.rounds > kit.rounds or not M.expected(cid, group) then
    return false
  end
  local at_its_place = not order.backline or place.at_backline(order, e)
  return assaults(order) or (at_its_place and withstood(order, group))
end

-- The kind of a move its maker named none for (nest_fight names its own).
local function kind_of(move)
  -- (still: a tree felled on a spot, a turret picked up)
  return move.still and "at work" or move.walk and "walk" or move.step and "step" or "wait"
end

function M.doing(cid, move)
  local order = order_of(cid)
  if not order then
    return "no order"
  end
  local stage = order.phase == "fight" and not order.camp and fight.stage(order) or order.phase
  return stage .. ": " .. (move.kind or kind_of(move))
end

return M

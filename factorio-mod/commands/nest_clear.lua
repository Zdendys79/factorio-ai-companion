-- A nest clearing by the companions together (factorio-ai docs/combat.md 3.5; P28: they destroy the
-- enemies' bases together, as one group, systematically): the controller picks the nest and when
-- (src/rl/clearing.py), the mod judges whether the group is safe there (commands/nest_safety.lua) and
-- carries it out as one errand of each member's combat loop (commands/combat_errand.lua). Why: one
-- companion alone is never sent; the group's guns together clear what one cannot. What:
-- - order(x, y): the nest at (x, y) ordered to every companion (nest_safety.members) when the
--   group is safe there, else why not -- "far: ..." (a member far off the base whose way to the
--   gather point is not safe: no kit made for her), "gun: ...", "arms: ...", "ammo: ...", "unarmed:
--   #cid", "busy: ..." / past its bound "unsafe: ..." (a member not safe: nest_gather.busy),
--   "peaceful", "no nest", "no companion", and the way there judged first (commands/nest_approach.lua:
--   "no gather point: ...", "barred: ...", "gather: ...");
-- - the order's phases (docs/combat.md 3.5): "gather" -- every member walks to one point off the target's
--   danger (commands/nest_gather.lua, nest_arrival.lua); "backline", if the judge planned one -- the turrets
--   set up, filled and repaired there (commands/nest_backline_place.lua, nest_backline_repair.lua) before
--   any unit wakes; "fight" -- each member's move (commands/nest_fight.lua): the units, then the worms, then
--   the spawners, all at the same one. Each phase has a deadline; a member's flight is a pause where a
--   backline or the others hold the order, else it ends it;
-- - how an order ends: "done" (every structure killed, or the camp gone; each picks up her turrets first), or
--   why not: "not gathered (...)", "the backline not placed (...)", "roused: ...", "units: ..." (more than
--   it reckoned with), "way: ...", her flight's cause -- or, a lost fight, "stalemate: ..." with its cause
--   (past its deadline, the backline lost, a member gone: nest_strength.note books what it teaches, as after
--   a flight with nothing killed); the turrets left are booked (commands/nest_turret_left.lua);
-- - step(cid, c, nums): her next move ({walk}, {stand}, {target}, {flee}), nil with no order; on
--   the walk to the gather point a route into a seen structure's keep-off is walked round, with no way
--   round it ends the order ("way: ...": nest_gather.move; that way is asked before the next one);
-- - sweep(): every open order's bounds kept at each look of the loop (combat_loop.tick);
-- - deadline(cid), owns(cid) (the order's structures by unit number: her errand), interrupt(cid, c, why),
--   fled(cid, c, why), expected(cid, group) (the one rule of every step whether she goes on or fetches: the
--   units in her watch no more than the order reckoned with -- a camp's, or the spawners' defenders and the
--   units seen beyond them its judge counted, reckoned at the order and held to its end
--   (order.reckoned: a dead spawner's units still count); more is a flight, never a walk into them, P28),
--   expects(cid, e, group, kit), backed(cid), unroused(cid, e, group) (before the fight, the nest's own
--   units at home -- nest_fight.at_home -- are no threat to flee or stand against: her walk, gather and
--   backline go on; out of her reach, combat_engage_rule.walks_on), luring(cid), round(cid, e, reach),
--   fighting(cid, stepping) (above: the loop reads them as the step's, not as threats to keep off -- on the
--   walk and at the gather point each is a threat like any other);
-- - goes_for(surface, rec): whether the camp of the record `rec` (roam_book) is being cleared by an order, or
--   would be won by one now (the order's own judge; a wound heals first): the step it holds waits for that
--   fight (commands/camp_hold.lua, commands/task_pool.lua), else it is refused;
-- - keep_turrets(cid, turrets): the turrets of her stand ({{turret}...}), its fight over, kept by her open
--   camp's order (false: she has none): she takes them back before she goes on (nest_fight);
-- - an order ended unfinished but by the controller's stop recalls every member (home_recall);
-- - storage.nest_clear[cid] = the group's order {x, y, units, members, phase, gather, turn, left, done,
--   acts, span, deadline, killed, technique, backline, placed, near, reckoned, lesson} (one table,
--   every member's key);
--   storage.nest_cleared = {outcome = done|interrupted, why, need (step_cause.need), x, y, tick, killed}.
--
-- /fac_clear [camp] <x> <y> | stop | status -> {ok, why} | {stopped} | {order, last}
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")
local safety = require("commands.nest_safety")
local ArmsKeep = require("commands.arms_keep")
local combat_log = require("commands.combat_log")
local turrets_left = require("commands.nest_turret_left")
local repair = require("commands.nest_backline_repair")
local gathering = require("commands.nest_gather")
local approach = require("commands.nest_approach")
local roam_book = require("commands.roam_book")
local clear_progress = require("commands.clear_progress")
local place = require("commands.nest_backline_place")
local fight = require("commands.nest_fight")
local reads = require("commands.nest_clear_reads")
local arrival = require("commands.nest_arrival")
local units_judge = require("commands.nest_units_judge")
local crowds = require("commands.nest_crowd")
local recall = require("commands.home_recall")
local strengths = require("commands.nest_strength")
local walks = require("commands.walk")

local M = {}

-- (the loop's reads of the open order: commands/nest_clear_reads.lua)
M.fighting, M.unroused, M.backed, M.luring = reads.fighting, reads.unroused, reads.backed, reads.luring
M.at_nest, M.fights_nest = reads.at_nest, reads.fights_nest
M.lined, M.fought_worm, M.camp_members = reads.lined, reads.fought_worm, reads.camp_members
M.round, M.expects, M.expected = reads.round, reads.expects, reads.expected

local function orders()
  storage.nest_clear = storage.nest_clear or {}
  return storage.nest_clear
end

-- The group's order ended (nest_cleared's `outcome`, `why`, `need`) for every member.
local function finish(order, outcome, why, need)
  storage.nest_cleared = { outcome = outcome, why = why, need = need, x = order.x, y = order.y,
    tick = game.tick, killed = order.killed or 0 }
  if order.camp then
    roam_book.fight(order.si, order.camp, false)
  end
  place.check(order)
  place.book(order)
  local about = string.format("nest=(%.0f,%.0f)", order.x, order.y)
  for cid in pairs(order.members) do
    orders()[cid] = nil
    if outcome ~= "done" and why ~= "stopped" then -- (a stop is the controller's own decision)
      recall.book(cid, string.format("her clearing at (%.0f,%.0f) %s: %s", order.x, order.y, outcome, why))
    end
    local c = storage.companions and storage.companions[cid]
    if c and c.entity and c.entity.valid then
      combat_log.change(cid, c.entity, "clear-" .. outcome, about, why)
    end
  end
end

-- The plan of a clearing of the nest at (x, y), before the judge: {group, surface, members, parts,
-- base, gather, turn} -- or nil and why (no companion, peaceful, no nest); `why` also with the plan
-- when no gather point can be had (nest_approach.site) or no member has a way to it; its ways in
-- plan.ways, the members with none in plan.cannot and their reason in plan.way_why.
function M.plan(x, y)
  local group = safety.members()
  local first = group[1]
  if not first then
    return nil, "no companion"
  end
  local surface = first.e.surface
  if surface.peaceful_mode then
    return nil, "peaceful"
  end
  local members = nest_book.members(surface.index, { x = x, y = y })
  if not members then
    return nil, "no nest"
  end
  local parts = gathering.parts_of(first.e, members)
  local base = first.e.force.get_spawn_position(surface)
  local plan = { group = group, surface = surface, si = surface.index, members = members, parts = parts }
  plan.x, plan.y, plan.base = x, y, base
  local way, why = approach.site(plan, group)
  if not way then
    return plan, why
  end
  plan.ways, plan.cannot, plan.way_why = way.ways, way.cannot, way.why
  return plan, #plan.cannot == #group and plan.way_why or nil
end

-- The run of member `m` along her way `points`.
local function run_of(m, points)
  return walks.way_length(m.e.position, points or {}) / threat.run_speed(m.e)
end

-- The order `order` given to every member of `group` with their ways (`ways`: cid -> waypoints,
-- nest_gather.ways), its fight's span from `seconds` and its gather deadline from the farthest member's run
-- along her way; true. (What its fight takes of them stays theirs till the target is gone: arms_asks.)
local function start(order, group, seconds, about, ways)
  local run = 0
  order.ways = {}
  for _, m in ipairs(group) do
    order.members[m.cid] = true
    order.ways[m.cid] = ways[m.cid]
    orders()[m.cid] = order
    run = math.max(run, run_of(m, ways[m.cid]))
    combat_log.change(m.cid, m.e, "clear", about, "ordered")
  end
  order.span = math.ceil(threat.ENGAGE_SLACK * seconds * 60)
  order.started, order.deadline = game.tick, game.tick + math.ceil(threat.WALK_SLACK * run)
  return true
end

-- The unit numbers of the structures `parts`, as a set.
local function units_of(parts)
  local units = {}
  for _, rec in ipairs(parts) do
    units[rec.unit] = true
  end
  return units
end

function M.order(x, y)
  local plan, refused = M.plan(x, y)
  if refused or not plan then
    return nil, approach.refused(plan, refused) -- (before the judge: no kit for one who cannot come)
  end
  local parts, gather = plan.parts, plan.gather
  local area = gathering.nest_area(parts, x, y)
  local busy = gathering.busy(plan.group, area)
  if busy then
    return nil, busy -- (it waits until every member is safe)
  end
  local evo = game.forces.enemy.get_evolution_factor(plan.surface)
  local party, seconds, technique, backline = gathering.party(plan.group, plan.ways, plan.cannot,
    plan.way_why, function(group)
      return safety.judge(group, parts, evo, gather, area)
    end)
  ArmsKeep.note_asks({ units = units_of(plan.members) }, plan.group)
  if not party then
    return nil, approach.refused(plan, seconds), technique -- (its third value: what a member lacks)
  end
  local order = { x = x, y = y, units = units_of(parts), members = {}, phase = "gather", gather = gather,
    left = #parts }
  order.technique, order.si, order.parts, order.base = technique, plan.si, parts, plan.base
  order.backline, order.turn = backline, plan.turn
  local barred = approach.onward(order, party.group)
  if barred then
    return nil, barred
  end
  -- (made now, held to the order's end)
  local near = crowds.near(plan.surface, area)
  near.whole = strengths.won(evo, plan.surface, area)
  order.near, order.reckoned = near, units_judge.fought(parts, near)
  order.in_parts = units_judge.in_parts(parts, near)
  order.evo = evo
  order.lesson = strengths.lesson(order, party.group, evo, near, backline and backline.count or 0)
  order.dry = safety.dry(party.group, parts, evo, backline)
  order.placed = turrets_left.adopt(order.units) -- (an earlier order's turrets on this nest)
  place.adopted(order)
  local about = string.format("nest=(%.0f,%.0f) parts=%d", x, y, #parts)
  local technique_seconds = technique and technique.seconds or 0 -- (a nest with no worm: none)
  return start(order, party.group, seconds + technique_seconds, about, party.ways)
end

-- Why `camp` (a row of roam_book.camps) on `surface` is no camp's order, or nil: a seen nest lies in its
-- danger (its units stand under the nest's worms: a camp's stands cannot reach them).
local function in_nest(surface, camp)
  local nest = nest_book.within(surface.index, camp, function()
    return camp.radius
  end, camp.radius)
  local why = "the camp lies in the nest of %s at (%.0f,%.0f): cleared as that nest"
  return nest and string.format(why, nest.name, nest.x, nest.y) or nil
end

function M.goes_for(surface, rec)
  local camp = roam_book.camp_of(roam_book.id_of(rec))
  if not camp then
    return false -- (a group on its way or fled from is no camp: nobody goes to clear it)
  elseif rec.fought then
    return true
  elseif in_nest(surface, camp) then
    return false
  end
  local why = safety.judge_camp(safety.members(), strengths.names(camp, camp.names))
  return why == nil or why:sub(1, 5) == "busy:"
end

-- The clearing of the camp holding (x, y) (roam_book: a group fled from again and again on one
-- place) by every companion together, the units of every camp her walk and fight will see
-- (roam_book.met_on) judged against their guns and ammo (nest_safety.judge_camp); true, or nil and
-- why not -- never a camp with a seen nest in its danger (in_nest).
function M.order_camp(x, y)
  local group = safety.members()
  local first = group[1]
  if not first then
    return nil, "no companion"
  end
  local surface = first.e.surface
  local camp = roam_book.camp_at(surface.index, { x = x, y = y })
  if surface.peaceful_mode or not camp then
    return nil, surface.peaceful_mode and "peaceful" or "no camp"
  end
  local inside = in_nest(surface, camp)
  if inside then
    return nil, inside
  end
  local busy = gathering.busy(group, camp)
  if busy then
    return nil, busy -- (it waits until every member is safe)
  end
  local order = { x = camp.x, y = camp.y, units = {}, members = {}, phase = "gather", left = 0, parts = {} }
  order.si, order.base = surface.index, first.e.force.get_spawn_position(surface)
  order.camp = { id = roam_book.id_of(camp), x = camp.x, y = camp.y, radius = camp.radius }
  local way, barred = approach.site(order, group)
  if not way then
    return nil, barred
  end
  local names, count = roam_book.met_on(surface.index, order.gather, camp) -- (what her look will count)
  local proved = strengths.names(order.camp, names)
  -- (`need`: what a member lacks, or the plan of the fight they win)
  local coming, seconds, need = gathering.party(group, way.ways, way.cannot, way.why, function(members)
    return safety.judge_camp(members, proved)
  end)
  ArmsKeep.note_asks({ camp = order.camp.id }, group)
  if not coming then
    return nil, seconds, need
  end
  order.camp.units = count
  order.lesson = strengths.lesson(order, group, 0, { live = count, booked = 0, names = names }, need.turrets)
  local about = string.format("camp=(%.0f,%.0f) units=%d", camp.x, camp.y, count)
  roam_book.fight(surface.index, order.camp, true)
  -- (its fight begins with her walk from the gather point to its centre: nest_fight camp_move)
  local walk = u.distance(order.gather, camp) / (threat.run_speed(first.e) * 60)
  return start(order, coming.group, seconds + walk, about, coming.ways)
end

function M.owns(cid)
  local order = storage.nest_clear and storage.nest_clear[cid]
  return order and order.units or nil
end

function M.deadline(cid)
  local order = storage.nest_clear and storage.nest_clear[cid]
  return order and order.deadline
end

function M.interrupt(cid, _c, why, need)
  local order = orders()[cid]
  if order then
    finish(order, "interrupted", why, need)
  end
end

-- Why a flight `why` from `group` ends the order while its backline is placed and what she lacks, or nil.
local function roused(order, cid, c, why, group)
  local units, p = group and group.units and #group.units or 0, c.entity.position
  if not (order and order.phase == "backline" and units > 0) then
    return nil
  end
  local over, need = reads.overrun(order)
  return over or string.format("roused: %s -- %d unit(s) came at #%d at (%.0f,%.0f) before the backline "
    .. "stood armed", why, units, cid, p.x, p.y), need
end

-- The order gathers at `point` from now on (`why`: what moved it there), every member's way led to it;
-- one with none ends the order. (The gather deadline stands: a nearer point renews no bound, B2.)
local function gather_at(order, cid, c, point, why)
  order.gather = point
  local no_way, stuck = gathering.reroute(order, safety.members())
  if no_way then
    approach.note(order, stuck.cid, stuck.e, true, no_way)
    return M.interrupt(cid, c, why .. ": " .. no_way)
  end
  local about = string.format("nest=(%.0f,%.0f) gather=(%.0f,%.0f)", order.x, order.y, point.x, point.y)
  combat_log.change(cid, c.entity, "clear", about, why)
end

-- Her walk to the gather point ended too far off it to be together with the others there: the order
-- gathers where she stands, ground a walk ends on -- moved so once (`walked`): a walk that ends off that
-- place too ends the order.
local function gather_where_she_stands(order, cid, c)
  local p, gather = c.entity.position, order.gather
  local why = string.format("her walk to (%.0f,%.0f) ended %.0f tiles off it", gather.x, gather.y,
    u.distance(p, gather))
  if gather.walked then
    return finish(order, "interrupted", why)
  end
  gather_at(order, cid, c, { x = p.x, y = p.y, walked = true }, why .. "; the gather point moved there")
end

-- A gather phase's flight from the nest's own units (module header): the gather point moved back
-- toward the base, else the order ended -- a camp's, its units at the base, goes on (module header).
local function gather_back(order, cid, c, why, group)
  order.back = (order.back or 0) + threat.WATCH
  local point = gathering.order_point(order, c.entity)
  if not point and order.camp and not reads.together(order, group) then
    return combat_log.change(cid, c.entity, "clear", "camp gather", why .. ": the others are not here yet")
  elseif not point and order.camp then -- (a camp at the base: its units came, the fight judged starts)
    strengths.begin(order)
    return combat_log.change(cid, c.entity, "clear", "camp fight", why .. ": no point farther back")
  elseif not point then
    return M.interrupt(cid, c, why .. "; no gather point farther back")
  end
  gather_at(order, cid, c, point, why .. "; the gather point moved back")
end

-- The units of `group` a member of the camp's `order` fled that stand in the camp: its own from then on.
local function join_camp(order, group)
  if order and order.camp and group and group.units then
    roam_book.joined(order.camp.id, group)
  end
end

-- A flight off `order`'s `own` units that ends it with nothing gained is a fight lost: the head of its reason
-- when nothing is left to try -- else it is a flight, whose remedy is her healing. (A camp's killed units are
-- a gain; a nest's come again: its fallen structures and its technique's acts alone are one.)
local function lost_to(order, own)
  local gained = order and (order.camp and clear_progress.fallen(order) or order.done or 0)
  local head = own and gained == 0 and strengths.note(order)
  return head == strengths.SPENT_HEAD and head or ""
end

function M.fled(cid, c, why, group)
  local order = orders()[cid]
  join_camp(order, group)
  local woke, need = roused(order, cid, c, why, group)
  local paused = not woke and reads.paused(cid, group)
  woke = woke or (paused and clear_progress.too_strong(order, cid, why)) or nil
  if paused and not woke then
    -- (the backline's method: a flight to its turrets is a pause, its bound the order's deadline)
    local about = string.format("nest=(%.0f,%.0f)", order.x, order.y)
    combat_log.change(cid, c.entity, "clear", about, why .. ": a pause, the order goes on")
    return
  end
  local own = order and order.parts and gathering.its_units(order, group)
  if woke or not (own and order.phase == "gather") then
    if not woke then
      woke, need = reads.flight_why(cid, why, group, own)
      woke = lost_to(order, own) .. woke
    end
    M.interrupt(cid, c, woke, need)
    return
  end
  gather_back(order, cid, c, why, group)
end

function M.keep_turrets(cid, turrets)
  local order = orders()[cid]
  if not (order and order.camp) then
    return false
  end
  order.placed = order.placed or {}
  for _, rec in ipairs(turrets) do
    order.placed[#order.placed + 1] = { turret = rec.turret, placer = cid }
  end
  return true
end

-- The members' characters, or nil when one is gone.
local function bodies(order)
  local out = {}
  for cid in pairs(order.members) do
    local c = storage.companions and storage.companions[cid]
    if not (c and c.entity and c.entity.valid) then
      return nil
    end
    out[#out + 1] = c.entity
  end
  return out
end

-- The backline phase settled (module header): more units than it reckoned end it (overrun);
-- its turrets placed, armed and repaired, the fight begins (past its deadline with a repair
-- left: the fight too, between its rounds); past its deadline with a turret not placed or not
-- armed the order ends. The members, or nil once ended.
local function backline_settled(order, members)
  local over, need = reads.overrun(order) -- (won with more magazines: its turrets take them, and the time)
  if over then
    finish(order, "interrupted", over, need)
    return nil
  end
  local late, unready = game.tick > order.deadline, place.unready(order)
  if not unready and (late or not repair.pending(order)) then
    strengths.begin(order)
  elseif late and unready then
    finish(order, "interrupted", unready)
    return nil
  end
  return members
end

-- The gather over: the backline's phase ("backline", its deadline nest_backline_place.deadline) with one
-- planned, else the fight. The members, or nil once ended.
local function gather_over(order, members)
  if not order.backline then
    strengths.begin(order)
    return members
  end
  order.phase, order.deadline = "backline", place.deadline(order, members[1])
  return backline_settled(order, members)
end

-- The fight phase's bounds kept: the order done, its backline lost, more units than it reckoned
-- or a stalemate ends it; else the members.
local function fought(order, members)
  local left, killed
  strengths.look(order)
  clear_progress.rests(order, fight.heals(order))
  if order.camp and roam_book.cleared(game.surfaces[order.si], order.camp) then
    finish(order, "done", "the camp is gone")
    return nil
  elseif order.camp then
    left, killed = clear_progress.camp(order)
  else
    left = fight.left(order)
    killed = #order.parts - left
  end
  if left == 0 and not order.camp and not place.pending(order) then
    finish(order, "done", "every structure killed")
    return nil
  end
  if order.backline and fight.stage(order) == "units" and not place.armed(order) then
    -- (no armed turret while units live: no refuge)
    finish(order, "interrupted", strengths.note(order) .. "backline lost")
    return nil
  end
  local over, need = reads.overrun(order)
  if over then
    finish(order, "interrupted", over, need)
    return nil
  end
  clear_progress.renewed(order, left, killed)
  if game.tick > order.deadline then
    finish(order, "interrupted", strengths.note(order) .. "its fight ran past its deadline")
    return nil
  end
  return members
end

-- The order's phase moved on and its bounds kept (module header): its members' characters, or
-- nil when it ended -- a member gone, every structure killed, or past its deadline.
local function settle(order)
  local members = bodies(order)
  if not members then
    finish(order, "interrupted", strengths.note(order) .. "a member is gone")
    return nil
  end
  local called = clear_progress.base_hit(order) or clear_progress.away(order, members)
  if called then
    finish(order, "interrupted", called)
    return nil
  end
  if order.phase == "gather" then
    if arrival.gathered(order) then
      return gather_over(order, members)
    elseif game.tick > order.deadline then
      finish(order, "interrupted", arrival.ungathered(order))
      return nil
    end
    return members
  end
  if order.phase == "backline" then
    return backline_settled(order, members)
  end
  return fought(order, members)
end

-- Her move while the order gathers (nest_gather.move); nil once it ended.
local function gather_step(order, cid, c)
  local move, refused, rests = gathering.move(cid, c.entity, order)
  if refused then
    approach.note(order, cid, c.entity, rests, refused)
    finish(order, "interrupted", refused)
  elseif move.stand and not arrival.note(order, cid, c.entity) then
    gather_where_she_stands(order, cid, c)
  end
  return orders()[cid] and move or nil
end

function M.step(cid, c, nums)
  local order = orders()[cid]
  if not (order and settle(order)) then
    return nil
  end
  if not nums then
    finish(order, "interrupted", strengths.note(order, true) .. "unarmed: #" .. cid)
    return nil
  end
  if order.phase == "gather" then
    return gather_step(order, cid, c)
  end
  local move, why
  if order.phase == "backline" then
    move, why = place.place_move(order, cid, c.entity, false)
    move = move == nil and repair.move(order, cid, c.entity, repair.damaged(order, c.entity)) or move
    move = move == nil and { walk = order.backline.home } or move
  else
    move, why = fight.move(order, cid, c.entity, nums)
  end
  if move == false then
    finish(order, "interrupted", why)
    return nil
  end
  return move
end

-- Every open order's bounds kept at each look of the loop, whether or not a member reaches her
-- errand (an engagement or a defence comes first in her loop).
function M.sweep()
  turrets_left.sweep()
  local seen = {}
  for _, order in pairs(orders()) do
    if not seen[order] then
      seen[order] = true
      settle(order)
    end
  end
end

commands.add_command("fac_clear", nil, function(cmd)
  u.safe_command(function()
    local w = u.words(cmd.parameter)
    local _, order = next(orders())
    if w[1] == "stop" then
      if order then
        finish(order, "interrupted", "stopped")
      end
      u.json_response({ stopped = true })
      return
    end
    if w[1] == "status" then
      local open = order
        and { x = order.x, y = order.y, left = order.left, phase = order.phase, deadline = order.deadline }
      u.json_response({ order = open, last = storage.nest_cleared })
      return
    end
    local camp = w[1] == "camp"
    local x, y = tonumber(w[camp and 2 or 1]), tonumber(w[camp and 3 or 2])
    if not (x and y) then
      u.json_response({ error = "usage: /fac_clear [camp] <x> <y> | stop | status" })
      return
    end
    if order then
      u.json_response({ ok = false, why = "an order is open" })
      return
    end
    local ok, why, need = (camp and M.order_camp or M.order)(x, y)
    u.json_response({ ok = ok == true, why = why, need = need })
  end)
end)

return M

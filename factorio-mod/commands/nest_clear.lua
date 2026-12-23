-- A nest clearing by the companions together (factorio-ai docs/combat.md 3.5; P28: the companions
-- destroy the enemies' bases together, as one group, systematically): the controller picks the
-- nest and when (src/rl/clearing.py), the mod judges whether the group is safe there
-- (commands/nest_safety.lua) and carries it out as one errand of each member's combat loop
-- (commands/combat_errand.lua). Why: one companion alone is never sent; the group's guns together
-- clear what one cannot. What:
-- - order(x, y): the nest at (x, y) ordered to every companion (nest_safety.members) when the
--   group is safe there, else why not -- "far: ..." (a member far off the base whose way to the
--   gather point is not safe: no kit made for her), "gun: ...", "arms: ...", "ammo: ...", "unarmed:
--   #cid", "busy: ..." / past its bound "unsafe: ..." (a member not safe: nest_gather.busy),
--   "peaceful", "no nest", "no companion", "no gather point: ...";
-- - the order's phases: "gather" -- every member walks to the gather point (its fight's parts'
--   keep-off, combat_threat.structure_reach, off their box, on the side of the base, out of every
--   seen structure's keep-off); once every one stands within her walk's arrival (u.ARRIVE) of it,
--   none in flight -- or a camp's units came at a member with no gather point farther back (a camp
--   on the base's ground: the fight its judge counted) --, "backline" when the judge planned one
--   (commands/nest_backline.lua), else "fight"; past the gather deadline (WALK_SLACK x the
--   farthest member's run) it ends "not gathered (companion C N tiles off; ...)" (ungathered);
--   "backline" -- each member places her spots' turrets, filled at once
--   (commands/nest_backline_place.lua), and waits at its home; every turret placed and every
--   damaged one repaired (commands/nest_backline_repair.lua; a repair left at the deadline goes on
--   between the fight's rounds): "fight"; past its deadline (nest_backline_place.deadline: the
--   placers' run, felling, setting and filling at every spot, by WALK_SLACK) it ends "the backline
--   not placed"; "fight" -- each member's move
--   (commands/nest_fight.lua): the units first, lured to the backline (`luring(cid)`: her combat
--   loop walks on past them out of her reach, then shoots and flees to the turrets, and at the
--   backline she runs round its home: `round(cid, e, reach)`), then the worms by their technique, then
--   the spawners, every member at the same one; with a backline a flight in the fight phase, and
--   one from no unit (a worm's reach) in the backline phase, is a pause, the order goes on
--   (`fled`); a flight from units while it is placed ends it "roused: ..." (P28: every turret
--   stands loaded before any unit wakes); without one (the group's guns alone) it ends the order;
--   while it gathers, a member's flight from the nest's own units -- met within her watch of its
--   danger -- is hers alone and moves the gather point back toward the base by her watch (never
--   beyond the base: none left ends the order), its deadline unchanged (the gather phase's one
--   bound); a flight from anything else then ends the order with that cause (a group met on its way is booked
--   as any group fled from: a camp only by its knot's judge, combat_still); the units the order reckoned with
--   (`expects`: the spawners' defenders and the units seen beyond them, reckoned at the order -- a spawner
--   killed leaves its units in the fight --; never against units her ammo cannot hurt) are the fight's
--   expected one -- once fighting (never on the walk; with a backline only at its home, place.at_backline:
--   the run back a flight), a member above the reserve engages up to that many units, never flees them as
--   outnumbered; `backed(cid)` her order's backline's home once it stands armed (place.armed: her flights'
--   refuge; none placed is no refuge), else nil; `lined(cid)` whether her order has a backline at all (its
--   turrets kept for it: no stand of her own, combat_stand); `fighting(cid, stepping)` the order's spawners
--   while it places its backline (its arc stands inside their danger) or fights (her engagement may close in
--   on its units in the nest's danger only then) -- of its worms only those her technique's own step stands
--   in (`stepping`: her errand's step, and her last move a worm technique's: order.technique_step [cid]) --
--   its target and each worm whose range covers the step's stand, the fire the judge counted
--   (nest_technique); every other live worm's keep-off holds; the order's deadline (ENGAGE_SLACK x the
--   judge's seconds of the fight and its technique) moved on by each step -- a kill or a planned technique
--   act -- to that step's share of it for every step left (commands/clear_progress.lua), past it it ends
--   "stalemate" (the fight it measured booked for the next judge: nest_safety.note_stalemate); a member gone
--   ends it, and so does its backline lost -- no armed turret of it while units live ("backline lost") -- and
--   more units in the nest's area than it reckoned with ("units: ...": `expected`, she leaves); every
--   structure killed, each member picks up her turrets before the order ends "done" (an order ending earlier
--   books them for a pick-up of their own or a later order on the nest: commands/nest_turret_left .lua; a
--   member under the reserve flees before any pick-up);
-- - step(cid, c, nums): her next move ({walk}, {stand}, {target}, {flee}), nil with no order; on
--   the walk to the gather point a route into a seen structure's keep-off is walked round, with
--   no way round it ends the order ("way: ...": nest_gather.move);
-- - sweep(): every open order's bounds kept at each look of the loop (combat_loop.tick), whether or
--   not a member reaches her errand; migrate(): what an older version saved in another shape
--   dropped (on_configuration_changed and every sweep);
-- - deadline(cid), owns(cid) (the order's structures by unit number: her errand), interrupt(cid,
--   c, why), fled(cid, c, why), expected(cid, group) (the one rule of every step whether she goes
--   on or fetches: the units in her watch no more than the order reckoned with -- a camp's, or
--   the spawners' defenders and the units seen beyond them its backline was sized for, reckoned
--   at the order and held to its end (order.reckoned: a dead spawner's units still count); more
--   is a flight, never a walk into them, P28), expects(cid, e, group, kit), backed(cid),
--   unroused(cid, e, group) (before the fight, the nest's own units at home -- nest_fight.at_home
--   -- are no threat to flee or stand against: her walk, gather and backline go on; out of her
--   reach, combat_engage_rule.walks_on), luring(cid), round(cid, e, reach), fighting(cid,
--   stepping) (above: the loop reads them as the step's, not as threats to keep off -- on the walk
--   and at the gather point each is a threat like any other);
-- - an order ended unfinished but by the controller's stop recalls every member (home_recall);
-- - storage.nest_clear[cid] = the group's order {x, y, units, members, phase, gather, left, done,
--   acts, span, deadline, killed, technique, backline, placed, reckoned} (one table, every
--   member's key); storage.nest_cleared = {outcome = done|interrupted, why, x, y, tick, killed}
--   (the last order's end; killed: what it killed).
--
-- /fac_clear <x> <y> | stop | status -> {ok, why} | {stopped} | {order, last}
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")
local safety = require("commands.nest_safety")
local ArmsKeep = require("commands.arms_keep")
local combat_log = require("commands.combat_log")
local turrets_left = require("commands.nest_turret_left")
local repair = require("commands.nest_backline_repair")
local gathering = require("commands.nest_gather")
local roam_book = require("commands.roam_book")
local clear_progress = require("commands.clear_progress")
local place = require("commands.nest_backline_place")
local fight = require("commands.nest_fight")
local reads = require("commands.nest_clear_reads")
local still_line = require("commands.combat_still_line")
local recall = require("commands.home_recall")

local M = {}

-- (the loop's reads of the open order: commands/nest_clear_reads.lua)
M.fighting, M.unroused, M.backed, M.luring = reads.fighting, reads.unroused, reads.backed, reads.luring
M.lined, M.fought_worm, M.camp_members = reads.lined, reads.fought_worm, reads.camp_members
M.round, M.expects, M.expected = reads.round, reads.expects, reads.expected

local function orders()
  storage.nest_clear = storage.nest_clear or {}
  return storage.nest_clear
end

-- Whether `order` has the shape this version writes (an order saved by an older one has not).
local function current(order)
  return type(order) == "table" and type(order.members) == "table" and order.phase ~= nil
end

-- The group's order `order` ended (`outcome`, `why`) for every member, their clearing keeps dropped.
local function finish(order, outcome, why)
  storage.nest_cleared =
    { outcome = outcome, why = why, x = order.x, y = order.y, tick = game.tick, killed = order.killed or 0 }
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
      ArmsKeep.for_clearing(c, nil)
      ArmsKeep.for_items(c, nil)
      combat_log.change(cid, c.entity, "clear-" .. outcome, about, why)
    end
  end
end

-- The plan of a clearing of the nest at (x, y), before the judge: {group, surface, members, parts,
-- base, gather} -- or nil and why (no companion, peaceful, no nest, no gather point); `why` also
-- the walk refusal when no member has a way (nest_gather.ways) with the plan; its ways in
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
  -- (a structure of another nest whose reach covers this one's fight is fought and judged too)
  local parts = nest_book.fight_parts(surface.index, members, function(rec)
    return threat.structure_reach(rec.name, first.e)
  end, threat.widest_reach(first.e))
  local base = first.e.force.get_spawn_position(surface)
  local plan = { group = group, surface = surface, members = members, parts = parts, base = base }
  plan.gather = gathering.point(surface.index, parts, base, nil, first.e)
  if not plan.gather then
    local why = "no gather point: every point toward the base, no farther from it than the nest, is in danger"
    return plan, why
  end
  local walk = gathering.gather_walk({ x = x, y = y }, parts) -- (its own units not in its way)
  plan.ways, plan.cannot, plan.way_why = gathering.ways(group, base, plan.gather, walk)
  return plan, #plan.cannot == #group and plan.way_why or nil
end

-- The run of member `m` along her way `points` (from where she stands).
local function run_of(m, points)
  local length, from = 0, m.e.position
  for _, p in ipairs(points or { m.e.position }) do
    length, from = length + u.distance(from, p), p
  end
  return length / threat.run_speed(m.e)
end

-- The order `order` given to every member of `group` (their clearing keeps dropped) with their
-- ways (`ways`: cid -> waypoints, nest_gather.ways), its fight's span from `seconds` and its
-- gather deadline from the farthest member's run along her way; true.
local function start(order, group, seconds, about, ways)
  local run = 0
  order.ways = {}
  for _, m in ipairs(group) do
    order.members[m.cid] = true
    order.ways[m.cid] = ways[m.cid]
    orders()[m.cid] = order
    ArmsKeep.for_clearing(m.c, nil)
    ArmsKeep.for_items(m.c, nil)
    run = math.max(run, run_of(m, ways[m.cid]))
    combat_log.change(m.cid, m.e, "clear", about, "ordered")
  end
  order.span = math.ceil(threat.ENGAGE_SLACK * seconds * 60)
  order.started, order.deadline = game.tick, game.tick + math.ceil(threat.WALK_SLACK * run)
  return true
end

function M.order(x, y)
  local plan, refused = M.plan(x, y)
  if refused or not plan then
    return nil, refused -- (before the judge: no kit is made for a member who cannot come)
  end
  local surface, parts, gather, base = plan.surface, plan.parts, plan.gather, plan.base
  local area = gathering.nest_area(parts, x, y)
  local busy = gathering.busy(plan.group, area)
  if busy then
    return nil, busy -- (it waits until every member is safe)
  end
  local evo = game.forces.enemy.get_evolution_factor(surface)
  local party, seconds, technique, backline = gathering.party(plan.group, plan.ways, plan.cannot,
    plan.way_why, function(group)
      return safety.judge(group, parts, evo, gather, area)
    end)
  if not party then
    return nil, seconds
  end
  local order = { x = x, y = y, units = {}, members = {}, phase = "gather", gather = gather, left = #parts }
  order.technique, order.si, order.parts, order.base = technique, surface.index, parts, base
  order.backline = backline
  order.arms = safety.arms_of(party.group, technique) -- (what a stalemate was fought with)
  for _, rec in ipairs(parts) do
    order.units[rec.unit] = true
  end
  order.reckoned = reads.reckoned(order) -- (made now, held to the order's end)
  order.placed = turrets_left.adopt(order.units) -- (an earlier order's turrets on this nest)
  place.adopted(order)
  local about = string.format("nest=(%.0f,%.0f) parts=%d", x, y, #parts)
  local technique_seconds = technique and technique.seconds or 0 -- (a nest with no worm: none)
  return start(order, party.group, seconds + technique_seconds, about, party.ways)
end

-- The clearing of the camp holding (x, y) (roam_book: a group fled from again and again on one
-- place) by every companion together, the units of every camp her walk and fight will see
-- (roam_book.met_on) judged against their guns and ammo (nest_safety.judge_camp); true, or nil and
-- why not -- never a camp with a seen nest in its danger (P28: cleared from its backline).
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
  local nest = nest_book.within(surface.index, camp, function()
    return camp.radius
  end, camp.radius)
  if nest then -- (its units stand under the nest's worms: a camp's stands cannot reach them)
    local why = "the camp lies in the nest of %s at (%.0f,%.0f): cleared as that nest, with its backline"
    return nil, string.format(why, nest.name, nest.x, nest.y)
  end
  local busy = gathering.busy(group, camp)
  if busy then
    return nil, busy -- (it waits until every member is safe)
  end
  local base = first.e.force.get_spawn_position(surface)
  local gather = gathering.camp_point(surface.index, camp, base, nil, first.e)
  if not gather then
    return nil, "no gather point: every point toward the base is in danger"
  end
  local ways, cannot, way_why = gathering.ways(group, base, gather, gathering.gather_walk(camp))
  local names, count = roam_book.met_on(surface.index, gather, camp) -- (what her look will count)
  local coming, seconds = gathering.party(group, ways, cannot, way_why, function(members)
    return safety.judge_camp(members, names)
  end)
  if not coming then
    return nil, seconds
  end
  local order = { x = camp.x, y = camp.y, units = {}, members = {}, phase = "gather", gather = gather }
  order.left, order.si, order.parts, order.base = 0, surface.index, {}, base
  order.camp = { id = roam_book.id_of(camp), x = camp.x, y = camp.y, radius = camp.radius, units = count }
  local about = string.format("camp=(%.0f,%.0f) units=%d", camp.x, camp.y, count)
  roam_book.fight(surface.index, order.camp, true)
  -- (its fight begins with her walk from the gather point to its centre: nest_fight camp_move)
  local walk = u.distance(gather, camp) / (threat.run_speed(first.e) * 60)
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

function M.interrupt(cid, _c, why)
  local order = orders()[cid]
  if order and current(order) then
    finish(order, "interrupted", why)
  end
end

-- Why a flight `why` from `group` ends the order while its backline is placed (module header:
-- more units than it reckoned named first), or nil.
local function roused(order, cid, c, why, group)
  local units, p = group and group.units and #group.units or 0, c.entity.position
  return order and current(order) and order.phase == "backline" and units > 0 and (reads.overrun(order)
    or string.format("roused: %s -- %d unit(s) came at #%d at (%.0f,%.0f) before the backline "
    .. "stood armed", why, units, cid, p.x, p.y)) or nil
end

-- A gather phase's flight from the nest's own units (module header): the gather point moved back
-- toward the base, else the order ended.
local function gather_back(order, cid, c, why)
  order.back = (order.back or 0) + threat.WATCH
  local point = gathering.order_point(order, c.entity)
  if not point and order.camp then -- (a camp at the base: its units came, the fight judged starts)
    gathering.fight_now(order)
    return combat_log.change(cid, c.entity, "clear", "camp fight", why .. ": no point farther back")
  elseif not point then
    M.interrupt(cid, c, why .. "; no gather point farther back")
    return
  end
  order.gather = point -- (the gather deadline stands: a nearer point renews no bound, B2)
  local no_way = gathering.reroute(order, safety.members())
  if no_way then
    M.interrupt(cid, c, why .. "; the gather point moved back: " .. no_way)
    return
  end
  local about = string.format("nest=(%.0f,%.0f) gather=(%.0f,%.0f)", order.x, order.y, point.x, point.y)
  combat_log.change(cid, c.entity, "clear", about, why .. ": the gather point moved back")
end

function M.fled(cid, c, why, group)
  local order = orders()[cid]
  local woke = roused(order, cid, c, why, group)
  if not woke and reads.paused(cid, group) then
    -- (the backline's method: a flight to its turrets is a pause, its bound the order's deadline)
    local about = string.format("nest=(%.0f,%.0f)", order.x, order.y)
    combat_log.change(cid, c.entity, "clear", about, why .. ": a pause, the order goes on")
    return
  end
  local own = order and order.parts and gathering.its_units(order, group)
  if woke or not (own and current(order) and order.phase == "gather") then
    M.interrupt(cid, c, woke or reads.flight_why(cid, why, group, own))
    return
  end
  gather_back(order, cid, c, why)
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

-- Whether every member stands at the gather point, none of them in flight.
local function gathered(order)
  for cid in pairs(order.members) do
    local body = storage.companions[cid].entity
    local rec = storage.combat_loop and storage.combat_loop[cid]
    if u.distance(body.position, order.gather) > u.ARRIVE or (rec and rec.state == "flee") then
      return false
    end
  end
  return true
end

-- Why the gather is not over at its deadline: "not gathered (companion C N tiles off; ...)" --
-- each member's distance from the gather point, in cid order, "fleeing" for one in flight, else
-- her walk's state when short of it (combat_still_line.walk_of): what held a walk too slow.
local function ungathered(order)
  local cids = {}
  for cid in pairs(order.members) do
    cids[#cids + 1] = cid
  end
  table.sort(cids)
  for i, cid in ipairs(cids) do
    local body = storage.companions[cid].entity
    local rec = storage.combat_loop and storage.combat_loop[cid]
    local fleeing = rec and rec.state == "flee" and ", fleeing" or ""
    local off = u.distance(body.position, order.gather)
    local walk = off > u.ARRIVE and fleeing == "" and ", " .. still_line.walk_of(cid) or ""
    cids[i] = string.format("companion %d %.0f tiles off%s%s", cid, off, fleeing, walk)
  end
  return "not gathered (" .. table.concat(cids, "; ") .. ")"
end

-- The gather over: the backline placed first ("backline", its deadline nest_backline_place
-- .deadline), else the fight.
local function to_backline(order, members)
  if not order.backline or (not place.unready(order) and not repair.pending(order)) then
    gathering.fight_now(order)
    return
  end
  order.phase, order.deadline = "backline", place.deadline(order, members[1])
end

-- The backline phase settled (module header): more units than it reckoned end it (overrun);
-- its turrets placed, armed and repaired, the fight begins (past its deadline with a repair
-- left: the fight too, between its rounds); past its deadline with a turret not placed or not
-- armed the order ends. The members, or nil once ended.
local function backline_settled(order, members)
  local late, unready, over = game.tick > order.deadline, place.unready(order), reads.overrun(order)
  if over then
    finish(order, "interrupted", over)
    return nil
  elseif not unready and (late or not repair.pending(order)) then
    gathering.fight_now(order)
  elseif late and unready then
    finish(order, "interrupted", unready)
    return nil
  end
  return members
end

-- The fight phase's bounds kept: the order done, its backline lost, more units than it reckoned
-- or a stalemate ends it; else
-- the members.
local function fought(order, members)
  local left, killed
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
    finish(order, "interrupted", "backline lost") -- (no armed turret while units live: no refuge)
    return nil
  end
  local over = reads.overrun(order)
  if over then
    finish(order, "interrupted", over)
    return nil
  end
  clear_progress.renewed(order, left, killed)
  if game.tick > order.deadline then
    safety.note_stalemate(order, left) -- (the next judge counts the fight it measured)
    finish(order, "interrupted", "stalemate")
    return nil
  end
  return members
end

-- The order's phase moved on and its bounds kept (module header): its members' characters, or
-- nil when it ended -- a member gone, every structure killed, or past its deadline.
local function settle(order)
  local members = bodies(order)
  if not members then
    finish(order, "interrupted", "a member is gone")
    return nil
  end
  local called = clear_progress.base_hit(order) or clear_progress.away(order, members)
  if called then
    finish(order, "interrupted", called)
    return nil
  end
  if order.phase == "gather" then
    if gathered(order) then
      to_backline(order, members)
    elseif game.tick > order.deadline then
      finish(order, "interrupted", ungathered(order))
      return nil
    end
    return members
  end
  if order.phase == "backline" then
    return backline_settled(order, members)
  end
  return fought(order, members)
end

function M.step(cid, c, nums)
  local order = orders()[cid]
  if not (order and settle(order)) then
    return nil
  end
  if not nums then
    finish(order, "interrupted", "unarmed: #" .. cid)
    return nil
  end
  if order.phase == "gather" then
    local move, refused = gathering.move(cid, c.entity, order)
    if refused then
      finish(order, "interrupted", refused)
    end
    return move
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

-- An older version's turret-creep order (its technique "turret", retired: a worm is never fought
-- with static turrets) ended, its turrets given their holder as placer and booked for the next
-- order on the nest, which adopts them into its backline (commands/nest_backline.lua).
local function retire_creep(order)
  for _, rec in ipairs(order.placed or {}) do
    rec.placer = rec.placer or order.technique.holder
  end
  finish(order, "interrupted", "the turret creep is retired")
end

-- What an older version saved and this one cannot carry on, dropped: an order of another shape
-- (each member's keep released) and a last end of another shape; a turret-creep order ended, its
-- turrets kept for the next order (retire_creep); an order it carries on without its start
-- (order.started: clear_progress.away) started now.
function M.migrate()
  local cleared = storage.nest_cleared
  if cleared ~= nil and (type(cleared) ~= "table" or cleared.outcome == nil) then
    storage.nest_cleared = nil
  end
  for cid, order in pairs(orders()) do
    if current(order) and order.technique and order.technique.kind == "turret" then
      retire_creep(order)
    elseif current(order) then
      order.started = order.started or game.tick
    else
      orders()[cid] = nil
      local c = storage.companions and storage.companions[cid]
      if c then
        ArmsKeep.for_clearing(c, nil)
        ArmsKeep.for_items(c, nil)
      end
    end
  end
end

-- Every open order's bounds kept at each look of the loop, whether or not a member reaches her
-- errand (an engagement or a defence comes first in her loop).
function M.sweep()
  M.migrate()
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
    local ok, why = (camp and M.order_camp or M.order)(x, y)
    u.json_response({ ok = ok == true, why = why })
  end)
end)

return M

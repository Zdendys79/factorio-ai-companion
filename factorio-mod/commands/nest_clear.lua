-- A nest clearing by the companions together (factorio-ai docs/combat.md 3.5; P28: they destroy the enemies'
-- bases together, as one group, systematically): the controller picks the nest and when (src/rl/clearing.py),
-- the mod judges whether the group is safe there (commands/nest_safety.lua) and carries it out as one errand
-- of each member's combat loop (commands/combat_errand.lua). Why: one companion alone is never sent; the
-- group's guns together clear what one cannot. What:
-- - the orders are given by commands/nest_order.lua (/fac_clear);
-- - the order's phases (docs/combat.md 3.5): "gather" -- every member walks to one point off the target's
--   danger (commands/nest_gather.lua, nest_arrival.lua); "backline", if the judge planned one -- the turrets
--   set up, filled and repaired there (commands/nest_backline_place.lua, nest_backline_repair.lua) before
--   any unit wakes; "fight" -- each member's move (commands/nest_fight.lua): the worms, then the spawners,
--   all at the same one, the units lured first only where a worm takes grenades. No clock ends it: it
--   goes on while the members have rounds and health, and a member's flight, heal or way back for a turret's
--   rounds is a pause of it, but a flight from units the order does not win (nest_clear_reads.paused);
-- - a stretch in which nothing was gained (clear_progress.idle) is a fault of ours, never a lost fight nor an
--   end: told with what each member did, and the attack goes on planned anew (nest_order_end.stands_still);
-- - so are units that do not follow to the turrets (outnumbered): planned anew at once from where they stand
--   (anew); a second time with nothing fallen between them, or no new plan, ends it: "idle: ..." -- but where
--   rounds were fired and those left win no new plan it is what it is, a fight lost for want of rounds, and
--   what the next order takes is its need;
-- - how an order ends: "done" (every structure killed, or the camp gone; each picks up her turrets first), or
--   why not: "roused: ...", "units: ..." (more than it reckoned with), "way: ...", her flight's cause -- or,
--   a lost fight, "stalemate: ..." or "spent: ..." with its cause: no rounds left (hers, or the backline's:
--   turrets that stand empty tell nothing of the units), the backline destroyed, a member gone or kept from
--   healing (nest_strength.note books what it teaches); the turrets left are booked
--   (commands/nest_turret_left.lua);
-- - more at the nest than it reckoned, and what its members carry does not win it: it is judged anew at once
--   from where they stand, for twice the fight; what that takes of them is fetched while the others wait at
--   the gather point (commands/nest_waits.lua), and only what nobody can make ends it;
-- - step(cid, c, nums): her next move ({walk}, {stand}, {target}, {flee}), nil with no order; on
--   the walk to the gather point a route into a seen structure's keep-off is walked round, with no way
--   round it ends the order ("way: ...": nest_gather.move; that way is asked before the next one);
-- - mend(cid, e): a damaged turret in her reach repaired while she fights and no unit is within its of her;
-- - sweep(): every open order's bounds kept at each look of the loop (combat_loop.tick);
-- - deadline(cid) (the tick her order's stretch with nothing gained ends), owns(cid) (the order's structures
--   by unit number: her errand), defends(cid) (whether her order is the base's defence), gathers(cid)
--   (whether its members still walk to its gather point, each free to go to a fight of another of them),
--   interrupt(cid, c, why),
--   fled(cid, c, why), expected(cid, group) (the one rule of every step whether she goes on or fetches: the
--   units in her watch no more than the order reckoned with -- a camp's, or the spawners' defenders and the
--   units seen beyond them its judge counted, reckoned at the order and held to its end
--   (order.reckoned: a dead spawner's units still count); more is a flight, never a walk into them, P28),
--   expects(cid, e, group, kit), doing(cid, move), backed(cid), unroused(cid, e, group) (before the fight,
--   the nest's own units at home -- nest_fight.at_home -- are no threat to flee or stand against: her walk,
--   gather and backline go on; out of her reach, combat_engage_rule.walks_on), luring(cid),
--   round(cid, e, reach), fighting(cid, stepping) (above: the loop reads them as the step's, not as threats
--   to keep off -- on the walk and at the gather point each is a threat like any other);
-- - goes_for: nest_order's;
-- - keep_turrets(cid, turrets): the turrets of her stand ({{turret}...}), its fight over, kept by her open
--   camp's order (false: she has none): she takes them back before she goes on (nest_fight);
-- - the base hit while they are away: the order pauses (nest_order_end.pause), they defend it, and go on at
--   the same target (resume), once the defence lacks nothing for what stands in the base;
-- - an order ended unfinished but by the controller's stop recalls every member (home_recall);
-- - storage.nest_clear: the open orders (nest_order.orders); storage.nest_paused: the paused one, or nil;
--   storage.nest_cleared = {outcome = done|interrupted, why, need (step_cause.need), x, y, tick, killed}.
--
-- /fac_clear [camp] <x> <y> [keep [camp] <x> <y>] | stop | status -> {ok, why} | {stopped} | {order, last};
-- `keep`: the target that goes before this one, whose kit is being made (nest_order: "kept: ..."); an order
-- that waits (nest_waits.told) tells why and the need of those who fetch, a paused one why and what the
-- defence lacks; `begun`: its fight began, now or before a pause
local u = require("commands.init")
local threat = require("commands.combat_threat")
local giving = require("commands.nest_order")
local backline_rule = require("commands.nest_backline")
local safety = require("commands.nest_safety")
local combat_log = require("commands.combat_log")
local turrets_left = require("commands.nest_turret_left")
local backline_load = require("commands.nest_backline_load")
local rearm = require("commands.nest_backline_rearm")
local repair = require("commands.nest_backline_repair")
local gathering = require("commands.nest_gather")
local approach = require("commands.nest_approach")
local defence = require("commands.base_defence")
local roam_book = require("commands.roam_book")
local seen_map = require("commands.seen_map")
local clear_progress = require("commands.clear_progress")
local place = require("commands.nest_backline_place")
local backline_way = require("commands.nest_backline_way")
local homes = require("commands.nest_backline_home")
local fight = require("commands.nest_fight")
local together = require("commands.nest_together")
local reads = require("commands.nest_clear_reads")
local come_upon = require("commands.nest_come_upon")
local arrival = require("commands.nest_arrival")
local reckoning = require("commands.nest_reckoning")
local strengths = require("commands.nest_strength")
local supply = require("commands.nest_supply")
local ends = require("commands.nest_order_end")
local waits = require("commands.nest_waits")
local release = require("commands.arms_release")

local M = {}
local orders, finish = giving.orders, ends.finish

M.fighting, M.unroused, M.backed, M.luring = reads.fighting, reads.unroused, reads.backed, reads.luring
M.to_rouse, M.lets_rest = reads.to_rouse, reads.lets_rest
M.passes, M.fights_nest = reads.passes, reads.fights_nest
M.lined, M.fought_worm, M.camp_members = reads.lined, reads.fought_worm, reads.camp_members
M.closed_in, M.goes_for, M.beside = reads.closed_in, giving.goes_for, reads.beside
M.round, M.expects, M.expected, M.doing = reads.round, reads.expects, reads.expected, reads.doing

function M.owns(cid)
  local order = storage.nest_clear and storage.nest_clear[cid]
  return order and order.units or nil
end

function M.defends(cid)
  local order = storage.nest_clear and storage.nest_clear[cid]
  return order ~= nil and order.defends == true
end

function M.gathers(cid)
  local order = storage.nest_clear and storage.nest_clear[cid]
  return order ~= nil and order.phase == "gather"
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

-- The order gathers at `point` from now on (`why`: what moved it there), every member's way led to it;
-- one with none ends the order.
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

-- The flight `why` of member `cid` told as a pause of `order`, which goes on.
local function pause(order, cid, c, why)
  local about = string.format("nest=(%.0f,%.0f)", order.x, order.y)
  combat_log.change(cid, c.entity, "clear", about, why .. ": a pause, the order goes on")
end

-- A gather phase's flight from the nest's own units (module header): the gather point moved back
-- toward the base, else the order ended -- one that waits for its kit comes back there, a camp's, its units
-- at the base, goes on (module header), as the base's defence does at once, for it gives no ground.
local function gather_back(order, cid, c, why, group)
  order.back = (order.back or 0) + threat.WATCH
  local point = not order.defends and gathering.order_point(order, c.entity) or nil
  if not point and order.camp and not reads.together(order, group) then
    return combat_log.change(cid, c.entity, "clear", "camp gather", why .. ": the others are not here yet")
  elseif not point and order.camp then -- (a camp at the base: its units came, the fight judged starts)
    strengths.begin(order)
    return combat_log.change(cid, c.entity, "clear", "camp fight", why .. ": no point farther back")
  elseif not point and order.short then
    return pause(order, cid, c, why .. "; no gather point farther back")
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

-- Whether a member of `order` stepped off the keep-off of a structure of its nest (`group`: what she fled) on
-- her walk to the gather point, where it is no way of hers into it: one that joined the nest beside her
-- (nest_reckoning), or any of an order planned anew where she stood, in the fight (anew).
local function stepped_off(order, group)
  if not (order and order.phase == "gather" and group) or group.units then
    return false
  end
  for _, rec in ipairs(order.parts) do
    local beside = order.earlier or (order.joined and order.joined[rec.unit])
    if beside and u.distance(rec, group) < u.ARRIVE then
      return true
    end
  end
  return false
end

-- Why the flight `why` of member `cid` before the fight is only a pause of `order`, or nil: another member's
-- magazines are for her, it waits and no unit is seen, or the group still meets for the base's defence and is
-- not all there.
local function pause_why(order, cid, why, group)
  if not order or order.phase == "fight" then
    return nil
  elseif fight.supplied(order, cid) then
    return why .. ", another's magazines are for her"
  elseif order.short and not (group and group.units) then
    return why
  end
  return order.defends and order.phase == "gather" and not reads.together(order, group) and why or nil
end

function M.fled(cid, c, why, group)
  local order = orders()[cid]
  join_camp(order, group)
  local paused = pause_why(order, cid, why, group)
  if paused then
    return pause(order, cid, c, paused)
  end
  local woke, need = come_upon.fled(order, cid, c.entity, why, group)
  if not woke and (stepped_off(order, group) or reads.paused(cid, group)) then
    place.driven_off(order, cid)
    pause(order, cid, c, why)
    if clear_progress.outnumbered(order, cid, why) then
      ends.anew(order, "the members flee units that do not follow")
    end
    return
  end
  -- (an order that waits gives way to any units)
  local own = order and order.parts and (order.short ~= nil or gathering.its_units(order, group))
  if woke or not (own and order.phase == "gather") then
    if not woke then
      woke, need = reads.flight_why(cid, why, group, own)
    end
    return order and ends.short_of(order, woke, need)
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
    local e = u.body(cid)
    if not e then
      return nil
    end
    out[#out + 1] = e
  end
  return out
end

-- The backline phase settled (module header): units that come are the whole group's to answer
-- (nest_come_upon), more of them at the nest than reckoned end it (overrun); its turrets placed, armed and
-- repaired, the fight begins.
local function backline_settled(order, members)
  local over, need = come_upon.look(order)
  if order.phase == "fight" then
    return members -- (it stands where it was come upon)
  elseif not over then
    over, need = reads.overrun(order) -- (won with more magazines: its turrets take them, and the time)
  end
  if over then
    return ends.short_of(order, over, need)
  end
  if not (place.unready(order) or repair.pending(order)) then
    strengths.begin(order)
  end
  return members
end

-- The gather over: the backline's phase ("backline") with one planned, else the fight. The members, or nil
-- once ended.
local function gather_over(order, members)
  if not order.backline then
    strengths.begin(order)
    return members
  end
  order.phase = "backline"
  return backline_settled(order, members)
end

-- The fight of `order` with no turret of its backline armed nor one a member can fill: its `members` where it
-- goes on, for they hold magazines themselves (their line taken back for them), or turrets inside the nest
-- still hold some for those that stand (nest_fight). With enough of its turrets for a refuge standing empty
-- it is planned anew while the members hold magazines for them. Else it is lost: for want of rounds where the
-- enemies left enough of them, empty or taken back for their magazines (P28: spent rounds tell nothing of the
-- units), or to those that destroyed them.
local function no_refuge(order, members)
  local standing, undestroyed = place.counted(order)
  if standing >= backline_rule.MIN_TURRETS and rearm.carried(order) > standing then
    return ends.anew(order, "nobody fills the backline's empty turrets")
  end
  if undestroyed >= backline_rule.MIN_TURRETS then
    local armed = supply.held(order) > backline_rule.MIN_TURRETS or (standing > 0 and place.loaded(order))
    if armed and fight.rushes(order) then
      return members
    end
    local head = strengths.note(order, true)
    return finish(order, "interrupted", head .. "unarmed: no round left for the backline")
  end
  finish(order, "interrupted", strengths.note(order) .. "backline lost")
end

-- The fight phase settled: the order done, its backline lost or more units than it reckoned ends it; else
-- the members.
local function fought(order, members)
  homes.keep(order, members[1])
  together.look(order)
  if order.camp then
    order.left, order.killed = clear_progress.camp(order)
  else
    order.left = fight.left(order)
    order.killed = #order.parts - order.left
  end
  if order.left == 0 and not order.camp and not place.pending(order) then
    finish(order, "done", "every structure killed")
    return nil
  end
  local fights = order.backline and order.left > 0 and #fight.units_of(order) > 0 -- (0: her pick-up)
  if fights and not (place.armed(order) or rearm.can_refill(order)) then
    if backline_load.most_kind(order, members) then
      return members
    end
    return no_refuge(order, members)
  end
  local over, need = reads.overrun(order)
  if over then
    return ends.short_of(order, over, need)
  end
  return members
end

-- The phase of `order` moved on: its members' characters `members`, or nil when it ended.
local function phase_settled(order, members)
  local lost, lacking = nil, nil
  if order.defends and order.followed ~= game.tick then -- (once a look: every member's step settles it)
    order.followed = game.tick
    lost, lacking = defence.follow(order)
  end
  if lost then
    return finish(order, "interrupted", lost, lacking)
  elseif order.phase == "gather" then
    if arrival.gathered(order) then
      return gather_over(order, members)
    end
    return members
  elseif order.phase == "backline" then
    return backline_settled(order, members)
  end
  return fought(order, members)
end

-- The wait of `order` for its kit looked at (nest_waits.look): its `members` while it goes on, or nil once it
-- ended or was judged anew.
local function waited(order, members)
  local says, why = waits.look(order)
  if says then
    return ends.short_of(order, order.short.why, order.short.rows[1])
  elseif says == false then
    return finish(order, "interrupted", why, order.short.rows[1])
  end
  return members
end

-- Whether the camp of `order` is gone, asked in every phase -- nobody walks on to meet for one: read where
-- it is fought, else only while its place is in sight (nothing nobody saw).
local function camp_gone(order)
  local surface, camp = game.surfaces[order.si], order.camp
  local seen = order.phase == "fight" or seen_map.in_sight(surface, camp.x, camp.y)
  return seen and roam_book.cleared(surface, camp)
end

-- The order's phase moved on and its bounds kept (module header): its members' characters, or
-- nil when it ended or was planned anew.
local function settle(order)
  local members = bodies(order)
  if not members then
    finish(order, "interrupted", strengths.note(order) .. "a member is gone")
    return nil
  end
  backline_load.keep_kind(order, members)
  if order.camp and camp_gone(order) then
    finish(order, "done", "the camp is gone")
    return nil
  end
  local called = clear_progress.base_hit(order)
  if called then
    ends.pause(order, called)
    return nil
  end
  if order.short then
    return waited(order, members)
  end
  local outgrown, need = reckoning.grown(order, members[1])
  if outgrown then
    return ends.short_of(order, outgrown, need)
  end
  members = phase_settled(order, members)
  if members then
    clear_progress.away(order, members)
  end
  if members and clear_progress.idle(order, fight.pauses(order)) then
    if order.left == 0 and not order.camp then
      return ends.done_without(order)
    end
    return ends.stands_still(order)
  end
  return members
end

-- Her move while the order gathers (nest_gather.move), or waits there for its kit; nil once it ended.
local function gather_step(order, cid, c)
  local hands, failed = nil, nil
  if order.short then
    hands, failed = waits.move(order, cid, c.entity)
  end
  if failed then
    return finish(order, "interrupted", failed)
  elseif hands then
    return hands
  end
  local move, refused, rests = gathering.move(cid, c.entity, order)
  -- (`rests` true: no way at all; else the pathfinder's route is refused, to the same point again)
  if refused and rests == true and order.short and waits.elsewhere(order) then
    move, refused, rests = gathering.move(cid, c.entity, order)
  end
  if refused then
    approach.note(order, cid, c.entity, rests, refused)
    finish(order, "interrupted", refused)
  elseif move.stand and not arrival.note(order, cid, c.entity) then
    gather_where_she_stands(order, cid, c)
  end
  return orders()[cid] and (together.hold(order, cid, c.entity, move.barred) or move) or nil
end

-- Her move while the backline is set: her turrets placed and repaired, then her wait at its home till the
-- others are done, her way there round the nest as every other of this phase; false and why when the order
-- cannot go on.
local function backline_step(order, cid, e)
  local move, why = place.place_move(order, cid, e, false)
  if move == nil then
    move, why = repair.move(order, cid, e, repair.damaged(order, e)), nil
  end
  local home = order.backline.home
  if move == nil and arrival.reached(cid, e, home) then
    return { stand = true }
  elseif move == nil then
    return backline_way.go(order, cid, e, home)
  end
  return move, why
end

function M.step(cid, c, nums)
  local order = orders()[cid]
  if not (order and settle(order)) then
    return nil
  end
  local fires = nums or order.short or fight.supplied(order, cid)
  if not fires and (order.camp or order.phase ~= "fight") then
    finish(order, "interrupted", strengths.note(order, true) .. "unarmed: #" .. cid)
    return nil
  end
  if order.phase == "gather" then
    return gather_step(order, cid, c)
  end
  local move, why
  if order.phase == "backline" then
    move, why = backline_step(order, cid, c.entity)
  else
    move, why = fight.move(order, cid, c.entity, nums)
  end
  if move == false then
    finish(order, "interrupted", why)
    return nil
  end
  return move
end

function M.mend(cid, e)
  local order = orders()[cid]
  if order and order.phase == "fight" and not reads.struck(e) then
    repair.mend(order, e)
  end
end

-- Every open order's bounds kept at each look of the loop, whether or not a member reaches her
-- errand (an engagement or a defence comes first in her loop).
function M.sweep()
  turrets_left.sweep()
  local _, order = next(orders()) -- (one table for every member)
  if order then
    settle(order)
  end
  ends.resume(defence.look())
end

-- The answer to /fac_clear for the nest, or `camp`, at (x, y): the base's defence is the mod's own order, and
-- so is a camp's that stands in the base (commands/base_defence.lua) -- the controller is told why it is not
-- won. `keep`: the target that goes before it (arms_asks), or nil.
local function ordered(camp, x, y, keep)
  local _, order = next(orders())
  local ok, why, need
  if order or ends.paused() then
    return nil, order and order.defends and defence.BUSY or "an order is open"
  elseif camp then
    ok, why, need = defence.camp_order(x, y)
  end
  if ok == nil and why == nil then
    ok, why, need = (camp and giving.order_camp or giving.order)(x, y, nil, keep)
  end
  return ok, why, need
end

-- The target the words `w` of /fac_clear name: whether it is a camp, its place, and what goes before it.
local function named(w)
  local camp = w[1] == "camp"
  local at = camp and 2 or 1
  local keep = w[at + 2] == "keep" and release.target_of({ table.unpack(w, at + 3) }) or nil
  return camp, tonumber(w[at]), tonumber(w[at + 1]), keep
end

-- The controller's open order as /fac_clear status tells it, the paused one too, or nil.
local function open_order()
  local _, order = next(orders())
  order = order and not order.defends and order or ends.paused()
  if not order then
    return nil
  end
  local open = { x = order.x, y = order.y, left = order.left, phase = order.phase }
  -- (begun: it fired, or was ordered before and goes on -- whatever its phase, the base stops it no more)
  open.begun = order == ends.paused() or order.earlier ~= nil or order.fired == true
  open.why, open.need = waits.told(order)
  if order == ends.paused() then
    open.why, open.need = order.paused, order.lacks
  end
  return open
end

commands.add_command("fac_clear", nil, function(cmd)
  u.safe_command(function()
    local w = u.words(cmd.parameter)
    if w[1] == "stop" then
      ends.stop()
      u.json_response({ stopped = true })
      return
    end
    if w[1] == "status" then
      u.json_response({ order = open_order(), last = storage.nest_cleared })
      return
    end
    local camp, x, y, keep = named(w)
    if not (x and y) then
      u.error_response("usage: /fac_clear [camp] <x> <y> [keep [camp] <x> <y>] | stop | status")
      return
    end
    local ok, why, need = ordered(camp, x, y, keep)
    u.json_response({ ok = ok == true, why = why, need = need })
  end)
end)

return M

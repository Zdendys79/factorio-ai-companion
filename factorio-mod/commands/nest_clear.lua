-- A nest clearing by the companions together (factorio-ai docs/combat.md 3.5; P28: the companions
-- destroy the enemies' bases together, as one group, systematically): the controller picks the
-- nest and when (src/rl/clearing.py), the mod judges whether the group is safe there
-- (commands/nest_safety.lua) and carries it out as one errand of each member's combat loop
-- (commands/combat_errand.lua).
--
-- Why: one companion alone is never sent; the group's guns together clear what one cannot.
-- What:
-- - order(x, y): the nest at (x, y) ordered to every companion (nest_safety.members) when the
--   group is safe there, else why not -- "far: ..." (a member far off the base whose way to the
--   gather point is not safe: no kit made for her), "gun: ...", "arms: ...", "ammo: ...", "unarmed:
--   #cid", "busy: ..." / past its bound "unsafe: ..." (a member not safe: nest_gather.busy),
--   "peaceful", "no nest", "no companion", "no gather point: ...";
-- - the order's phases: "gather" -- every member walks to the gather point (its fight's parts'
--   keep-off, combat_threat.structure_reach, off their box, on the side of the base, out of every
--   seen structure's keep-off); once every one stands within her walk's arrival (u.ARRIVE) of it,
--   none in flight -- or a camp's units came at a member with no gather point farther back (a camp
--   on the base's ground: the fight its judge counted) --, "fight"; past the gather
--   deadline (WALK_SLACK x the farthest member's run) it ends "not gathered"; "fight" -- each
--   member: healed to HEAL_SHARE first, then the worms one by one, the nearest to her first,
--   then the spawners: she walks to her stand off it (nest_safety.stand_off) and shoots it; below
--   RESERVE she flees from it; the units that come are each loop's (engage, or flee: any
--   member's flight ends the order for all, `fled`; while it gathers, a member's flight from the
--   nest's own units -- met within her watch of its danger -- is hers alone and moves the gather
--   point back toward the base by her watch (never beyond the base: none left ends the order), its
--   deadline unchanged (the gather phase's one bound); she walks on to it once the flight is over;
--   a flight from anything else -- another nest on her way, a hit, a wave -- ends the order with
--   that cause); the units
--   the judge counts at the spawners still standing (nest_safety.defenders: `expects`, recounted
--   at each look; never against units her ammo cannot hurt) are the fight's expected one -- once
--   gathered and fighting (never on the walk), a member above the reserve engages up to that many
--   units, never flees them as outnumbered; `fighting(cid, stepping)` the order's spawners while
--   it fights (her engagement may close in on its units in the nest's danger only then) -- of its
--   worms only those her technique's own step stands in (`stepping`: her errand's step, and her
--   last move a worm technique's: order.technique_step[cid]) -- its target and each worm whose
--   range covers the step's stand, the fire the judge counted (nest_technique); every other live
--   worm's keep-off holds;
--   the order's deadline (ENGAGE_SLACK x the judge's seconds of the fight and its technique)
--   moved on by each step -- a kill or a planned technique act -- to that step's share of it for
--   every step left (commands/clear_progress.lua), past it it ends "stalemate" (the fight it measured
--   booked for the next judge: nest_safety.note_stalemate); a member gone ends it; a worm the
--   guns cannot clear is fought by the order's technique (nest_safety's judge,
--   commands/nest_worm_fight.lua: grenades or turret creep, circling in its range), the turrets
--   picked up before the order ends
--   (an order ending earlier books them for a pick-up of their own: commands/nest_turret_left.lua;
--   a member under the reserve flees before any pick-up);
-- - step(cid, c, nums): her next move ({walk}, {stand}, {target}, {flee}), nil with no order; on
--   the walk to the gather point a route into a seen structure's keep-off is walked round, with
--   no way round it ends the order ("way: ...": nest_gather.move);
-- - sweep(): every open order's bounds kept at each look of the loop (combat_loop.tick), whether or
--   not a member reaches her errand; migrate(): what an older version saved in another shape
--   dropped (on_configuration_changed and every sweep);
-- - deadline(cid), owns(cid) (the order's structures by unit number: her errand), interrupt(cid,
--   c, why), fled(cid, c, why), expects(cid, e, group, kit), fighting(cid, stepping) (above: the
--   loop reads them as the step's, not as threats to keep off -- on the walk and at the gather
--   point each is a threat like any other);
-- - storage.nest_clear[cid] = the group's order {x, y, units, members, phase, gather, left, done, acts,
--   span, deadline, killed} (one table, every member's key); storage.nest_cleared = {outcome =
--   done|interrupted, why, x, y, tick, killed} (the last order's end; killed: what it killed).
--
-- /fac_clear <x> <y> | stop | status -> {ok, why} | {stopped} | {order, last}
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local safety = require("commands.nest_safety")
local ArmsKeep = require("commands.arms_keep")
local combat_log = require("commands.combat_log")
local worm_fight = require("commands.nest_worm_fight")
local turrets_left = require("commands.nest_turret_left")
local gathering = require("commands.nest_gather")
local roam_book = require("commands.roam_book")
local clear_progress = require("commands.clear_progress")

local M = {}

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
  worm_fight.check(order)
  turrets_left.book(order.placed, order.technique and order.technique.holder)
  for cid in pairs(order.members) do
    orders()[cid] = nil
    local c = storage.companions and storage.companions[cid]
    if c and c.entity and c.entity.valid then
      ArmsKeep.for_clearing(c, nil)
      ArmsKeep.for_items(c, nil)
      local about = string.format("nest=(%.0f,%.0f)", order.x, order.y)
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
  plan.ways, plan.cannot, plan.way_why = gathering.ways(group, base, plan.gather)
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
  local busy = gathering.busy(plan.group, gathering.nest_area(parts, x, y))
  if busy then
    return nil, busy -- (it waits until every member is safe)
  end
  local evo = game.forces.enemy.get_evolution_factor(surface)
  local party, seconds, technique = gathering.party(plan.group, plan.ways, plan.cannot, plan.way_why,
    function(group)
      return safety.judge(group, parts, evo)
    end)
  if not party then
    return nil, seconds
  end
  local order = { x = x, y = y, units = {}, members = {}, phase = "gather", gather = gather, left = #parts }
  order.technique, order.si, order.parts, order.base = technique, surface.index, parts, base
  order.arms = safety.arms_of(party.group, technique) -- (what a stalemate was fought with)
  for _, rec in ipairs(parts) do
    order.units[rec.unit] = true
  end
  order.placed = turrets_left.adopt(order.units) -- (an earlier order's turrets on this nest)
  local about = string.format("nest=(%.0f,%.0f) parts=%d", x, y, #parts)
  local technique_seconds = technique and technique.seconds or 0 -- (a nest with no worm: none)
  return start(order, party.group, seconds + technique_seconds, about, party.ways)
end

-- The clearing of the camp holding (x, y) (roam_book: a group fled from again and again on one
-- place) by every companion together, its units judged against their guns and ammo together
-- (nest_safety.judge_camp); true, or nil and why not.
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
  local busy = gathering.busy(group, camp)
  if busy then
    return nil, busy -- (it waits until every member is safe)
  end
  local base = first.e.force.get_spawn_position(surface)
  local gather = gathering.camp_point(surface.index, camp, base, nil, first.e)
  if not gather then
    return nil, "no gather point: every point toward the base is in danger"
  end
  local ways, cannot, way_why = gathering.ways(group, base, gather)
  local coming, seconds = gathering.party(group, ways, cannot, way_why, function(members)
    return safety.judge_camp(members, camp.names)
  end)
  if not coming then
    return nil, seconds
  end
  local order = { x = camp.x, y = camp.y, units = {}, members = {}, phase = "gather", gather = gather }
  order.left, order.si, order.parts, order.base = 0, surface.index, {}, base
  order.camp = { x = camp.x, y = camp.y, radius = camp.radius, units = camp.units }
  local about = string.format("camp=(%.0f,%.0f) units=%d", camp.x, camp.y, camp.units)
  roam_book.fight(surface.index, camp, true)
  return start(order, coming.group, seconds, about, coming.ways)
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

function M.fled(cid, c, why, group)
  local order = orders()[cid]
  local own = order and order.parts and gathering.its_units(order, group)
  if not (own and current(order) and order.phase == "gather") then
    M.interrupt(cid, c, why)
    return
  end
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

-- Whether the technique step `step` ({unit, x, y, off}) stands in worm `rec`'s range: its target,
-- or a worm whose range covers the stand `off` tiles from it.
local function stepped_in(step, rec)
  return rec.unit == step.unit or u.distance(rec, step) <= numbers.reach(rec.name) + step.off
end

function M.fighting(cid, stepping)
  local order = orders()[cid]
  if not (order and current(order) and order.phase == "fight") then
    return nil
  end
  local step = stepping and order.technique_step and order.technique_step[cid]
  local out = {}
  for _, rec in ipairs(order.parts) do
    if rec.type ~= "turret" or (step and stepped_in(step, rec)) then
      out[rec.unit] = true
    end
  end
  return out
end

-- The defenders the judge counts at the order's spawners still standing (nest_safety.defenders).
local function defenders(order)
  local parts = {}
  for unit in pairs(order.units) do
    local part = nest_book.entity_of(unit)
    if part and part.valid then
      parts[#parts + 1] = { type = part.type, name = part.name }
    end
  end
  return safety.defenders(parts)
end

-- Whether the order's members within reach of the fight (her watch of `group`'s centre plus its
-- spread), as they stand now, outlast `group` while their guns kill it (nest_safety.swarm_damage
-- against their HP above the reserve: every unit in touch).
local function withstood(order, group)
  local members, rate = {}, 0
  local reach = threat.WATCH + (group.spread or 0)
  for _, m in ipairs(safety.members()) do
    local near = not group.x or u.distance(m.e.position, group) <= reach
    if order.members[m.cid] and m.nums and near then
      members[#members + 1] = m
      rate = rate + m.nums.rate
    end
  end
  local seconds = rate > 0 and group.rounds / rate or math.huge
  return safety.swarm_damage(group.dps or 0, seconds, #group.units) < safety.above_reserve(members, true)
end

function M.expects(cid, e, group, kit)
  local order = orders()[cid]
  return order ~= nil
    and current(order)
    and order.phase == "fight"
    and kit ~= nil
    and not group.immune
    and group.rounds <= kit.rounds
    and e.health >= threat.RESERVE_SHARE * e.max_health
    and #group.units <= (order.camp and order.camp.units or defenders(order))
    and withstood(order, group)
end

-- The order's structures standing: worms first, then spawners, each list nearest her first.
local function standing(order, e)
  local worms, spawners = {}, {}
  for unit in pairs(order.units) do
    local part = nest_book.entity_of(unit)
    if part and part.valid then
      local list = part.type == "turret" and worms or spawners
      list[#list + 1] = { entity = part, distance = u.distance(e.position, part.position) }
    else
      order.units[unit] = nil
    end
  end
  local function nearest(a, b)
    return a.distance < b.distance
  end
  table.sort(worms, nearest)
  table.sort(spawners, nearest)
  return worms[1] or spawners[1], #worms + #spawners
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

-- The order's phase moved on and its bounds kept (module header): its members' characters, or
-- nil when it ended -- a member gone, every structure killed, or past its deadline.
local function settle(order)
  local members = bodies(order)
  if not members then
    finish(order, "interrupted", "a member is gone")
    return nil
  end
  clear_progress.away(order, members)
  if order.phase == "gather" then
    if gathered(order) then
      gathering.fight_now(order)
    elseif game.tick > order.deadline then
      finish(order, "interrupted", "not gathered")
      return nil
    end
    return members
  end
  local left, killed
  if order.camp and roam_book.cleared(game.surfaces[order.si], order.camp) then
    finish(order, "done", "the camp is gone")
    return nil
  elseif order.camp then
    left, killed = clear_progress.camp(order)
  else
    left = select(2, standing(order, members[1]))
    killed = #order.parts - left
  end
  if left == 0 and not order.camp and not worm_fight.pending(order) then
    finish(order, "done", "every structure killed")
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

-- The health she spends leaving the reach of the order's standing worms that hold her: their
-- damage a second to her (nums.by_name) over her run out of the farthest of those reaches.
local function exit_damage(order, e, nums)
  local fire, way = 0, 0
  for unit in pairs(order.units) do
    local part = nest_book.entity_of(unit)
    if part and part.valid and part.type == "turret" then
      local out = numbers.reach(part.name) - u.distance(e.position, part.position)
      if out > 0 then
        local row = nums.by_name[part.name]
        fire, way = fire + (row and row.dps or 0), math.max(way, out)
      end
    end
  end
  return fire * way / (threat.run_speed(e) * 60)
end

-- Her move in a camp's fight: to its centre (the loop engages its units as the order's expected
-- fight), fled from below the reserve.
local function camp_move(order, e)
  local centre = { x = order.camp.x, y = order.camp.y }
  if e.health < threat.RESERVE_SHARE * e.max_health then
    return { flee = centre }
  end
  return u.distance(e.position, centre) <= u.ARRIVE and { stand = true } or { walk = centre }
end

-- Her move in the fight (module header): she flees below the reserve, or below what leaving the
-- worms' reach costs her.
local function fight(order, cid, e, nums)
  if order.camp then
    return camp_move(order, e)
  end
  order.technique_step = order.technique_step or {}
  order.technique_step[cid] = nil
  local target = standing(order, e)
  local reserve = math.max(threat.RESERVE_SHARE * e.max_health, exit_damage(order, e, nums))
  if target and e.health < reserve then
    return { flee = target.entity.position }
  end
  local picking = worm_fight.pickup(order, cid, e)
  if picking then
    return picking
  end
  if not target then
    return { stand = true } -- (every structure killed: the holder picks up her turrets)
  end
  local range = safety.stand_off(nums)
  local move, why = worm_fight.move(order, cid, e, target)
  if move then
    local q = target.entity.position
    local off = worm_fight.stand_off(order, e)
    order.technique_step[cid] = { unit = target.entity.unit_number, x = q.x, y = q.y, off = off }
  end
  if move == false then
    finish(order, "interrupted", why)
    return nil
  end
  if move then
    return move
  end
  local reach = threat.structure_reach(target.entity.name, e)
  if target.distance > reach and e.health < threat.HEAL_SHARE * e.max_health then
    return { stand = true } -- (healed before she goes in)
  end
  if target.distance <= range then
    return { target = target.entity }
  end
  local p, q = e.position, target.entity.position
  local t = range / target.distance
  return { walk = { x = q.x + (p.x - q.x) * t, y = q.y + (p.y - q.y) * t } }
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
  return fight(order, cid, c.entity, nums)
end

-- What an older version saved and this one cannot carry on, dropped: an order of another shape
-- (each member's keep released) and a last end of another shape; an order it carries on without
-- its start (order.started: clear_progress.away) started now.
function M.migrate()
  local cleared = storage.nest_cleared
  if cleared ~= nil and (type(cleared) ~= "table" or cleared.outcome == nil) then
    storage.nest_cleared = nil
  end
  for cid, order in pairs(orders()) do
    if current(order) then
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

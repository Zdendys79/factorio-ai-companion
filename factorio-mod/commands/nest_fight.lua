-- A clearing order's fight, a member's move in it (factorio-ai docs/combat.md 3.5; P28, his words:
-- every unit is killed first, then the worms, then the spawners one by one, every companion
-- shooting at the same one; the companions shoot the units from a safe distance, trigger them in
-- the nest and come back to the backline, whose turrets kill them) -- for commands/nest_clear.lua.
--
-- Why: the units are the backline's targets and the fixed structures the companions'; one shared
-- target at a time kills each structure soonest, and a worm or spawner shot while units live
-- brings them onto a member away from the turrets.
-- What:
-- - stage(order): "units" while a live unit stands in the nest's area (nest_gather.nest_area) and
--   the order has a backline; else "worms" while a worm stands, else "spawners"; nil once none;
-- - heals(order): whether a member of the order rests from its fight now -- in her loop's heal, or healing
--   first at its home (heal_first) --; held(order, cid, e): whether another member does, flees or waits
--   at a refuge, or stands apart from her body `e` (apart): the attack is the group's, never one's
--   alone, one's flight or heal holds it for all (P28);
-- - move(order, cid, e, nums): her next move in the fight phase of nest_clear's step -- held: at the
--   home;
--   with no structure standing she picks up her turrets (nest_backline_place.pickup), else stands;
--   below the reserve (or what leaving the standing worms' reach costs her) she flees;
--   healed first out of the target's reach, or in a worm's when a fight broke her steps off (HEAL_SHARE,
--   at the home; not healed within combat_threat.heal_ticks, the order ends: the units keep her from
--   healing); a rest -- a heal, a wait for a member -- is taken off the worms' reach, home round
--   the nest (rest_way);
--   "units": the lure -- healed first wherever she stands, begun by every member together from the backline's
--   home (muster); her walk to her
--   gun's range of the live unit nearest the backline, on its line towards the backline's home
--   and off every standing worm's keep-off, her way there too; her combat loop then shoots and flees to the
--   backline's turrets (combat_loop decide: `luring`); a unit she cannot reach so is passed, none
--   reachable: the worms' stage meanwhile;
--   between the rounds -- no unit live -- her turrets inside the nest placed first
--   (nest_backline_place, forward: a spot that fails is dropped, never the order's end), then a
--   damaged backline turret off every danger repaired by a member holding a pack
--   (commands/nest_backline_repair.lua);
--   "worms" and "spawners": the target is the one nearest the backline's home (the gather point
--   with none) -- a worm circled: the next of the plan's kill order, the outermost first --, every
--   member at the same one; a worm by its technique (commands/nest_worm_fight
--   .lua: circling or grenades), false and why when it has none; a spawner from wherever her gun
--   reaches it, her walk's goal its range less her walk's arrival;
--   a camp's order: camp_move;
-- - units_of(order): the live units in the nest's area that stand in sight (seen_map.seen_units);
--   left(order): its structures standing;
-- - at_home(order, e, group): whether every unit of `group` (combat_threat.read) stands within a
--   spawner's keep-off of the order for her body `e` (combat_threat.structure_reach: its call for
--   help, its units' gathering radius plus sight) -- a camp order's: within the camp's radius of
--   its centre -- the nest's (the camp's) own units, not roused by her;
-- - target(order, e): the stage's shared target ({entity, distance} from her), or nil.
local u = require("commands.init")
local seen_map = require("commands.seen_map")
local nest_book = require("commands.nest_book")
local roam_book = require("commands.roam_book")
local roam_members = require("commands.roam_members")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local gathering = require("commands.nest_gather")
local worm_fight = require("commands.nest_worm_fight")
local lures = require("commands.nest_lure")
local place = require("commands.nest_backline_place")
local backline_way = require("commands.nest_backline_way")
local home_way = require("commands.nest_way_home")
local rearm = require("commands.nest_backline_rearm")
local repair = require("commands.nest_backline_repair")

local M = {}

-- Where the members come back to: the backline's home, else the gather point.
local function home_of(order)
  return order.backline and order.backline.home or order.gather
end

-- The order's worms and spawners standing (the dead dropped from order.units), each list nearest
-- `from` first.
local function standing(order, from)
  local worms, spawners = {}, {}
  for unit in pairs(order.units) do
    local part = nest_book.entity_of(unit)
    if part and part.valid then
      local list = part.type == "turret" and worms or spawners
      list[#list + 1] = { entity = part, distance = u.distance(from, part.position) }
    else
      order.units[unit] = nil
    end
  end
  local function nearest(a, b)
    if a.distance ~= b.distance then
      return a.distance < b.distance
    end
    return a.entity.unit_number < b.entity.unit_number
  end
  table.sort(worms, nearest)
  table.sort(spawners, nearest)
  return worms, spawners
end

function M.units_of(order)
  local area = gathering.nest_area(order.parts, order.x, order.y)
  return seen_map.seen_units(game.surfaces[order.si], { x = area.x, y = area.y }, area.radius)
end

function M.at_home(order, e, group)
  local camp = order.camp
  local spawners = camp and { { x = camp.x, y = camp.y, radius = camp.radius } } or {}
  for _, rec in ipairs(order.parts) do
    spawners[#spawners + 1] = rec.type == "unit-spawner" and rec or nil
  end
  for _, one in ipairs(group.units) do
    local p = one.entity.position
    local home = false
    for _, rec in ipairs(spawners) do
      home = home or u.distance(p, rec) <= (rec.radius or threat.structure_reach(rec.name, e))
    end
    if not home then
      return false
    end
  end
  return #group.units > 0
end

function M.left(order)
  local worms, spawners = standing(order, home_of(order))
  return #worms + #spawners
end

function M.stage(order)
  local worms, spawners = standing(order, home_of(order))
  if not (worms[1] or spawners[1]) then
    return nil
  end
  if order.backline and #M.units_of(order) > 0 then
    return "units"
  end
  return worms[1] and "worms" or "spawners"
end

-- The first of the standing `worms` in the circling plan's kill order (nest_technique: the
-- outermost first, each on its arc out of the others' reach), else the first of them (nearest
-- the home).
local function next_worm(order, worms)
  local technique = order.technique
  if not (technique and technique.kind == "circle") then
    return worms[1]
  end
  local by_unit = {}
  for _, rec in ipairs(worms) do
    by_unit[rec.entity.unit_number] = rec
  end
  for _, planned in ipairs(technique.worms) do
    if by_unit[planned.unit] then
      return by_unit[planned.unit]
    end
  end
  return worms[1]
end

function M.target(order, e)
  local worms, spawners = standing(order, home_of(order))
  local first = next_worm(order, worms) or spawners[1]
  if not first then
    return nil
  end
  return { entity = first.entity, distance = u.distance(e.position, first.entity.position) }
end

-- Her walk to `goal` in the lure off the order's own worms: straight there where the leg enters no
-- keep-off, else her next place round the one it enters; nil when that leg enters one too.
local function lure_walk(order, e, goal)
  local skip = backline_way.own_spawners(order)
  local bar = flight_way.nest_on_leg(e, e.position, goal, skip)
  if not bar then
    return { walk = goal }
  end
  local round = { centre = bar, radius = threat.structure_reach(bar.name, e) + 2 * u.ARRIVE }
  local point = backline_way.toward(round, e.position, goal)
  return not flight_way.nest_on_leg(e, e.position, point, skip) and { walk = point } or nil
end

-- The live units a lure can reach, nearest the backline's home first: {unit, stand = her place at her gun's
-- range of it, off every standing worm's keep-off}; none: the worms' stage goes on meanwhile.
local function lurable(order, e, nums)
  local home, worms, out = order.backline.home, {}, {}
  for _, worm in ipairs((standing(order, home))) do
    worms[#worms + 1] = worm.entity
  end
  for _, unit in ipairs(M.units_of(order)) do
    local stand = u.toward(unit.position, home, nums.range - u.ARRIVE)
    if threat.off_worms(e, stand, worms) then
      out[#out + 1] = { unit = unit, stand = stand }
    end
  end
  table.sort(out, function(a, b)
    return u.distance(a.unit.position, home) < u.distance(b.unit.position, home)
  end)
  return out
end

-- The lure (module header) of the first of `found` (lurable) she can reach from where she stands: her walk
-- to her stand off it, her shot once there; nil with none.
local function lure(order, e, nums, found)
  for _, one in ipairs(found) do
    if u.distance(e.position, one.unit.position) <= nums.range then
      return { target = one.unit }
    end
    local move = lure_walk(order, e, one.stand)
    if move then
      return move
    end
  end
  return nil
end

-- Her move to the home of `order`: stood at once there.
local function go_home(order, e)
  local home = home_of(order)
  return u.distance(e.position, home) <= u.ARRIVE and { stand = true } or { walk = home }
end

-- Whether member `cid`'s heal at the home (heal_first) still runs: marked at her last look.
local function heals_first(order, cid)
  local mark = order.unhealed and order.unhealed[cid]
  return mark ~= nil and game.tick - mark.last <= threat.LOOK_TICKS
end

-- Her move while the attack waits for her heal (module header): not healed (HEAL_SHARE), back at the
-- order's home to heal there; healed, nil (and her heal's start forgotten). Not healed within her heal's
-- time (combat_threat.heal_ticks: the units keep her from it) over an unbroken run of her looks -- a
-- look passed without this move (a flight, another stage) starts it afresh --, false and why: the
-- order cannot go on.
local function heal_first(order, cid, e)
  order.unhealed = order.unhealed or {}
  if e.health >= threat.HEAL_SHARE * e.max_health then
    order.unhealed[cid] = nil
    return nil
  end
  local mark = heals_first(order, cid) and order.unhealed[cid] or { since = game.tick }
  mark.last = game.tick
  order.unhealed[cid] = mark
  local since = mark.since
  if game.tick - since > threat.heal_ticks(e) then
    return false, string.format("the units keep #%d from healing (%d %% of her health after %d ticks)",
      cid, math.floor(100 * e.health / e.max_health), game.tick - since)
  end
  return go_home(order, e)
end

-- the states of her combat loop in which a member is out of the group's attack
local OUT = { flee = true, wait = true, heal = true }

local function state_of(cid)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  return rec and rec.state
end

function M.heals(order)
  for cid in pairs(order.members) do
    if state_of(cid) == "heal" or heals_first(order, cid) then
      return true
    end
  end
  return false
end

-- Whether member `other` is out of the reach of a fight at her body `e` (her watch): in a camp's fight
-- wherever it stands so -- both come back to the gather point --, in a nest's while it fights there.
local function apart(order, other, e)
  local body = u.body(other)
  local counts = order.camp ~= nil or state_of(other) == "engage"
  return counts and body ~= nil and u.distance(body.position, e.position) > threat.WATCH
end

function M.held(order, cid, e)
  for other in pairs(order.members) do
    if other ~= cid and (OUT[state_of(other)] or heals_first(order, other) or apart(order, other, e)) then
      return true
    end
  end
  return false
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

-- Her move back to a turret her stands in this camp's fight left behind, or nil: none, or one that does not
-- come down (told by its pick-up; after the order it is her pick-up task's).
local function take_back(order, cid, e)
  local stuck = order.waits and order.waits[cid]
  return not stuck and place.pickup(order, cid, e) or nil
end

-- Her move in a camp's fight: fled from below the reserve; her turrets of its last fight taken back first,
-- for the next one may need them; then to its centre (the loop engages its units as the order's expected
-- fight), or -- none left there -- to where her watch holds the last place of a unit the camp still books
-- (roam_book.last_place): seen gone from there too, it is the camp's no more.
local function camp_move(order, cid, e)
  local centre = { x = order.camp.x, y = order.camp.y }
  if e.health < threat.RESERVE_SHARE * e.max_health then
    return { flee = centre }
  end
  local back = take_back(order, cid, e)
  if back then
    return back
  end
  local last = roam_book.last_place(game.surfaces[order.si], order.camp)
  if last then
    local off = threat.WATCH - roam_members.MILLS
    return u.distance(e.position, last) <= off and { stand = true }
      or { walk = u.toward(last, e.position, off - u.ARRIVE) }
  end
  return u.distance(e.position, centre) <= u.ARRIVE and { stand = true } or { walk = centre }
end

-- Her technique's step `move` round the worm `target` booked, `off` tiles off it (`was`: the last one, her
-- place read at this look: nest_clear_reads.fought_worm, whether the worm's spit is the technique's own):
-- `line` a move that keeps one direction, a walk, or none; `moving` the last look that found her moved.
local function book_step(order, cid, e, target, off, was, move)
  local q, line = target.entity.position, (move.walk or move.stand) ~= nil
  local read = was and was.tick == game.tick
  local moving = read and was.moving or nil
  if not (read or line) then
    moving = game.tick
  end
  order.technique_step[cid] = { unit = target.entity.unit_number, x = q.x, y = q.y, off = off, line = line,
    at = { x = e.position.x, y = e.position.y }, tick = game.tick, booked = game.tick, moving = moving }
end

-- Her move at a structure (a spawner, or a worm by its technique; `was`: her last look's step round it):
-- false and why when the order cannot go on.
local function at_structure(order, cid, e, target, nums, was)
  local move, why = worm_fight.move(order, cid, e, target, nums)
  if move == false then
    return move, why
  elseif move ~= nil then
    book_step(order, cid, e, target, move.off or worm_fight.stand_off(order, e, nums), was, move)
    return move, why
  end
  if target.distance <= nums.range then
    return { target = target.entity }
  end
  -- (her walk may end anywhere within its arrival of its goal: within her gun's range all the same)
  return { walk = u.toward(target.entity.position, e.position, nums.range - u.ARRIVE) }
end

-- Whether she heals before her next step at the target: out of its reach, or in a worm's when a fight with
-- units broke her technique's steps off (`was`: her last one), until she is out of it.
local function heals_now(order, cid, e, target, was)
  if target.distance > threat.structure_reach(target.entity.name, e) then
    return true
  end
  local broken = heals_first(order, cid) or not (was and game.tick - (was.booked or 0) <= threat.LOOK_TICKS)
  return target.entity.type == "turret" and broken
end

-- Her step out of the attacked worm's reach, booked as its fight's; nil out of it.
local function out_of_reach(order, cid, e, target, was)
  local out = worm_fight.leave(order, cid, e, target.entity)
  if out then
    book_step(order, cid, e, target, target.distance, was, out)
  end
  return out
end

-- Her rest `move` off the worms' reach: out of the attacked one's by her steps; a walk that enters one's
-- keep-off is not begun, she waits where she is. Either would be a danger fled, the end of the whole
-- group's attack.
local function off_worms(order, cid, e, target, move, was)
  local out = out_of_reach(order, cid, e, target, was)
  if out then
    return out
  end
  local crossed = move.walk
    and flight_way.nest_on_leg(e, e.position, move.walk, backline_way.own_spawners(order), true)
  return crossed and { stand = true } or move
end

-- Her walk to the backline's home before a round or for a rest, off the nest's standing worms; nil with no
-- way in time.
local function way_home(order, cid, e)
  local bodies = {}
  for _, worm in ipairs((standing(order, order.backline.home))) do
    bodies[#bodies + 1] = worm.entity
  end
  return home_way.move(order, cid, e, bodies, function(worm)
    return worm_fight.clear_of(e, worm)
  end)
end

-- Her rest `move`, off the worms' reach: home round the nest where a backline has one -- a stand on the
-- nest's far side, the straight way home crossing it, let its units gather on her alone --, else off_worms.
-- Each rest's way has a time of its own (order.rest_look: her last look at rest).
local function rest_way(order, cid, e, target, move, was)
  order.rest_look = order.rest_look or {}
  local last = order.rest_look[cid]
  order.rest_look[cid] = game.tick
  if order.backline and not (move.walk and last and game.tick - last <= 2 * threat.LOOK_TICKS) then
    home_way.done(order, cid)
  end
  local way = order.backline and move.walk and way_home(order, cid, e)
  if way then
    return out_of_reach(order, cid, e, target, was) or way
  end
  return off_worms(order, cid, e, target, move, was)
end

-- A rest of hers that is over closed: the next round's way home has its own time.
local function rest_over(order, cid)
  if order.rest_look and order.rest_look[cid] then
    order.rest_look[cid] = nil
    home_way.done(order, cid)
  end
end

-- Her move while the attack on `target` rests: healed first (heal_first) -- in the lure (`units`) wherever
-- she stands, else when heals_now --, then held for another member, in either off the worms' reach
-- (`was`: her last look's step); or nil (false and why: the order cannot go on).
local function rests(order, cid, e, units, target, was)
  local move, why
  if units or heals_now(order, cid, e, target, was) then
    move, why = heal_first(order, cid, e)
  end
  if move == nil and M.held(order, cid, e) then
    move = go_home(order, e)
  end
  return move and rest_way(order, cid, e, target, move, was) or move, why
end

-- Whether every other member of `order` than `cid` is at the backline's home, out in the lure already, or
-- has no unit her own gun can lure.
local function others_ready(order, cid)
  for other in pairs(order.members) do
    local body, rec = other ~= cid and u.body(other), lures.under_way(order, other)
    if body and not (rec and (rec.out or rec.none) or place.at_backline(order, body)) then
      return false
    end
  end
  return true
end

-- Her move before a lure begins: home, round the arc, and there till the others are ready -- one who set
-- out alone, from where her last flight ended, met the whole nest without the other and with no turret
-- behind her; nil once it begins (`own`.out: her record, nest_lure), or when no way leads home
-- (nest_way_home: she counts as out, the others wait for her no longer; `rest`: next_round).
local function muster(order, cid, e, own, rest)
  if not place.armed(order) then
    return rest(go_home(order, e)) -- (the other member fills hers: no lure before one stands armed)
  elseif own.out then
    return nil
  elseif not place.at_backline(order, e) then
    local move = way_home(order, cid, e)
    return move and rest(move) or nil
  end
  home_way.done(order, cid)
  return not others_ready(order, cid) and go_home(order, e) or nil
end

-- Her move while units live: her turrets that shot their magazines off filled again, then the lure; false and
-- why when the order cannot go on. `rest`(move): a move of hers in no attack, off the worms' reach.
local function next_round(order, cid, e, nums, rest)
  local rec, fought = lures.look(order, cid)
  local move, why
  if order.backline then
    move, why = rearm.refill(order, cid, e, fought)
    if move == false and place.armed(order) then
      move, why = nil, nil -- (no way to one of them: the others are refuge enough)
    end
  end
  if move or (rec.shot and place.at_backline(order, e)) then
    rec.out, rec.shot = nil, nil
  end
  if move ~= nil then
    return move, why
  end
  local found = lurable(order, e, nums)
  rec.none = #found == 0
  if rec.none then
    home_way.done(order, cid)
    return nil -- (no unit to lure: no way home from the worm she fights)
  end
  move = muster(order, cid, e, rec, rest)
  if move then
    return move
  end
  home_way.done(order, cid)
  move = lure(order, e, nums, found)
  rec.out, rec.shot = true, rec.shot or (move ~= nil and move.target ~= nil)
  return move
end

function M.move(order, cid, e, nums)
  if order.camp then
    return M.held(order, cid, e) and go_home(order, e) or camp_move(order, cid, e)
  end
  order.technique_step = order.technique_step or {}
  local was = order.technique_step[cid]
  order.technique_step[cid] = nil
  local target = M.target(order, e)
  if not target then
    return place.pickup(order, cid, e) or { stand = true } -- (every structure killed)
  end
  local units = M.stage(order) == "units"
  local move, why = rests(order, cid, e, units, target, was)
  if move ~= nil then
    return move, why
  end
  rest_over(order, cid)
  local reserve = math.max(threat.RESERVE_SHARE * e.max_health, exit_damage(order, e, nums))
  if e.health < reserve then
    return { flee = target.entity.position }
  end
  if units then
    move, why = next_round(order, cid, e, nums, function(rest)
      return out_of_reach(order, cid, e, target, was) or rest
    end)
  else
    home_way.done(order, cid) -- (no unit live: the round is over)
  end
  if move ~= nil then
    return move, why
  end
  if order.backline and not units then -- (between the rounds: no unit live)
    move = place.place_move(order, cid, e, true) or repair.move(order, cid, e, repair.damaged(order, e))
    if move then
      return move
    end
  end
  return at_structure(order, cid, e, target, nums, was)
end

return M

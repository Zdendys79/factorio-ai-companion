-- Whether the members of a clearing's order fight together, and where they meet when not (factorio-ai
-- docs/combat.md 3.5; P28: in an attack the companions stay one group from the first shot to the last) -- for
-- commands/nest_fight.lua, which leads each of them there, and combat_loop.lua, whose fights lean that way.
--
-- Why: one whom the others' guns do not reach fights a nest's units alone, and falls to them. The order says
-- whether the group is together, not each member: judged for herself, two sent each other to and fro.
-- What:
-- - look(order): the order's one look at it, before its members move (nest_clear):
--   order.parted: the two members farthest apart are farther than the group's shortest gun reaches; over once
--   they are within NEAR_SHARE of that;
--   order.meet = {x, y, home, busy}, or nil: the point all of them come to: the order's home (`home`) while
--   one of them is busy (`busy`), so none is left alone at her work and none fights without her; else, while
--   they are parted, the first of the points (meeting) all of them reach -- kept until somebody is there, for
--   a goal that moves at every look stops a walk; none while all stand at the target: they circle it, or come
--   out of a worm's range after a throw, toward each other (turn); none reached: they go on at the one target
--   they share, but home where they do not see each other (combat_threat.WATCH) and all have a way there
--   (home_reached);
-- - works(order, cid, does): her move of this look is work of her own that holds the group, told as `does`;
-- - waits_for(order, cid): a member other than `cid` who is busy, and what she does, or nil: in flight,
--   waiting at a refuge or healing (her combat loop), at work of her own (works), on her way to load the
--   backline for more units (nest_backline_rearm.loading), or out of rounds which another one holds
--   (nest_supply) -- not while she takes a turret of her own inside the nest back for its magazines;
-- - sets(order, cid): her move of this look sets a turret inside the nest, or takes one of a camp's fight
--   back (nest_camp_fight); goes_on(order, cid, e): whether she goes on with that while the others come to
--   the meeting point: one of them does, her spot in sight of it -- all called off it at once came back to
--   it together and parted there again, over and over;
-- - out_of_rounds(order, cid, e): a member other than `cid` who flees with no round left, and the place from
--   which the gun of `cid` meets the unit nearest to her of those she fled -- one at rest on her way home
--   drives her off again and again --, else her own; nil with none, or `cid` there;
-- - before(order, members, places, way): where the `members` ({cid, e}) of an `order` not given yet meet
--   first, and the way of each there ([cid] = its points): of the middle of the two farthest apart, the
--   members' places and `places` ({x, y}) the one whose longest `way`(member, point) (its points, or nil) is
--   the shortest; nil with none all of them have a way to;
-- - meet(cid): the point `cid`'s order meets at now, or nil;
-- - hold(order, cid, e, barred): the move of her body `e` while a group on its way bars the walk of a member
--   to the gather point (`barred`: hers, now): all who are on that walk wait at one place out of its sight
--   (before), never each where it came upon her; nil: nobody's is barred, no such place or only one on the
--   walk, she is at the gather point out of its sight, or the base's defence, which looks itself for where
--   its members meet (base_defence.follow).
-- order.own_work = {[cid] = {does, tick}}; order.sets = {[cid] = tick}; order.turned: what their circles were
-- turned for last (turn).
local u = require("commands.init")
local arms = require("commands.combat_arms")
local dodge = require("commands.combat_dodge")
local flight_way = require("commands.combat_flight")
local ground = require("commands.combat_flight_ground")
local gathering = require("commands.nest_gather")
local arrival = require("commands.nest_arrival")
local lures = require("commands.nest_lure")
local home_way = require("commands.nest_way_home")
local nearest = require("commands.nearest")
local place = require("commands.nest_backline_place")
local rearm = require("commands.nest_backline_rearm")
local stages = require("commands.nest_stage")
local supply = require("commands.nest_supply")
local threat = require("commands.combat_threat")
local walks = require("commands.walk")
local worm_fight = require("commands.nest_worm_fight")

local M = {}

local HELP_AT = 8 -- tiles off what one who flees unarmed fled: inside every gun's range, before its bite
local NEAR_SHARE = 2 / 3 -- of the shortest gun's range: near enough not to part again at the next step

-- the states of her combat loop in which a member is out of the group's attack
local OUT = { flee = true, wait = true, heal = true }

local function state_of(cid)
  local rec = storage.combat_loop and storage.combat_loop[cid]
  return rec and rec.state
end

function M.works(order, cid, does)
  order.own_work = order.own_work or {}
  order.own_work[cid] = { does = does, tick = game.tick }
end

-- What member `cid` does that the others wait for (module header), or nil.
local function busy(order, cid)
  local state, work = state_of(cid), order.own_work and order.own_work[cid]
  if OUT[state] then
    return state
  elseif work and game.tick - work.tick <= threat.LOOK_TICKS then
    return work.does
  end
  local dry = supply.supplied(order, cid, stages.home_of(order)) and not place.inside(order, cid)
  return rearm.loading(order, cid) and "loads" or dry and "no round left" or nil
end

function M.waits_for(order, cid)
  for other in pairs(order.members) do
    local does = other ~= cid and busy(order, other)
    if does then
      return other, does
    end
  end
  return nil
end

function M.sets(order, cid)
  order.sets = order.sets or {}
  order.sets[cid] = game.tick
end

function M.goes_on(order, cid, e)
  if order.meet.home or u.distance(e.position, order.meet) > threat.WATCH / 2 then
    return false
  end
  local first
  for member, tick in pairs(order.sets or {}) do
    if game.tick - tick <= threat.LOOK_TICKS and (not first or member < first) then
      first = member
    end
  end
  return first == cid
end

-- Where the unit of those member `cid`, her body `e`, flees that is nearest to her stands; her own place with
-- none alive.
local function chaser_at(cid, e)
  local fled, alive = storage.combat_loop[cid].fled, {}
  for _, unit in ipairs(fled and fled.members or {}) do
    alive[#alive + 1] = unit.valid and unit or nil -- (of a dead one the game tells no position)
  end
  return (nearest.closest_in(alive, e.position) or e).position
end

function M.out_of_rounds(order, cid, e)
  for other in pairs(order.members) do
    local body = other ~= cid and state_of(other) == "flee" and u.body(other)
    local at = body and arms.is_spent(body) and chaser_at(other, body)
    if at and u.distance(at, e.position) > HELP_AT then
      return other, u.toward(at, e.position, HELP_AT - u.ARRIVE)
    end
  end
  return nil
end

-- The members of `order` who stand ({cid, e}), and the shortest range of their guns.
local function standing(order)
  local out = {}
  for cid in pairs(order.members) do
    local e = u.body(cid)
    if e then
      out[#out + 1] = { cid = cid, e = e }
    end
  end
  table.sort(out, function(a, b)
    return a.cid < b.cid
  end)
  return out, lures.shortest_gun(order) or math.huge
end

-- How far the one of `members` farthest from her is off `point`.
local function farthest(members, point)
  local far = 0
  for _, m in ipairs(members) do
    far = math.max(far, u.distance(m.e.position, point))
  end
  return far
end

-- The two of `members` farthest apart, and by how many tiles; nil with one alone.
local function widest(members)
  local far, one, other = -1, nil, nil
  for i, a in ipairs(members) do
    for j = i + 1, #members do
      local off = u.distance(a.e.position, members[j].e.position)
      if off > far then
        far, one, other = off, a, members[j]
      end
    end
  end
  return one, other, far
end

-- The structures of `order` standing, a list and a set by unit number.
local function own_parts(order)
  local parts, skip = stages.structures(order), {}
  for _, part in ipairs(parts) do
    skip[part.unit_number] = true
  end
  return parts, skip
end

-- Whether every one of `members` comes to `point` on a straight way off the structures of `order` and of
-- every other nest, and out of its worms' reach there: a rest within it would be left again at once. None in
-- water: each would stand at her own shore of it.
local function all_reach(order, members, point)
  if u.char_spot_blocked(members[1].e.surface, point) then
    return false
  end
  local parts, skip = own_parts(order)
  for _, m in ipairs(members) do
    local function clear(part)
      return worm_fight.clear_of(m.e, part)
    end
    for _, part in ipairs(parts) do
      if part.type == "turret" and u.distance(point, part.position) <= clear(part) then
        return false
      end
    end
    if not home_way.straight(m.e.position, point, parts, clear)
      or flight_way.nest_on_leg(m.e, m.e.position, point, skip) then
      return false
    end
  end
  return true
end

-- The place of the only one of `members` in an engagement, or nil.
local function fighter_at(members)
  local at, fighters = nil, 0
  for _, m in ipairs(members) do
    if state_of(m.cid) == "engage" then
      at, fighters = m.e.position, fighters + 1
    end
  end
  return fighters == 1 and at or nil
end

-- The places of `members` and `places`, the shortest farthest way first, before them the middle of `one` and
-- `other`, the two farthest apart.
local function meeting_points(members, one, other, places)
  local a, b = one.e.position, other.e.position
  local points = {}
  for i, m in ipairs(members) do
    points[i] = m.e.position
  end
  for _, point in ipairs(places) do
    points[#points + 1] = point
  end
  table.sort(points, function(p, q)
    return farthest(members, p) < farthest(members, q)
  end)
  table.insert(points, 1, { x = (a.x + b.x) / 2, y = (a.y + b.y) / 2 })
  return points
end

-- The first point all `members` of `order` reach: where the only one who fights stands, else one of the
-- meeting_points; or nil.
local function meeting(order, members, one, other)
  local points = meeting_points(members, one, other, {})
  local fighter = fighter_at(members)
  if fighter then
    table.insert(points, 1, fighter)
  end
  for _, point in ipairs(points) do
    if all_reach(order, members, point) then
      return { x = point.x, y = point.y }
    end
  end
  return nil
end

local function home_point(order, is_busy)
  local home = stages.home_of(order)
  return { x = home.x, y = home.y, home = true, busy = is_busy }
end

-- The home of `order` as the point its parted `members` meet at, or nil: with no backline, whose arc leads
-- round the nest, one of them has no way there -- each would wait on her own side of it.
local function home_reached(order, members)
  local home = home_point(order)
  return (order.backline or all_reach(order, members, home)) and home or nil
end

-- The point the parted `members` of `order` are on their way to, or nil: none yet, or one of them is there.
local function kept(order, members)
  local meet = order.meet
  if not meet or meet.busy then
    return nil
  elseif meet.home then
    return home_reached(order, members)
  end
  for _, m in ipairs(members) do
    if u.distance(m.e.position, meet) <= u.ARRIVE then
      return nil
    end
  end
  return meet
end

-- The place of the target all `members` of `order` stand at, in reach of a gun of `range` or of the worm it
-- is, or nil.
local function shared_target(order, members, range)
  local target = stages.target(order, members[1].e)
  local entity = target and target.entity
  for _, m in ipairs(entity and members or {}) do
    local near = entity.type == "turret" and worm_fight.clear_of(m.e, entity) or range
    if u.distance(m.e.position, entity.position) > near then
      return nil
    end
  end
  return entity and entity.position
end

-- The circles of the `members`: parted at the target (`at`), `one` and `other` turned toward each other, once
-- together again all one way. Only when that changes: a turn at every look would undo the dodge's own.
local function turn(order, members, at, one, other)
  local pair = at and one.cid .. " " .. other.cid or order.parted and "parted" or "together"
  if pair == order.turned then
    return
  end
  order.turned = pair
  if at then
    dodge.turn_together(at, one, other)
  elseif not order.parted then
    dodge.turn_alike(members)
  end
end

function M.look(order)
  local members, range = standing(order)
  local one, other, far = widest(members)
  order.parted = far > (order.parted and NEAR_SHARE or 1) * range or nil
  if M.waits_for(order, nil) then
    order.meet = home_point(order, true)
    return
  end
  local at = order.parted and shared_target(order, members, range)
  turn(order, members, at, one, other)
  if at or not order.parted then
    order.meet = nil
    return
  end
  order.meet = kept(order, members) or meeting(order, members, one, other)
    or far > threat.WATCH and home_reached(order, members) or nil
end

-- The way (`way`: before) of each of `members` to `point` and the length of the longest; nil: one has none.
local function ways_to(members, point, way)
  local ways, longest = {}, 0
  for _, m in ipairs(members) do
    local points = way(m, point)
    if not points then
      return nil
    end
    ways[m.cid], longest = points, math.max(longest, walks.way_length(m.e.position, points))
  end
  return ways, longest
end

function M.before(order, members, places, way)
  local one, other = widest(members)
  local best, best_ways, least = nil, nil, math.huge
  for _, point in ipairs(meeting_points(members, one or members[1], other or members[1], places)) do
    if farthest(members, point) < least and all_reach(order, members, point) then
      local ways, longest = ways_to(members, point, way)
      if ways and longest < least then
        best, best_ways, least = { x = point.x, y = point.y }, ways, longest
      end
    end
  end
  return best, best_ways
end

-- Whether member `m` is at the gather point of `order`, out of the sight of every group that bars its `walk`.
local function is_safe_there(order, m, walk)
  return arrival.there(order, m.e) and not ground.group_at(m.e, m.e.position, walk)
end

-- The members of `order` on its `walk` now: none who fetches for it, fights, goes to a fight, flees, rests or
-- is there already.
local function walkers(order, walk)
  local out = {}
  for _, m in ipairs((standing(order))) do
    local state = state_of(m.cid)
    local walks_on = not (OUT[state] or state == "engage" or state == "defend")
    if walks_on and storage.nest_clear[m.cid] == order and not is_safe_there(order, m, walk) then
      out[#out + 1] = m
    end
  end
  return out
end

-- The place where the `members` of `order` on its `walk` wait (hold): the one they are on their way to while
-- each still has a way there, else a new one; or nil.
local function hold_point(order, members, walk)
  local function way(m, point)
    return not flight_way.way_enters(m.e, { m.e.position, point }, walk) and { point } or nil
  end
  if #members < 2 then
    return nil
  elseif order.hold and ways_to(members, order.hold, way) then
    return order.hold
  end
  return (M.before(order, members, {}, way))
end

-- Whether her body `e` waits at the place `hold`: there, or where her walk to it ended (hold.ends[cid]),
-- given up too.
local function waits_at(hold, cid, e)
  hold.ends = hold.ends or {}
  if arrival.ended_at(cid, hold) then
    hold.ends[cid] = { x = e.position.x, y = e.position.y }
  end
  return u.distance(e.position, hold.ends[cid] or hold) <= u.ARRIVE
end

function M.hold(order, cid, e, barred)
  if order.defends then
    return nil
  elseif barred then
    order.barred = game.tick
  elseif not order.barred or game.tick - order.barred > threat.LOOK_TICKS then
    order.barred, order.hold = nil, nil
    return nil
  end
  local walk = gathering.walk_of(order)
  order.hold = hold_point(order, walkers(order, walk), walk)
  if not order.hold or is_safe_there(order, { e = e }, walk) then
    return nil
  elseif waits_at(order.hold, cid, e) then
    return { kind = "wait" }
  end
  return { walk = order.hold, kind = "to the others" }
end

function M.meet(cid)
  local order = storage.nest_clear and storage.nest_clear[cid]
  return order and order.phase == "fight" and order.meet or nil
end

return M

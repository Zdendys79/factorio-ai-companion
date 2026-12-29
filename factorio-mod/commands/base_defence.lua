-- The defence of the base by all companions together (factorio-ai docs/combat.md 3.6; P28: attacks and the
-- defence are always all companions together) -- for commands/nest_clear.lua, whose sweep asks it at every
-- look, and commands/combat_defend.lua, which leads home whoever has no part in a fight.
--
-- Why: judged by each companion for herself, a wave was too strong for every one of them; one went and fled,
-- the others worked on, and the wave took the base apart. The mod asks it, not the controller: a wave is over
-- before the controller's next cycles.
-- What: one question at every look -- do all living armed companions together, with the gun turrets they
-- carry and the base's loaded ones that reach the units, win against the units in the base and those that
-- come at it (commands/base_threats.lua; nest_camp_judge.judge)? Asked of each knot of them that stands
-- apart: a wave that came apart is fought part by part.
-- - won: the one order of the group (nest_order.of_camp, `order.defends`): all are taken from their work,
--   meet (ways_together) and fight as at any camp; no command of the controller's and no other attack ends
--   it, and it waits for no member's safety: the units are upon the base already. A lone companion is the
--   whole group, and where they win only without those short of rounds the others are (fighters). The units
--   of a wave are booked as a camp only then (roam_book);
-- - lost: no order; every armed one is called home from the danger (combat_defend), under the base's turrets
--   that face it, and what the fight lacks is asked of them. The units seen are booked as a group on its
--   way (roam_book): those nobody sees at the next look count still, and no order is given on the rest.
-- - refuge(surface, danger): where those a `danger` (base_threats.danger) calls home, the spawn in it, meet
--   off it (meets_off), or nil;
-- - look(): the question asked while no order is open; why the first fight that a kit
--   would win is not won and what it lacks, or nil;
-- - follow(order): the same question of the open one, at every look in every phase, or why it is not won:
--   more units than it was given against are judged anew before they are met. Its fight begins with those
--   who are where the units are, once they win it with the turrets there, the others coming to them, and
--   goes after the units; while the group still meets, the place and the ways there move off units that walk
--   onto them;
-- - camp_order(x, y): the controller's order of the camp at (x, y): why it is not won and what is lacking,
--   BUSY when it was given, or nil: no camp in the base.
-- storage.base_defence_told = {[the danger's id and why] = true}: why no order was given at the last look
-- (tell).
local u = require("commands.init")
local ArmsKeep = require("commands.arms_keep")
local approach = require("commands.nest_approach")
local threats = require("commands.base_threats")
local attack_hot = require("commands.attack_hot")
local gathering = require("commands.nest_gather")
local giving = require("commands.nest_order")
local ground = require("commands.combat_flight_ground")
local guard_need = require("commands.guard_need")
local lures = require("commands.nest_lure")
local nearest = require("commands.nearest")
local knots_of = require("commands.roam_knots")
local roam_book = require("commands.roam_book")
local camp_judge = require("commands.nest_camp_judge")
local safety = require("commands.nest_safety")
local seen_map = require("commands.seen_map")
local strengths = require("commands.nest_strength")
local threat = require("commands.combat_threat")
local together = require("commands.nest_together")

local M = {}

M.BUSY = "busy: the group fights the units in the base"

-- The armed ones of the companions: the group that defends.
local function armed()
  local out = {}
  for _, m in ipairs(safety.members()) do
    out[#out + 1] = m.kit and m or nil
  end
  return out
end

-- Why `group` does not win against `target` and what it lacks, or nil and the plan of the fight.
local function judged(group, target)
  local names = target.names
  if target.camp then
    names = strengths.names(target.camp, names)
  end
  local beside = guard_need.standing_at(group[1].e.surface, target)
  local why, need, plan = camp_judge.judge(group, names, 1, beside)
  return why, why and need or plan
end

-- Those of `group` whose rounds hold their part of the fight refused for `need`, or nil: a refusal for
-- anything else, or nobody's do.
local function with_rounds(group, need)
  if not (need and need.kind == "ammo") then
    return nil
  end
  local short, out = { [need.member] = true }, {}
  for _, one in ipairs(need.more or {}) do
    short[one.member] = true
  end
  for _, m in ipairs(group) do
    out[#out + 1] = not short[m.cid] and m or nil
  end
  return #out > 0 and out or nil
end

-- Who of `group` fights `target` -- all of them, but where they win only without those short of rounds the
-- others: spent rounds keep nobody else from the defence, as one with no round is no member at all -- and the
-- plan of that fight; or nil, why all of them do not win and what they lack. What the fight takes is asked of
-- `everyone` (arms_asks), of those left out too.
local function fighters(group, target, everyone)
  local about = target.camp and { camp = target.camp.id } or { attack = target.attack }
  local why, plan = judged(group, target)
  ArmsKeep.note_asks(about, everyone)
  local members, lost, theirs = group, why, plan
  while lost do
    members = with_rounds(members, theirs)
    if not members then
      return nil, why, plan
    end
    lost, theirs = judged(members, target)
  end
  ArmsKeep.note_asks(about, everyone)
  return members, theirs
end

-- The way of body `e` to `q` that leads no deeper into the circle round `place` ({x, y, radius}) of
-- `place`.sight tiles (nil: its radius) nor into another danger, straight or by one point round it
-- ({x, y}..., `q` the last); nil: none.
local function way_round(e, q, place)
  local walk = { purpose = "fight", goal = { x = place.x, y = place.y, spread = place.radius } }
  local off = place.sight or place.radius
  local function clear(from, to)
    return not (ground.leg_enters(from, to, place, off) or ground.way_enters(e, { from, to }, walk))
  end
  local at = e.position
  if clear(at, q) then
    return { q }
  end
  local via = gathering.detour_off(e, at, q, place, clear)
  return via and { via, q }
end

-- Where `group` meets for `order` out of the watch round `place` ({x, y, radius}), and the way of each there
-- (way_round; [cid] = its points): met one by one on the way they would fall one by one. The places just past
-- that watch on each one's own side count too: in a base no larger than it nobody stands out of it. Or,
-- `standing`, where they stand together already; nil: nowhere.
local function meets_off(order, group, place, standing)
  local edges = {}
  for i, m in ipairs(group) do
    edges[i] = u.toward(place, m.e.position, place.radius + u.ARRIVE)
  end
  return together.before(order, group, edges, function(m, q)
    if standing and u.distance(m.e.position, q) <= threat.SIGHT then
      return { q }
    end
    return u.distance(q, place) > place.radius and way_round(m.e, q, place) or nil
  end)
end

-- The watch of the units of `target` as the place the group's ways lead round (way_round).
local function watch_round(target)
  local sight = target.camp and target.camp.radius or target.spread + threat.SIGHT
  return { x = target.x, y = target.y, radius = target.spread + threat.WATCH, sight = sight }
end

-- The ways of `group` to where they meet (meets_off) -- out of the units' watch, on ways out of their sight:
-- kept off their whole watch, one went half round a small base while they ate it --, or, no unit on its way
-- through the base (none hits it), the gather point of any camp's order (nest_approach.site); nil and why
-- with neither.
local function ways_together(order, group, target)
  local gather, ways = meets_off(order, group, watch_round(target), true)
  order.gather = gather
  if gather then
    return ways
  elseif attack_hot.hot(order.si) then
    return nil, "no gather point: no place out of the watch of its units that all of them reach"
  end
  local found, barred = approach.site(order, group)
  return found and found.ways, found and found.why or barred
end

-- The members of `group` with a way to where `order` gathers -- never one of several alone --, and the ways;
-- or nil and why.
local function coming(order, group, target)
  local ways, why = ways_together(order, group, target)
  local out = {}
  for _, m in ipairs(ways and group or {}) do
    out[#out + 1] = ways[m.cid] and m or nil
  end
  if #out == 0 or (#out == 1 and #group > 1) then
    return nil, why
  end
  return out, ways
end

-- The units of the wave `target` booked as a camp now, `order` its fight's; false: they stand in none.
local function booked(surface, order, target)
  roam_book.note(surface.index, target.group, true)
  local rec = roam_book.camp_at(surface.index, target)
  local camp = rec and roam_book.camp_of(roam_book.id_of(rec))
  if camp then
    order.camp.id, order.camp.radius = camp.id, camp.radius
  end
  return camp ~= nil
end

-- The order of the defence against `target` given to those of the armed `everyone` who fight it (true), or
-- nil, why not and what is lacking.
local function defend(surface, everyone, target)
  local camp = target.camp or { x = target.x, y = target.y, radius = target.spread + threat.WATCH }
  local inside = giving.in_nest(surface, camp)
  if inside then
    return nil, inside
  end
  local group, plan, need = fighters(everyone, target, everyone)
  if not group then
    return nil, plan, need
  end
  local order = giving.of_camp(surface, camp, game.forces.player.get_spawn_position(surface))
  order.defends = true
  local members, ways = coming(order, group, target)
  if not members then
    return nil, ways
  elseif #members < #group then
    members, plan, need = fighters(members, target, everyone)
    if not members then
      return nil, plan, need
    end
  end
  if not (target.camp or booked(surface, order, target)) then
    return nil, "gone: its units stand in no camp"
  end
  return giving.start_camp(order, members, ways, target.names, target.units, plan)
end

-- Why no order was given against `target` logged when it is another reason (its first word) than those
-- `before` holds of it, and kept in `told`.
local function tell(target, why, before, told)
  local key = target.id .. " " .. (why:match("^%a+") or why)
  if not (before[key] or told[key]) then
    log(string.format("[ai-companion] [defence] tick=%d %s at (%.0f,%.0f) not fought: %s", game.tick,
      target.id, target.x, target.y, why))
  end
  told[key] = true
end

-- The armed members of `order`.
local function members_of(order)
  local out = {}
  for _, m in ipairs(armed()) do
    out[#out + 1] = order.members[m.cid] and m or nil
  end
  return out
end

-- The units of the camp of `order` in sight now, wherever they walked to: a camp of the base does not stay.
local function own_units(surface, order)
  local own = {}
  for _, one in pairs(roam_book.members_of(order.camp.id)) do
    local at = one.entity.position
    own[#own + 1] = seen_map.in_sight(surface, at.x, at.y) and one.entity or nil
  end
  return own
end

-- Those of the units `own` within `off` tiles of `at`.
local function within(own, at, off)
  local near = {}
  for _, unit in ipairs(own) do
    near[#near + 1] = u.distance(unit.position, at) <= off and unit or nil
  end
  return near
end

-- Of the units `own` of `order` those that make its horde: the ones round where it goes, or, most of them
-- gone from there, the ones round the largest knot of them. One that ran far off, in a radar's sight, widens
-- no place the group (`e`: the body of one of it) meets or fights at.
local function horde_of(order, e, own)
  local there = within(own, order.camp, order.camp.radius + threat.WATCH)
  if 2 * #there >= #own then
    return there
  end
  local most = {}
  for _, part in ipairs(knots_of.knots(threat.group_from(e, own))) do
    most = #part > #most and part or most
  end
  local round = within(own, threat.group_of(most, 0), threat.WATCH)
  return #round > 0 and round or threat.entities_of(most) -- (none in the middle of a ring of them)
end

-- Where `order` goes from now on: to `at`.
local function goes_to(order, at)
  order.x, order.y = at.x, at.y
  order.camp.x, order.camp.y = at.x, at.y
end

-- Its fight with none of its units `own` left in its guns' reach of where it goes: to the nearest of them --
-- not at every look, a goal that moves stops a walk.
local function fight_goes_on(order, own)
  order.seen = #own > 0 or nil -- (nest_camp_fight)
  local unit = nearest.closest_in(own, order.camp)
  if unit and u.distance(unit.position, order.camp) > (lures.shortest_gun(order) or 0) then
    goes_to(order, unit.position)
  end
end

-- Why `group`, the armed members of `order`, does not win against the units it meets now, more than the order
-- was given against, and what they lack; nil: it wins, and reckons with them from now on.
local function outgrown(surface, order, group)
  local place = { x = order.x, y = order.y, spread = math.max(0, order.camp.radius - threat.WATCH) }
  place.camp = order.camp
  local names, count = threats.met(surface, group, place)
  place.names = names
  if count <= order.camp.units then
    return nil
  end
  local why, plan = judged(group, place)
  if why then
    return string.format("%d units come, it was given against %d: %s", count, order.camp.units, why), plan
  end
  giving.reckon_camp(order, group, names, count, plan)
  return nil
end

-- The members of `group` who stand where the units `own` of `order` are, as one group: one of these within
-- their sight, and the one the units come upon first within the reach of the order's guns.
local function present(order, group, own)
  local seeing, first, least = {}, nil, threat.SIGHT
  for _, m in ipairs(group) do
    local unit = nearest.closest_in(own, m.e.position)
    local far = unit and u.distance(unit.position, m.e.position)
    if far and far <= threat.SIGHT then
      seeing[#seeing + 1] = m
      if not first or far < least then
        first, least = m, far
      end
    end
  end
  local out, reach = {}, lures.shortest_gun(order) or 0
  for _, m in ipairs(seeing) do
    out[#out + 1] = u.distance(m.e.position, first.e.position) <= reach and m or nil
  end
  return out
end

-- The fight of `order` begun by those of `group` who stand where its units `own` are, once they win it with
-- the turrets there: the others come to them. Else why all of them, there already, do not win and what they
-- lack; nil: some are on their way.
local function begun_by_those_there(surface, order, group, own)
  local there = present(order, group, own)
  if #there == 0 then
    return nil
  end
  local seen = threat.group_from(there[1].e, own)
  local target = { x = seen.x, y = seen.y, spread = seen.spread, camp = order.camp }
  target.names, target.units = threats.met(surface, there, target)
  local why, need = judged(there, target)
  if not why then
    log(string.format("[ai-companion] [defence] tick=%d %d of %d are at its units and win: the fight begins",
      game.tick, #there, #group))
    strengths.begin(order)
  elseif #there == #group then
    return string.format("%d units where all of them stand: %s", target.units, why), need
  end
  return nil
end

-- Whether the units standing at `seen` ({x, y, spread}), well off where the ways of `group` for `order` were
-- laid round them, have the rest of one of these ways in their sight now.
local function on_a_way(order, group, seen)
  if u.distance(seen, order) <= threat.SIGHT / 2 then
    return false
  end
  local sight = watch_round(seen).sight
  for _, m in ipairs(group) do
    local from = m.e.position
    for _, point in ipairs(order.ways and order.ways[m.cid] or {}) do
      if ground.leg_enters(from, point, seen, sight) then
        return true
      end
      from = point
    end
  end
  return false
end

-- Where `group` still meets for `order`, and the ways there, laid anew out of the watch of its units `own`
-- once one of them is in sight of that place or they walked onto a way there: a member alone would walk into
-- them. Where they were to, with no such place. (Her walk keeps out of their sight: nest_gather.)
local function meets_elsewhere(order, group, own)
  local near = nearest.closest_in(own, order.gather)
  if not near then
    return
  end
  local seen = threat.group_from(group[1].e, own)
  local onto_a_way = on_a_way(order, group, seen)
  if u.distance(near.position, order.gather) > threat.SIGHT and not onto_a_way then
    return
  end
  local point, ways = meets_off(order, group, watch_round({ x = seen.x, y = seen.y, spread = seen.spread }))
  -- (the same place again, and no way there barred: there is no better one)
  if point and (onto_a_way or u.distance(point, order.gather) > u.ARRIVE) then
    goes_to(order, seen)
    order.gather, order.ways = point, ways
    log(string.format("[ai-companion] [defence] tick=%d %d of its units came to where they meet or a "
      .. "way there: now at (%.0f,%.0f)", game.tick, #own, point.x, point.y))
  end
end

-- The one look at the open `order` of the defence, in every phase (module header). Why its fight is not won
-- against what its members meet now and what they lack, or nil.
function M.follow(order)
  local surface, group = game.surfaces[order.si], members_of(order)
  if #group == 0 then
    return nil -- (their rounds end it: nest_clear)
  end
  local why, need = outgrown(surface, order, group)
  local own = own_units(surface, order)
  local horde = horde_of(order, group[1].e, own)
  if not why and order.phase == "gather" then
    why, need = begun_by_those_there(surface, order, group, horde)
  end
  if why then
    return why, need
  elseif order.phase == "fight" then
    fight_goes_on(order, own)
  else
    meets_elsewhere(order, group, horde)
  end
  return nil
end

function M.look()
  local group = next(giving.orders()) == nil and armed() or {}
  local surface = group[1] and group[1].e.surface
  if not surface or surface.peaceful_mode then
    return nil
  end
  local short, lacks
  local before, told = storage.base_defence_told or {}, {}
  storage.base_defence_told = told
  for _, target in ipairs(threats.targets(surface, group)) do
    local ok, why, need = defend(surface, group, target)
    if ok then
      return nil
    end
    if need and need.item and not lacks then
      short, lacks = why, need
    end
    tell(target, why, before, told)
    if not target.camp then
      roam_book.note(surface.index, target.group, false)
    end
  end
  return short, lacks
end

function M.refuge(surface, danger)
  if danger.refuge == nil then -- (kept with this tick's danger: every place of a task's asks)
    local order = giving.of_camp(surface, danger, game.forces.player.get_spawn_position(surface))
    local group = armed()
    danger.refuge = group[1] and (meets_off(order, group, danger)) or false
  end
  return danger.refuge or nil
end

function M.camp_order(x, y)
  local group = armed()
  local surface = group[1] and group[1].e.surface
  local rec = surface and roam_book.camp_at(surface.index, { x = x, y = y })
  local camp = rec and roam_book.camp_of(roam_book.id_of(rec))
  for _, target in ipairs(camp and not surface.peaceful_mode and threats.targets(surface, group) or {}) do
    if target.camp and target.camp.id == camp.id then
      local ok, why, need = defend(surface, group, target)
      return nil, ok and M.BUSY or why, need
    end
  end
  return nil
end

return M

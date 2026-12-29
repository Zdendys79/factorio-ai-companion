-- Where a companion flees to (factorio-ai docs/combat.md 3.4, 3.7; commands/combat_loop.lua):
-- away from the threat, towards her haven (commands/combat_haven.lua: our armed turrets, the companion with
-- whom she kills it, her base), two who flee from one group to one goal
-- -- none: away only; turned off every seen nest's reach (P28: the nest book and the structures in
-- her sight now -- never the unseen map), never farther than the flight's reach; a goal within any
-- such structure's keep-off (combat_threat.structure_reach) is never picked, not even as the least
-- threatened. The ground reads (in_danger to way_enters: combat_flight_ground.lua) and wave_safe
-- (combat_haven.lua) are re-exported.
--   in_danger(e, p, wave_extra, skip) -- the nearest seen nest structure (but those `skip`
--                               holds by unit: a clearing's) whose keep-off for her body `e`
--                               (combat_threat.structure_reach) point `p` lies within, else a
--                               wave at the base whose area (commands/attack_book.lua) + her watch
--                               (+ wave_extra) holds it, or nil
--   nest_danger(e, p, skip)  -- the same, the seen nests' only (no wave)
--   escapes(e, group)        -- whether she outruns `group`: its fastest unit is no faster than
--                               her, or gains less over its pursuit time than the gap to its
--                               nearest unit
--   at_bay(e, group)         -- her body `e` as a fight's reckoning reads it, which keeps her reserve: from
--                               units that see her and that she does not escape with the reserve on
--                               top of her health, for no flight succeeds: her whole health is the bar
--   turret_refuge(e, reach, group) -- the armed gun turret of hers within `reach` off every seen
--                               nest's danger -- with `group`, a flight's from it: that lies away
--                               from its units (off_units) and where she survives them (saved_at):
--                               one her straight way to is safe (way_clear:
--                               a worm's reach is no way to a refuge) before any other, then the
--                               one with the most of them in its fire (wave_way.cover; the nearest
--                               of those), whatever units round it (P28: from faster units a flight
--                               goes to our turrets, a backline's among them); and whether its way
--                               is safe
--   turret_near(e, group)    -- the armed turret of ours in the reach of her flight from `group`, or nil:
--                               the one she stands at (STAND) where she survives it, else the
--                               refuge refuge_of would give her there (turret_refuge)
--   refuge_of(cid, e, rec, flight, group, backed, may_arm) -- the one chooser of a flight's refuge
--                               from units (P28): her backline's home (`backed`), else our armed
--                               turret with the most cover (turret_refuge; the one the companion who
--                               flees from them too runs to: joint_turret) -- from units faster
--                               than her (faster: however far off they first see her, they follow
--                               her past any goal but one that kills them), or once the fight's
--                               flight was renewed --, else, from units faster than her and no
--                               stuck flight, the nearest armed guard (`may_arm`) with whom she
--                               kills them (fought_beside), her straight way nearer to none of them,
--                               booked as flight.guard -- before a turret her way to is not safe --,
--                               and with none of them the nearest armed turret of the whole base
--                               where she survives them (far_turret): only there does something
--                               kill them --, each only away from the units
--                               (off_units); none for a flight off a place (a nest's reach, acid:
--                               its goal is off it). Kept while she is on her way to it, chosen
--                               anew at it (STAND): never a goal she stands on
--   flight_ticks(e, tiles, group) -- the ticks a flight of `tiles` from `group` may take: WALK_SLACK x
--                               her run and the units' pursuit time
--   to_a_turret(e, flight)   -- whether armed turrets of ours hold the flight's refuge, in its reach from
--                               where she is: one farther off saves nobody whom the units outrun
--   refuge_lost(e, rec, group, backed, stand_tiles) -- whether her flight's armed refuge
--                               (flight.armed_refuge) is one no more: no armed turret of hers
--                               holds it (her backline no longer armed, `backed`; its turret
--                               emptied or destroyed), more came than she survives there, at it
--                               too, or -- she not yet at it -- it lies toward the units (home:
--                               combat_chasers.home); or its guard went away (loop: flight away)
--   at_refuge(cid, e, home, stand, may_arm, group) -- the place of the refuge she stands within
--                               `stand` tiles of -- her backline's home (`home`), a gun turret
--                               (against `group` only one where she survives it) or an armed guard
--                               she may join --, or nil: whether she stays: combat_engage_rule.stays
--   hold_goal(cid, e, rec, group, may_join, backed) -- where a held flight goes: its refuge
--                               (farther than ARRIVE) or nil, and its way off or nil (function)
--   faster(e, group)         -- whether units of `group` run faster than her (the prototypes'
--                               speeds): whatever their pursuit, a flight from them ends where
--                               they catch her (P28)
--   reach(e, group)          -- how far a flight from `group` goes: out of her watch of its
--                               farthest unit (combat_threat.WATCH beyond its spread round its
--                               centre), plus what its fastest unit gains on her over its
--                               pursuit time; at least her sight
--   cost(e, q, group)        -- the threat on her straight way to q (the goal's measure): a flight
--                               keeps its goal while this is no higher than when it was picked
--   goal(cid, e, group, may_join, reach, flight) -- the flee goal `reach` tiles away and its
--                               cost; the flight's `turn` (one that made no progress: its count
--                               of turns) -- straight away from the group turned by
--                               TURNS[turn + 1], no haven blended; `unarmed` or `homeward` (she
--                               is stranded or recalled out of the base: combat_stranded,
--                               home_recall) -- blended towards her haven, else her base (never
--                               away into the unknown or among the nests), her trail first -- no
--                               base a wave is at, and never a goal deeper into a wave; never
--                               within her sight of a place of its fight's `failed` list, never
--                               on the group's side of her (toward_units: no goal flips back
--                               across the threats);
--                               one rule for every goal: of its candidate ways (out of a wave's
--                               path first: wave_way.side_ways; TURNS round that
--                               direction, then straight to her base) the first safe one -- on
--                               known ground, off every seen nest and wave, no unit of the group
--                               near -- else the least threatened, one through a seen nest's
--                               reach only with none that leads clear of it and of the units;
--                               nil at her base with every way threatened (she holds there)
--   leg_goal(cid, e, flight, group, may_join, left) -- the goal of a flight's next leg: nil under
--                               LEG_MIN left (at the flight's bound); its goal kept while not
--                               reached, its way crossing no seen nest's reach, not on the
--                               group's side of her and no more threatened (cost) than when it
--                               was picked -- a renewed flight is given its last goal to keep
--                               the same way (combat_flight_renew); else a new one `left`
--                               tiles away (goal), kept -- or, no more threatened than that, where the
--                               companion who flees from the same units goes (joint_goal: the two
--                               arrive as a pair; not for a flight turned off a way that did not go);
--                               before all of them, a companion called to her on her way (`flight.mate`,
--                               her place): MATE_LEG toward her, round the units (combat_chasers.round)
--   off_mass(e, units, reach) -- a free spot `reach` tiles from her away from the densest side of
--                               `units` (their mean place; turned up to 90 degrees to known
--                               ground off a seen nest's reach, wave_safe; a way through such a
--                               reach only with no other as far off the units), or nil: where a
--                               flight with no safe way on goes
--   escaped(e, flight, group) -- whether the flight went its bounds (the group's pursuit distance
--                               and time) with no unit left in her watch and no worm in reach
--   known(e, q)              -- whether every chunk within the largest worm keep-off of q was seen
--   known_margin(e)          -- that keep-off (combat_threat.widest_reach of the worms)
--   way_clear(e, q, from)    -- whether her straight way (from `from`) to q is known ground off
--                               every seen nest; exposure(e, q, from): how much of it is not
--   way_enters(e, points)    -- the seen structure or booked group (a camp, or a group on its
--                               way) whose keep-off a leg of the way through `points` enters
--                               (her way out of a group's sight aside), or nil
--   nest_on_leg(e, from, to, skip, sight_only) -- the seen structure (booked or in her sight;
--                               `skip` aside; `sight_only`: in her sight alone) whose keep-off the
--                               straight leg enters past its start, the first on it, or nil: the
--                               one test her walk is planned by (walk_nest_way: booked and in
--                               sight) and her flight looks ahead by (combat_unseen: in sight)
local u = require("commands.init")
local geometry = require("commands.geometry")
local threat = require("commands.combat_threat")
local way_walk = require("commands.combat_way_walk")
local wave_way = require("commands.combat_wave_way")
local ground = require("commands.combat_flight_ground")
local havens = require("commands.combat_haven")
local trail = require("commands.combat_trail")
local chasers = require("commands.combat_chasers")

local toward_units = chasers.toward
local M = {}

-- the turns (degrees) off her straight flight tried in order when its way crosses a seen nest
M.TURNS = { 0, 30, -30, 60, -60, 90, -90, 120, -120, 150, -150, 180 }
M.STAND = 8 -- tiles from a refuge within which she stands and fights
M.MATE_LEG = 8 -- tiles: a leg toward a companion on her way, bent as she and the units move
M.LEG_MIN = 2 -- tiles: a flight leg shorter than this is not walked (she is at its bound)
M.SPOT_PRECISION = 0.5 -- tiles: the step of the search for a free goal (a character's body: 0.4)
-- (the ground reads: commands/combat_flight_ground.lua)
M.nest_danger, M.keep_off, M.in_danger = ground.nest_danger, ground.keep_off, ground.in_danger
M.known_margin, M.known, M.way_clear = ground.known_margin, ground.known, ground.way_clear
M.exposure, M.way_enters, M.nest_on_leg = ground.exposure, ground.way_enters, ground.nest_on_leg
M.bends, M.crosses_nest, M.nest_at = ground.bends, ground.crosses_nest, ground.nest_at
M.leg_enters = ground.leg_enters
local nest_at, threat_to = ground.nest_at, ground.threat_to
M.wave_safe = havens.wave_safe
local failed_at, saved_at = havens.failed_at, havens.saved_at

function M.escapes(e, group)
  local gain = (group.speed or 0) - threat.run_speed(e)
  local gap = group.nearest and group.nearest.distance or 0
  return gain <= 0 or gain * (group.pursue_ticks or 0) < gap
end

function M.at_bay(e, group)
  if not (group.nearest and threat.sees(e, group.nearest)) or M.escapes(e, group) then
    return e
  end
  return setmetatable({ health = e.health + threat.RESERVE_SHARE * e.max_health }, { __index = e })
end

function M.faster(e, group)
  return #(group.units or {}) > 0 and (group.speed or 0) > threat.run_speed(e)
end

function M.reach(e, group)
  local her = threat.run_speed(e)
  local gain = math.max(0, (group.speed or 0) - her) * (group.pursue_ticks or 0)
  local near = u.distance(e.position, group)
  return math.max(threat.SIGHT, threat.WATCH + (group.spread or 0) - near) + gain
end

-- `q` when it is a flight's goal away from the units of `group` (toward_units), else nil: every
-- refuge of a flight leads off the danger, never past or into the units she flees.
local function off_units(e, q, group)
  return q and not toward_units(e.position, q, group) and q or nil
end

-- The places of her force's armed gun turrets within `radius` of `centre`.
local function turret_places(e, centre, radius)
  local out = {}
  for i, turret in ipairs(havens.turrets(e, centre, radius)) do
    out[i] = turret.position
  end
  return out
end

-- The flight's direction from where she stands (module header): away from the group's centre
-- (turned by the flight's `turn`), blended towards her haven `haven_q` when there is one.
local function heading(p, group, turn, haven_q)
  local ax, ay = geometry.unit(p.x - group.x, p.y - group.y)
  if turn then
    ax, ay = u.turned(ax, ay, math.rad(M.TURNS[turn % #M.TURNS + 1]))
  end
  if not haven_q then
    return ax, ay
  end
  local bx, by = geometry.unit(haven_q.x - p.x, haven_q.y - p.y)
  local dx, dy, length = geometry.unit(ax + bx, ay + by)
  if length == 0 then
    return ax, ay
  end
  return dx, dy
end

-- The ways a flight may take (module header): unarmed, homeward or stuck, her trail back first
-- (commands/combat_trail.lua); away from the group's centre blended towards her haven -- with none safe,
-- away only (unarmed or homeward: her base) -- turned by each of TURNS, then straight to her base
-- (unless she stands there), each {dx, dy, length}. A base a wave is at is no haven and no way: never
-- into the attack.
local function candidates(cid, e, group, may_join, reach, flight)
  local p = e.position
  local turn = flight.turn
  local home = havens.home(cid, e)
  local home_hot = not M.wave_safe(e, home)
  local haven_q = not turn and havens.haven(cid, e, may_join, group, flight.failed) or nil
  local home_first = flight.unarmed or flight.homeward
  if not turn and home_first and not home_hot then
    haven_q = haven_q or home
  end
  local dx, dy = heading(p, group, turn, haven_q)
  local out = (home_first or turn) and trail.ways(cid, p, reach) or {}
  for _, way in ipairs(wave_way.side_ways(cid, e, group)) do -- (out of a wave's path: a class first)
    out[#out + 1] = { way[1], way[2], reach, side = true, across = way.across }
  end
  for _, degrees in ipairs(M.TURNS) do
    local tx, ty = u.turned(dx, dy, math.rad(degrees))
    out[#out + 1] = { tx, ty, reach }
  end
  local hx, hy, to_home = geometry.heading(p, home)
  if to_home > u.ARRIVE and not home_hot then
    out[#out + 1] = { hx, hy, math.min(reach, to_home) }
  end
  return out
end

-- The threat on her straight way to `q` from `group`'s units, nests and waves (a goal's measure).
function M.cost(e, q, group)
  return threat_to(e, q, group.units, true)
end

-- The end of `way` from `p` as a spot her body stands on (a goal on a building or water is no
-- goal): the nearest free one within half the way's length, or nil.
function M.free_end(e, p, way)
  local q = { x = p.x + way[1] * way[3], y = p.y + way[2] * way[3] }
  return e.surface.find_non_colliding_position(e.name, q, way[3] / 2, M.SPOT_PRECISION)
end

-- Whether the free end `q` of `way` is no goal: none, a failed place, in a structure's keep-off,
-- deeper into a wave, or -- a wave's side way -- on unseen ground.
local function barred(e, p, q, way, flight)
  if not q or failed_at(q, flight.failed) or nest_at(e, q) or not M.wave_safe(e, q, p) then
    return true
  end
  return way.side == true and not M.known(e, q) -- (across a wave: never into the unseen)
end

-- Whether every goal of `goals` is threatened (none with cost 0, whatever its class).
local function every_threatened(goals)
  for _, one in ipairs(goals) do
    if one.cost == 0 then
      return false
    end
  end
  return true
end

-- Whether goal `a` comes before `b`: by class (a wave's side ways first), then cost, then order.
local function goal_before(a, b)
  if a.class ~= b.class then
    return a.class < b.class
  end
  return a.cost < b.cost or (a.cost == b.cost and a.order < b.order)
end

-- The first of `goals` whose straight way her body walks in its first stretch (combat_way_walk.blocked,
-- looked at lazily: none after the first walkable), only those that `suits(goal)` holds for, or nil.
local function first_walkable(e, goals, suits)
  for _, one in ipairs(goals) do
    if (not suits or suits(one)) and not way_walk.blocked(e, e.position, one.q) then
      return one
    end
  end
  return nil
end

-- How near her straight way to `q` leads to `units`: their part of its threat.
local function units_on_way(e, q, units)
  return threat_to(e, q, units, true) - threat_to(e, q, {}, true)
end

-- Whether a way to `q` that enters no seen structure's keep-off (its worms' fire kills her) may take the
-- place of the one to `crossing`, which does: it leads no nearer to `units`.
local function takes_its_place(e, q, crossing, units)
  return not M.crosses_nest(e, q) and units_on_way(e, q, units) <= units_on_way(e, crossing, units)
end

-- The flee goal (module header): of the candidate ways' goals -- a wave's side ways (on known
-- ground) before every other way, whatever their threat -- the least threatened (way_threat),
-- the candidate order breaking ties -- never a goal in a wave unless it leads out of it (wave_safe)
-- nor in a worm's range; the first of them in that order that she walks (first_walkable) -- where its way
-- enters a seen structure's keep-off, the first that leads clear of it and no nearer to the units instead
-- (unseen ground may be empty, a worm is there), if any --, else the best; nil when every way is
-- threatened and she stands at her base -- she holds there.
function M.goal(cid, e, group, may_join, reach, flight)
  local p = e.position
  local goals = {}
  for i, way in ipairs(candidates(cid, e, group, may_join, reach, flight)) do
    local q = M.free_end(e, p, way)
    if not (barred(e, p, q, way, flight) or (toward_units(p, q, group) and not way.across)) then
      q.across = way.across
      local class = way.side and 1 or 2
      local crosses = M.crosses_nest(e, q)
      goals[#goals + 1] = { q = q, cost = M.cost(e, q, group), order = i, class = class, crosses = crosses }
    end
  end
  table.sort(goals, goal_before)
  if #goals == 0 or (every_threatened(goals) and u.distance(p, havens.home(cid, e)) <= u.ARRIVE) then
    return nil
  end
  local best = first_walkable(e, goals) or goals[1]
  if best.crosses then
    local crossing = best.q
    best = first_walkable(e, goals, function(one)
      return not one.q.across and takes_its_place(e, one.q, crossing, group.units)
    end) or best
  end
  return best.q, best.cost
end

-- Whether the flight's goal `goal` is kept (module header).
local function keeps(e, flight, goal, group)
  return u.distance(e.position, goal) > u.ARRIVE
    and not M.crosses_nest(e, goal) -- (a nest seen since it was picked, whatever the way's summed threat)
    and (goal.across or not toward_units(e.position, goal, group)) -- (across its path: no way back to it)
    and not failed_at(goal, flight.failed)
    and M.cost(e, goal, group) <= flight.goal_cost
end

-- Where the companion who flees from the units of `group` too goes, or nil: her turrets, else her goal --
-- none for a flight that turns.
local function joint_goal(cid, flight, group)
  local other = not flight.turn and havens.flight_beside(cid, group)
  local goal = other and (other.armed_refuge or other.goal)
  return goal and { x = goal.x, y = goal.y } or nil
end

-- Her next leg toward the companion on her way to her (flight.mate), round the units, or nil.
local function mate_goal(e, flight, group, left)
  if not flight.mate or flight.turn or not M.faster(e, group) then
    return nil
  end
  local p = e.position
  local length = math.min(M.MATE_LEG, left, u.distance(p, flight.mate))
  for _, side in ipairs(chasers.round(p, flight.mate, group)) do
    local way = { side[1], side[2], length }
    local q = M.free_end(e, p, way)
    if not (barred(e, p, q, way, flight) or M.crosses_nest(e, q)) then
      return q
    end
  end
  return nil
end

-- The goal of all who flee from the units of `group`, the other's before her own, or nil: none that is kept.
local function shared_goal(cid, e, flight, group)
  local joint = joint_goal(cid, flight, group)
  if joint and keeps(e, flight, joint, group) then
    return joint
  end
  return flight.goal and keeps(e, flight, flight.goal, group) and flight.goal or nil
end

function M.leg_goal(cid, e, flight, group, may_join, left)
  if left < M.LEG_MIN then
    return nil
  end
  local mate = mate_goal(e, flight, group, left)
  if mate then
    return mate
  end
  local goal = flight.goal and shared_goal(cid, e, flight, group)
  if not goal then
    flight.goal, flight.goal_cost = M.goal(cid, e, group, may_join, left, flight)
    flight.goal_cost = flight.goal_cost or math.huge
    goal = shared_goal(cid, e, flight, group) or flight.goal
  end
  flight.goal = goal
  return goal
end

function M.escaped(e, flight, group)
  local far = u.distance(e.position, flight.from) >= flight.distance
  return far and game.tick - flight.started >= flight.ticks and #group.units + #group.worms == 0
end

function M.off_mass(e, units, reach)
  local sx, sy, n = 0, 0, 0
  for _, one in ipairs(units or {}) do
    if one.entity.valid then
      sx, sy, n = sx + one.entity.position.x, sy + one.entity.position.y, n + 1
    end
  end
  if n == 0 then
    return nil
  end
  local p = e.position
  local dx, dy = geometry.heading({ x = sx / n, y = sy / n }, p)
  local crossing -- (the first whose way enters a seen structure's keep-off: only with no other)
  for _, degrees in ipairs({ 0, 30, -30, 60, -60, 90, -90 }) do
    local tx, ty = u.turned(dx, dy, math.rad(degrees))
    local q = M.free_end(e, p, { tx, ty, reach })
    if q and M.known(e, q) and not nest_at(e, q) and M.wave_safe(e, q, p) then
      if not crossing and not M.crosses_nest(e, q) then
        return q
      end
      if crossing and takes_its_place(e, q, crossing, units) then
        return q
      end
      crossing = crossing or q
    end
  end
  return crossing
end

-- Whether refuge turret `a` comes before `b`: the more covered one, then the nearer one.
local function refuge_before(a, b)
  return a.cover > b.cover or (a.cover == b.cover and a.distance < b.distance)
end

-- The first armed turret within `reach` off every seen nest's danger that `suits(q)`, in the order of
-- turret_refuge (module header), and whether her way to it is safe.
local function first_turret(e, reach, suits)
  local armed = turret_places(e, e.position, reach)
  local refuges = {}
  for _, q in ipairs(armed) do
    if not nest_at(e, q) then
      local cover, distance = wave_way.cover(armed, q), u.distance(e.position, q)
      refuges[#refuges + 1] = { q = q, cover = cover, distance = distance }
    end
  end
  table.sort(refuges, refuge_before)
  local behind
  for _, one in ipairs(refuges) do
    if suits(one.q) then
      if M.way_clear(e, one.q) then
        return one.q, true
      end
      behind = behind or one.q
    end
  end
  return behind, false
end

function M.turret_refuge(e, reach, group)
  return first_turret(e, reach, function(q)
    return not group or (off_units(e, q, group) ~= nil and saved_at(e, q, group))
  end)
end

-- The armed turret within `stand` tiles of her where she survives `group` (none given: any), or nil.
local function turret_here(e, stand, group)
  return (first_turret(e, stand, function(q)
    return not group or saved_at(e, q, group)
  end))
end

function M.turret_near(e, group)
  return turret_here(e, M.STAND, group) or (M.turret_refuge(e, M.reach(e, group), group))
end

function M.flight_ticks(e, tiles, group)
  return math.ceil(threat.WALK_SLACK * tiles / threat.run_speed(e) + (group.pursue_ticks or 0))
end

-- The nearest safe armed guard within `reach` she may fight `group` beside (`may_arm`), or nil.
local function guard_refuge(cid, e, reach, may_arm, group)
  local q = havens.nearest_safe(e, havens.companions(cid, may_arm, group), true, group and group.units)
  return q and u.distance(q, e.position) <= reach and q or nil
end

function M.to_a_turret(e, flight)
  local at = flight.armed_refuge
  return at ~= nil and u.distance(e.position, at) <= flight.limit and at or nil
end

-- The armed turret the companion who flees from the units of `group` too runs to, or nil where it is none for
-- this flight: beyond `reach`, toward the units, no way there clear, or she does not survive there.
local function joint_turret(cid, e, flight, group, reach)
  local other = not flight.turn and havens.flight_beside(cid, group)
  local q = other and off_units(e, other.armed_refuge, group)
  local near = q and u.distance(e.position, q) <= reach and #havens.turrets(e, q, u.ARRIVE) > 0
  return near and saved_at(e, q, group) and M.way_clear(e, q) and q or nil
end

-- `refuge` (nil: none) booked as the flight's one that armed turrets of ours hold; `refuge`.
local function hold_by_turrets(flight, refuge)
  flight.armed_refuge = refuge
  return refuge
end

-- The flight's refuge that armed turrets of ours hold (refuge_of's first two), or nil, booked as
-- flight.armed_refuge: the one a look asks again whether they still hold it (refuge_lost); and
-- whether it comes before a guard: her backline's home (in its nest's danger by design), or a
-- turret her way to is safe.
local function armed_refuge(cid, e, rec, flight, group, backed)
  local refuge, first = chasers.home(e, rec, group, backed), true
  if not refuge and (rec.renewals or M.faster(e, group)) then
    refuge = joint_turret(cid, e, flight, group, flight.limit)
    if not refuge then
      refuge, first = M.turret_refuge(e, flight.limit, group)
    end
  end
  return hold_by_turrets(flight, refuge), refuge ~= nil and first
end

-- The armed turret beyond the flight's reach she runs to when nothing in it is a refuge, or nil: the one the
-- other runs to (joint_turret), else the nearest of the base (turret_haven).
local function far_turret(cid, e, flight, group)
  return joint_turret(cid, e, flight, group, math.huge) or havens.turret_haven(e, group, flight.failed)
end

function M.refuge_of(cid, e, rec, flight, group, backed, may_arm)
  if flight.refuge and u.distance(e.position, flight.refuge) > M.STAND then
    return flight.refuge -- (on her way to it: refuge_lost's to drop)
  end
  flight.guard = nil
  if not (group.units and #group.units > 0) then
    return nil
  end
  local refuge, first = armed_refuge(cid, e, rec, flight, group, backed)
  if first or flight.turn or not M.faster(e, group) then
    return refuge
  end
  local beside = off_units(e, guard_refuge(cid, e, flight.limit, may_arm, group), group)
  flight.guard = beside and beside.guard
  return beside or refuge or hold_by_turrets(flight, far_turret(cid, e, flight, group))
end

-- Whether the guard whose place is the flight's refuge went away from it, not to meet her.
local function guard_left(e, flight)
  if not (flight.guard and flight.refuge) then
    return false
  end
  local guard = u.body(flight.guard)
  local at = guard and guard.position
  return not at or (u.distance(at, flight.refuge) > M.STAND
    and u.distance(at, e.position) > u.distance(flight.refuge, e.position))
end

function M.refuge_lost(e, rec, group, backed, stand_tiles)
  local flight = rec.flight
  if guard_left(e, flight) then
    return true
  end
  local refuge, armed = flight.refuge, flight.armed_refuge
  local at_armed = refuge and armed and u.distance(refuge, armed) < 0.01
  if not (at_armed and group.units and #group.units > 0) then
    return false -- (a guard, or a hold's haven -- her base --, is no turret's refuge)
  end
  local home = backed ~= nil and u.distance(backed, refuge) <= u.ARRIVE
  if not (home or #havens.turrets(e, refuge, u.ARRIVE) > 0) then
    return true
  end
  local on_way = u.distance(e.position, refuge) > stand_tiles
  if home then
    return on_way and not chasers.home(e, rec, group, backed)
  end
  return on_way and toward_units(e.position, refuge, group) or not saved_at(e, refuge, group)
end

function M.at_refuge(cid, e, home, stand, may_arm, group)
  if home and u.distance(e.position, home) <= stand then
    return home
  end
  return turret_here(e, stand, group) or guard_refuge(cid, e, stand, may_arm, group)
end

-- Where a held flight goes (combat_flight_renew's hold): its armed refuge (armed_refuge; P28:
-- first); else -- from units no faster than her, or unarmed or disengaged (no fight of her own) --
-- her nearest haven on known safe ground (haven, `may_join`), else off the group's densest side
-- (off_mass). From units faster than her, armed, no far goal: she circles them. Every goal leads
-- away from the units.
function M.hold_goal(cid, e, rec, group, may_join, backed)
  local flight = rec.flight
  flight.guard = nil
  local outrun = not (flight.unarmed or rec.disengaged) and M.faster(e, group)
  local refuge = armed_refuge(cid, e, rec, flight, group, backed)
  if not (refuge or outrun) then
    refuge = off_units(e, havens.haven(cid, e, may_join, group, rec.failed), group)
  end
  local far = refuge and u.distance(e.position, refuge) > u.ARRIVE and refuge or nil
  local away = not (far or outrun) and M.off_mass(e, group.units, flight.limit) or nil
  return far, away
end

return M

-- Where the companions gather before a clearing, and whether each can come there (factorio-ai
-- docs/combat.md 3.5; commands/nest_clear.lua's orders: a nest's and a camp's).
--   point(si, parts, base, back, e, turn) -- a nest's gather point (below), or nil
--   camp_point(si, camp, base, back, e, turn) -- a camp's: off its centre toward the base by its
--                                        danger's radius and u.ARRIVE, the same walk on
--   order_point(order, e)              -- an order's gather point moved back: its camp's or nest's;
--                                        `turn`, order.turn: the degrees it lies turned round the
--                                        target off the base's side (nest_approach: the straight one
--                                        barred)
--   party(group, ways, cannot, why, judge) -- the whole group when every member has a way and it
--                                        wins (judge); else why not: while one companion has no
--                                        way the others wait for her, however strong (P28: as one
--                                        group, never one alone) -- a lone survivor goes alone
--   reroute(order, group)              -- the order's ways renewed to its moved gather point, or why
--                                        not and the member with none
--   ways(group, base, gather, walk)   -- each member's way to the gather point (straight, round
--                                        one danger, or home first) for a walk of `walk`'s purpose
--                                        (combat_flight.bars), who has none, and why; a member's
--                                        way from her place `at`, where the caller asks of one
--   gather_walk(place, parts)          -- a clearing's gather walk: the order's own units -- its
--                                        camp's record (`place` the camp: its id and danger), or
--                                        a group standing within the nest's own danger (its
--                                        structures `parts` round `place`, each its danger) --
--                                        are not in its way, never a group on its way (with a
--                                        heading: combat_still)
--   walk_of(order)                     -- the walk of `order`'s ways (below)
--   detours(e, a, b, rec)              -- the points tried round the danger `rec` on the leg
--                                        a -> b: across the leg on both sides of it, her watch
--                                        farther each step (combat_flight_ground.beside) -- the
--                                        least exposed way home weighs them too (combat_stranded)
--   detour_off(e, a, b, rec, clear)    -- the first known of them
--                                        from which both legs are `clear` (a member's gather way,
--                                        a pool step's walk: walk_nest_way), or nil
--   round_nests(e, points)             -- the way through `points` led round every seen nest: `points`
--                                        after the first, before each whose leg enters a structure's
--                                        keep-off one waypoint off it (detour_off, both legs clear of
--                                        the groups' sight too); or nil, that structure and where
--                                        its leg starts
--   way_back(cid, e, from, to)         -- whether her way from `from` to `to` is straight or
--                                        round one danger, off every seen keep-off
--                                        (every one of them named, joined by M.ALSO)
--   move(cid, e, order)                -- a member's move along her way (planned anew at any look
--                                        it enters a keep-off that bars her walk -- order.walk, else
--                                        the gather walk --, a gather walk standing while a group on
--                                        its way is on it; a route the
--                                        pathfinder gives into a danger walked round; a waypoint
--                                        reached at the spot the walker moved it to), or nil, why
--                                        (a walk to it given up: ended_at -- the walker's verdict
--                                        on the ground) and what the refusal rests on: `true`, no
--                                        way left now (asked again at the next look), or the
--                                        pathfinder's route refused ({x, y} points from where she
--                                        stood: refused while it enters a keep-off)
--   ended_at(cid, point), reached(cid, e, point) -- how her walk to `point` ended; whether she
--                                        reached it (below)
--   unsafe(group, target)              -- why a member is not safe to take an order now ("busy:
--                                        #cid flees" -- units or a wave, not a structure
--                                        (combat_threat.FLIGHT_FROM) nor the target's own
--                                        units -- or fights, "busy: #cid has N units in her
--                                        watch" beyond the target's own),
--                                        or her research packs go into a lab first ("busy: #cid
--                                        fills a lab": her lab fill her active step, within its
--                                        walk's bound -- a clearing never holds the base's
--                                        research), or nil: it waits
--   nest_area(parts, x, y)             -- the nest's own units' area: its farthest structure plus
--                                        her watch ({x, y, radius}): the one area the order's
--                                        judge, its limit and its fight count its units in
--   busy(group, target)                -- unsafe bounded: "busy" for BUSY_BOUND_TICKS, past it
--                                        "unsafe: ..." with a [HOLD FAULT] line once
--   its_units(order, group)            -- whether `group` (a flight's threat) is units met within her
--                                        watch of the order's nest's or camp's danger: its own
--   fight_now(order)                   -- the order's gather over: its fight starts, its deadline
--                                        the fight's span
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local numbers = require("commands.combat_numbers")
local bounded_hold = require("commands.bounded_hold")
local geometry = require("commands.geometry")
local ground = require("commands.combat_flight_ground")
local walks = require("commands.walk")

local M = {}

-- the longest a clearing order waits for its members to be safe ("busy") before each refusal is
-- a failed order ("unsafe"): five game minutes, the run's no-progress window
M.BUSY_BOUND_TICKS = 18000
M.ALSO = "; also: " -- between the reasons of two members with no way (src/rl/clear_refusal.py)

-- The first point `off` tiles from (cx, cy) toward `base`, moved on toward the base by u.ARRIVE
-- while any seen structure's keep-off (`keep`) holds it -- never farther from the base than
-- (cx, cy) by `back` > 0's bound (below) --, or nil. `turn`: that way turned round (cx, cy) by so
-- many degrees, its point never farther from the base than (cx, cy) either.
local function toward_base(si, cx, cy, off, base, back, e, keep, turn)
  local dx, dy, length = geometry.heading({ x = cx, y = cy }, base)
  dx, dy = u.turned(dx, dy, math.rad(turn or 0))
  -- (never farther from the base than the nest; a point moved back never beyond the base)
  local bound = (back or 0) > 0 and length or 2 * length
  if (back or 0) > 0 and off > bound then
    return nil
  end
  repeat
    local point = { x = cx + dx * off, y = cy + dy * off }
    if (turn or 0) ~= 0 and u.distance(point, base) > length then
      return nil
    end
    if not nest_book.within(si, point, keep, threat.widest_reach(e) + u.ARRIVE) then
      return point
    end
    off = off + u.ARRIVE
  until off > bound
  return nil
end

-- The structure keep-off her body `e` takes, plus u.ARRIVE (she counts as there within that).
local function keeper(e)
  return function(rec)
    return threat.structure_reach(rec.name, e) + u.ARRIVE
  end
end

-- The gather point of the nest `parts` on surface `si`: off the box's centre toward `base` by the
-- parts' keep-off (combat_threat.structure_reach for her body `e`: what her look keeps off, +
-- u.ARRIVE) and the box's half diagonal (its corners' reach), then on toward the base by u.ARRIVE
-- while any seen structure's keep-off holds it -- past the base too (a nest whose danger reaches
-- it), but never farther from the base than the nest; nil when no such point is out of every
-- danger. `back`: tiles farther toward the base (units met on the way to the last point), never
-- beyond it: a point moved back past the base is nil. The first point of an order not moved back
-- is tried whatever the bound (a nest by the base still has one).
function M.point(si, parts, base, back, e, turn)
  if #parts == 0 then
    return nil -- (no part: no box, no centre)
  end
  local keep = keeper(e)
  local danger = 0
  for _, rec in ipairs(parts) do
    danger = math.max(danger, keep(rec))
  end
  local _, centre, half = nest_book.extent(parts)
  local off = danger + u.ARRIVE + half + (back or 0)
  return toward_base(si, centre.x, centre.y, off, base, back, e, keep, turn)
end

function M.camp_point(si, camp, base, back, e, turn)
  local off = camp.radius + u.ARRIVE + (back or 0)
  return toward_base(si, camp.x, camp.y, off, base, back, e, keeper(e), turn)
end

-- tiles off a danger on her way a waypoint is tried at, each side: one to four widths of her watch
local DETOUR_OFFSETS = { threat.WATCH, 2 * threat.WATCH, 3 * threat.WATCH, 4 * threat.WATCH }
M.REROUTES = 4 -- routes into a danger one member walks round in one order before it ends

-- The gather point of `order` (moved back by order.back) for her body `e`: a camp's, or a nest's;
-- nil when none (never a nest's point for a camp, which has no parts).
function M.order_point(order, e)
  if order.camp then
    return M.camp_point(order.si, order.camp, order.base, order.back, e, order.turn)
  end
  return M.point(order.si, order.parts, order.base, order.back, e, order.turn)
end

-- Why the straight leg `a` -> `b` of member `m` is refused, or nil: it comes nearer to a seen
-- structure or a booked group that bars her walk (m.walk: combat_flight.bars) within its keep-off
-- (the one it enters is the second answer); or, from a member farther from the base than her
-- watch beyond the gather point (`far`), it crosses a seen nest's danger or unseen ground.
local function leg_why(m, a, b, far)
  local rec = flight_way.way_enters(m.e, { a, b }, m.walk)
  if rec then
    local text = "way: #%d at (%.0f,%.0f): her way enters the reach of %s at (%.0f,%.0f)"
    return string.format(text, m.cid, a.x, a.y, rec.name, rec.x, rec.y), rec
  end
  if far and not flight_way.way_clear(m.e, b, a) then
    local text = "far: #%d at (%.0f,%.0f): her way crosses a seen nest's danger or unseen ground"
    return string.format(text, m.cid, a.x, a.y)
  end
  return nil
end

function M.detours(e, a, b, rec)
  return ground.beside(e, a, b, rec, DETOUR_OFFSETS)
end

-- A known waypoint off the danger `rec` on the leg `a` -> `b` for her body `e` from which both
-- legs are clear (`clear(from, to)`), or nil.
function M.detour_off(e, a, b, rec, clear)
  for _, w in ipairs(M.detours(e, a, b, rec)) do
    if flight_way.known(e, w) and clear(a, w) and clear(w, b) then
      return w
    end
  end
  return nil
end

function M.round_nests(e, points)
  local out = {}
  local function clear(from, to)
    return flight_way.way_enters(e, { from, to }) == nil
  end
  for i = 2, #points do
    local a, b = points[i - 1], points[i]
    local rec = flight_way.nest_on_leg(e, a, b)
    if rec then
      local w = M.detour_off(e, a, b, rec, clear)
      if not w then
        return nil, rec, a
      end
      out[#out + 1] = w
    end
    out[#out + 1] = { x = b.x, y = b.y }
  end
  return out
end

-- The detour of member `m` (detour_off, each leg clear by leg_why).
local function detour(m, a, b, rec, far)
  return M.detour_off(m.e, a, b, rec, function(from, to)
    return not leg_why(m, from, to, far)
  end)
end

-- The waypoints of member `m`'s way from `a` to `b`: none (the straight leg is clear), one off
-- the danger it enters; or nil and why not.
local function way(m, a, b, far)
  local why, rec = leg_why(m, a, b, far)
  if not why then
    return {}
  end
  local w = rec and detour(m, a, b, rec, far)
  if not w then
    return nil, why
  end
  return { w }
end

-- Whether member `cid`'s body `e` has a way from `from` to `to`, straight or round one danger, off
-- every seen structure's and camp's keep-off (way) -- the scout's charting walks only to a point
-- she can walk back home from (commands/scout_spiral.lua).
function M.way_back(cid, e, from, to)
  return way({ cid = cid, e = e }, from, to, false) ~= nil
end

-- The waypoints of member `m`'s way to the gather point, the gather point last: straight or round
-- one danger (way), else home first (the base, each leg so) -- or nil and why not.
local function member_way(m, base, gather)
  local p = m.at or m.e.position
  local far = u.distance(p, base) > u.distance(gather, base) + threat.WATCH
  local points, why = way(m, p, gather, far)
  if points then
    points[#points + 1] = gather
    return points
  end
  local home = way(m, p, base, far)
  local on = home and way(m, base, gather, false)
  if not on then
    return nil, why
  end
  home[#home + 1] = base
  for _, w in ipairs(on) do
    home[#home + 1] = w
  end
  home[#home + 1] = gather
  return home
end

-- Each member's way to the gather point (cid -> its waypoints, the gather point last) for a walk
-- `walk` (combat_flight.bars: its purpose; nil -- every booked group bars it), the members who have
-- none, and all their reasons (one a member, joined by M.ALSO).
function M.ways(group, base, gather, walk)
  local ways, cannot, whys = {}, {}, {}
  for _, m in ipairs(group) do
    local points, why = member_way({ cid = m.cid, e = m.e, at = m.at, walk = walk }, base, gather)
    if points then
      ways[m.cid] = points
    else
      cannot[#cannot + 1] = m
      whys[#whys + 1] = why
    end
  end
  return ways, cannot, #whys > 0 and table.concat(whys, M.ALSO) or nil
end

-- The nest at (x, y) as the area its own units keep to: round its farthest structure of `parts`,
-- her watch beyond it ({x, y, radius}: unsafe's target, and the units the order counts).
function M.nest_area(parts, x, y)
  return { x = x, y = y, radius = nest_book.spread(parts, { x = x, y = y }) + threat.WATCH }
end

-- A clearing's gather walk (module header).
function M.gather_walk(place, parts)
  local radius = place.radius or 0
  for _, rec in ipairs(parts or {}) do
    radius = math.max(radius, u.distance(rec, place) + numbers.danger(rec.name))
  end
  return { purpose = "gather", own = { x = place.x, y = place.y, radius = radius, id = place.id } }
end

-- The walk of `order`'s ways (combat_flight.bars): its own (a home or fight walk of her defence,
-- commands/combat_errand.lua), else its clearing's gather walk.
function M.walk_of(order)
  return order.walk or M.gather_walk(order.camp or order, not order.camp and order.parts or nil)
end

-- The states of her combat loop an order never takes her out of (commands/combat_loop.lua).
local FIGHTING = { flee = true, engage = true }

-- Whether her loop's record `rec` holds her in a fight the order waits for: a flight or an
-- engagement -- but a step aside off a structure (combat_threat.FLIGHT_FROM: the order's ways
-- keep off them) or a flight from the target's own units (the group she fled from stood within `own` of
-- the target: the units the order's judge counts -- a camp on the base is fled from at every step
-- near it, and its clearing never waits for that).
local function fights(rec, target, own)
  if not (rec and FIGHTING[rec.state]) then
    return false
  end
  local flight = rec.state == "flee" and rec.flight
  if flight and threat.FLIGHT_FROM[flight.why] == "structure" then
    return false
  end
  local from = flight and flight.threat
  return not (from and u.distance(from, target) <= own)
end

-- The units in member `m`'s watch beyond `own` of the target (the target's own: the judge's).
local function outside_units(m, target, own)
  local count = 0
  local near = { position = m.e.position, radius = threat.WATCH, type = "unit", force = "enemy" }
  for _, unit in pairs(m.e.surface.find_entities_filtered(near)) do
    if u.distance(unit.position, target) > own then
      count = count + 1
    end
  end
  return count
end

-- Whether member `cid` is filling a lab now: her lab fill (the research packs she carries a
-- powered lab has room for) is her active step, not held by a fight, within its walk's own bound
-- (its approach deadline; an insert acts at once) -- the packs go in before she leaves on a
-- clearing; a fill not running now holds no clearing. The fill's record
-- (storage.upkeep.lab_fill.tasks, commands/upkeep_lab_fill.lua) is read, not its module: that one
-- carries the whole upkeep.
local function fills_lab(cid)
  local fills = storage.upkeep and storage.upkeep.lab_fill
  local task_id = fills and fills.tasks[cid]
  local step = task_id and storage.active_step and storage.active_step[cid]
  if not (step and step.task_id == task_id) or (storage.held_step and storage.held_step[cid] == task_id) then
    return false
  end
  local task = storage.tasks and storage.tasks[task_id]
  return task ~= nil and task.status == "active"
    and not (step.state == "walking" and game.tick > step.approach_deadline + u.walk_grace(cid))
end

function M.unsafe(group, target)
  local own = math.max(threat.WATCH, target.radius or 0)
  for _, m in ipairs(group) do
    if fills_lab(m.cid) then
      return string.format("busy: #%d fills a lab with her research packs first", m.cid)
    end
    local rec = storage.combat_loop and storage.combat_loop[m.cid]
    if fights(rec, target, own) then
      return string.format("busy: #%d %s", m.cid, rec.state == "flee" and "flees" or "fights")
    end
    local count = outside_units(m, target, own)
    if count > 0 then
      return string.format("busy: #%d has %d units in her watch", m.cid, count)
    end
  end
  return nil
end

-- Why the group is not safe to take an order of `target` now (unsafe), bounded: refused "busy"
-- since its first refusal for that target (storage.clear_busy, keyed by the target: a camp's id,
-- a nest's place) for BUSY_BOUND_TICKS, past it "unsafe: ..." -- a failed order the controller
-- counts and Python books, so no row of the watch -- with a [HOLD FAULT] line once; a target's
-- entry drops once every member is safe for it, and any entry past four bounds.
function M.busy(group, target)
  local why = M.unsafe(group, target)
  local books = storage.clear_busy
  if type(books) ~= "table" or books.since ~= nil then
    books = {} -- (an older book of one shared entry: started afresh)
    storage.clear_busy = books
  end
  for k, entry in pairs(books) do
    if game.tick - entry.since > 4 * M.BUSY_BOUND_TICKS then
      books[k] = nil
    end
  end
  local key = target.id and ("camp#" .. target.id) or string.format("%.0f,%.0f", target.x, target.y)
  if not why then
    books[key] = nil
    return nil
  end
  books[key] = books[key] or { since = game.tick, told = false }
  local book = books[key]
  local held = game.tick - book.since
  if held < M.BUSY_BOUND_TICKS then
    return why
  end
  bounded_hold.fault_once(book, "clearing", why .. " held the order", held, M.BUSY_BOUND_TICKS,
    "each refusal is a failed order now")
  return string.format("unsafe: %s past its bound (%d ticks)", why, held)
end

-- Who goes on a clearing: the whole `group`, when every member has a way (`ways`, `cannot`,
-- `why`: M.ways') and `judge(members)` -- nil, or why not, then its answers -- finds it winning.
-- {group, ways} and the judge's answers, or nil, why not and what a member lacks for it (the judge's
-- step_cause.need) -- with members who cannot come, what
-- the others lack without them named too: its kit is made while they are called home.
function M.party(group, ways, cannot, why, judge)
  local coming = {}
  for _, m in ipairs(group) do
    if ways[m.cid] then
      coming[#coming + 1] = m
    end
  end
  if #coming == 0 then
    return nil, why
  end
  local refused, first, second, third = judge(coming)
  if refused then
    return nil, #cannot > 0 and string.format("%s; without them: %s", why, refused) or refused, first
  end
  if #cannot > 0 then
    return nil, why
  end
  return { group = coming, ways = ways }, first, second, third
end

-- The order's ways renewed to its gather point (moved back) for its members `group`: nil, or why
-- one of them has none and that member.
function M.reroute(order, group)
  local members = {}
  for _, m in ipairs(group) do
    if order.members[m.cid] then
      members[#members + 1] = m
    end
  end
  local ways, cannot, why = M.ways(members, order.base, order.gather, M.walk_of(order))
  if #cannot > 0 then
    return why, cannot[1]
  end
  order.ways = ways
  return nil
end

-- Why her walk's route to her next waypoint is refused, or nil: the pathfinder's route (its
-- waypoints left, from where she stands) comes nearer to a seen structure or camp within its
-- keep-off (combat_flight.way_enters; the second answer the one it enters) -- the game's
-- pathfinder takes no keep-off. Each route of the walk is looked at once.
local function route_why(cid, e, goal, walk)
  local q = storage.walking_queues and storage.walking_queues[cid]
  local route = q and q.path
  local asked = q and (q.asked or q.target) -- (the goal she was sent to: her target may be moved)
  local to_goal = route and asked and u.distance(asked, goal) < u.ARRIVE
  if not to_goal or q.checked_path == route then
    return nil
  end
  q.checked_path = route
  local points = { e.position }
  for i = q.path_idx or 1, #route do
    points[#points + 1] = route[i].position
  end
  local rec = flight_way.way_enters(e, points, walk)
  if not rec then
    return nil
  end
  local text = "way: #%d at (%.0f,%.0f): her route to the gather point enters the reach of %s at (%.0f,%.0f)"
  return string.format(text, cid, e.position.x, e.position.y, rec.name, rec.x, rec.y), rec, points
end

-- A refused route is a pause of her walk, never its end (P28: a begun destruction is finished): a
-- waypoint off the danger it enters (detour, from where she stands) put before her next one, at
-- most REROUTES times an order; true, or false when none is found or they are spent.
local function rerouted(cid, e, order, points, goal, rec)
  order.detours = order.detours or {}
  local used = order.detours[cid] or 0
  if used >= M.REROUTES then
    return false
  end
  local far = u.distance(e.position, order.base) > u.distance(order.gather, order.base) + threat.WATCH
  local w = detour({ cid = cid, e = e, walk = M.walk_of(order) }, e.position, goal, rec, far)
  if not w then
    return false
  end
  order.detours[cid] = used + 1
  table.insert(points, 1, w)
  return true
end

-- How the walk her combat loop set last (storage.combat_loop[cid].walk) ended, when it led to
-- `point` (q.ended: "arrived" at the spot the walker moved its target to, or a give-up's result);
-- nil while it goes on or led elsewhere -- so a waypoint on water is reached, and a walk given
-- up is not set again (commands/combat_errand.lua, combat_stranded.lua; q.ended: commands/walk_end.lua).
function M.ended_at(cid, point)
  local going = storage.combat_loop and storage.combat_loop[cid]
  local q = going and going.walk
  if not (q and q.ended and point) then
    return nil
  end
  return u.distance(q.asked or q.target, point) < u.ARRIVE and q.ended or nil
end

-- Whether she reached `point`: within ARRIVE, or her walk to it arrived (ended_at).
function M.reached(cid, e, point)
  if u.distance(e.position, point) <= u.ARRIVE then
    return true
  end
  local ended = M.ended_at(cid, point)
  return ended == "arrived" or ended == "approx_arrived"
end

-- Member `cid`'s way (order.ways, its waypoints reached dropped) from where she stands, planned
-- anew (member_way) once it enters a keep-off that bars her walk (walk_of: combat_flight.bars) --
-- a group booked on it meanwhile, or one on its way that came onto it: the one place every walk
-- of an order looks at it, every look. With no way round a group on its way, a gather walk waits
-- for it (`true` second: the order's deadline bounds the wait); nil and why when no way is left.
local function way_now(cid, e, order)
  order.ways = order.ways or {}
  order.ways[cid] = order.ways[cid] or { order.gather }
  local points = order.ways[cid]
  walks.next_point(points, function(point)
    return M.reached(cid, e, point)
  end)
  local ahead = { e.position }
  for _, p in ipairs(points) do
    ahead[#ahead + 1] = p
  end
  local walk = M.walk_of(order)
  local rec = flight_way.way_enters(e, ahead, walk)
  if not rec then
    return points
  end
  local fresh, why = member_way({ cid = cid, e = e, walk = walk }, order.base, order.gather)
  if fresh then
    order.ways[cid] = fresh
    return fresh
  elseif rec.passing and walk.purpose == "gather" then
    return points, true
  end
  return nil, why
end

-- Member `cid`'s move in the gather phase of `order`: along her waypoints (order.ways, each
-- dropped once reached) to the gather point, standing there -- a refused route walked round
-- (rerouted); or nil and why her route is refused with no way round.
function M.move(cid, e, order)
  local planned, waits = way_now(cid, e, order)
  if not planned then
    return nil, waits, true
  elseif waits then
    return {} -- (she stands until the group on its way is off it)
  end
  local points = planned
  local goal = #points > 1 and points[1] or order.gather
  if goal == order.gather and M.reached(cid, e, goal) then
    return { stand = true }
  end
  local ended = M.ended_at(cid, goal)
  if ended then
    return nil, string.format("her walk to (%.0f,%.0f) %s", goal.x, goal.y, ended)
  end
  local refused, rec, route = route_why(cid, e, goal, M.walk_of(order))
  if refused and not (rec and rerouted(cid, e, order, points, goal, rec)) then
    return nil, refused, route
  elseif refused then
    return { walk = points[1] }
  end
  return { walk = goal }
end

function M.its_units(order, group)
  if not (group and group.units and #group.units > 0 and group.x) then
    return false
  end
  local reach = order.camp and order.camp.radius or 0
  for _, rec in ipairs(order.parts) do
    reach = math.max(reach, numbers.danger(rec.name))
  end
  return u.distance(group, order) <= reach + threat.WATCH
end


function M.fight_now(order)
  order.phase, order.deadline, order.fought = "fight", game.tick + order.span, game.tick
end

return M

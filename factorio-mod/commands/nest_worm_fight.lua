-- A clearing's worm fought by its technique (factorio-ai docs/combat.md 3.5; P28, his answer to
-- question 5 and his words on the clearing; the technique judged by commands/nest_technique.lua):
-- a member's next move against the worm she targets, for commands/nest_fight.lua.
--
-- Why: her gun does not outreach a worm, and a worm hits only a target that keeps one direction:
-- she fights it on the move, circling it with her gun, or throws grenades from the edge of its
-- range and goes out at once -- inside its range she never moves in a constant direction
-- (combat_dodge) nor stands in its acid. Never with static turrets.
-- What:
-- - stand_off(order, e, nums): the tiles off its worm her technique's step stands at;
-- - leave(order, cid, e, target): her steps out of the reach of all the order's worms, to where she may mill
--   without entering one again: along the one of the eight straight ways a step has on which her body's walk
--   (combat_way_walk.track: round what stands on it) spends the fewest tiles in a worm's range, the shortest
--   of those. Kept until she is out, for a side taken anew at each look leads her to and fro between two
--   worms' reaches, but judged by what it brings her: one that brought her nowhere is left out of her next
--   choice (a shore turns her steps along itself, whatever the look ahead said). Where she stands in no
--   worm's range she goes only a way that leads through none to its end; with no such way she is let be
--   there, asked again a progress check later. Nil then, out of all of them, and with `target` no worm;
-- - move(order, cid, e, target, nums): her move against the worm `target` ({entity, distance}),
--   nil when `target` is no worm, false and why when the order cannot go on -- a worm with no
--   technique too (a worm is never a gun fight standing in its range);
--   circling -- out of the worm's keep-off (combat_threat.structure_reach) she heals to HEAL_SHARE
--   first; then straight in to her gun's range less her walk's arrival and round the worm there
--   (combat_dodge.orbit: turned 45 degrees to the other side at every look, off acid), shooting it all the
--   while but in a puddle -- her shots slow her, and the acid costs her more than the spit that left it --,
--   inside the reach of the worms beside it too: the judge reckoned their fire; every member at the same
--   worm;
--   grenades -- in while her health covers the next throw (goes_from), her goal the grenade's range less her
--   walk's arrival, never nearer than its blast's radius plus that arrival; from anywhere in the grenade's
--   range she throws one (the capsule's own use from her inventory, LuaItemStack.use_capsule: a throw counts
--   only when a grenade left her or the use made something) and goes out of its reach at once -- toward the
--   others while they are parted: who only goes in and out stays on her side of the worm --; a member with
--   none left keeps out, round the worm to the others while they are parted, the order ends when no member
--   holds one;
-- - goes_from(order, e, nums, target): the health her body `e` goes at the structure `target` from without a
--   heal first: healed (HEAL_SHARE), but for a throw at a worm what that takes (worm_toll.throw: the bar of
--   the judge) -- healed after every spit that hit her, the throws came so far apart that the worm regrew
--   what each took off it, and it never fell;
-- - goes_in(order, cid, e, target): whether she is on her way in to a throw at the worm `target`, in its
--   range: the throw comes before she comes to the others -- they wait out of that range, farther off than
--   their guns reach, and called off each time she threw none;
-- - order.worm_state[cid] = {out, ready, misses, way = leave's {eighth = its bearing's, nil: none to go;
--   look = its last tick; judged, from = the tick it was last judged at and her place then; failed = the
--   eighths that brought her nowhere}}; order.acts counts each throw (a gain of the order's fight:
--   commands/clear_progress.lua).
local u = require("commands.init")
local geometry = require("commands.geometry")
local threat = require("commands.combat_threat")
local numbers = require("commands.combat_numbers")
local tools = require("commands.combat_tools")
local dodge = require("commands.combat_dodge")
local toll = require("commands.worm_toll")
local way_walk = require("commands.combat_way_walk")

local M = {}

M.MISSES = 3 -- throws in a row that throw nothing before the order ends
-- the share of her run a way out must bring her on along its bearing from one check of her progress to the
-- next (combat_way_walk.CHECK_TICKS): her turned steps give 0.7 of it on open ground, a slide along a shore
-- next to nothing
local PROGRESS_SHARE = 0.3
-- the walk a way out may take, in lengths of the straight one: past a tree or a pond, never round a lake
local DETOUR = 1.5
-- the cost of a way that ends in a worm's range, over any number of tiles spent in one
local STUCK = 1000

local function state(order, cid)
  order.worm_state = order.worm_state or {}
  order.worm_state[cid] = order.worm_state[cid] or {}
  return order.worm_state[cid]
end

function M.clear_of(e, worm)
  return threat.structure_reach(worm.name, e) + u.ARRIVE + threat.look_run(e)
end

-- Her move in to `stand` tiles off the worm, wherever round it no acid burns: a walk to the edge of its reach
-- (her walk's arrival into it), steps in turns inside it -- and outside it round the acid on her way: a way
-- to the edge and another from there on led her to and fro through one puddle.
local function go(cid, e, worm, stand)
  local reach = threat.structure_reach(worm.name, e)
  local goal = { x = worm.position.x, y = worm.position.y, within = stand }
  if u.distance(e.position, worm.position) <= reach or not dodge.clear(e, goal) then
    return dodge.circle(cid, e, goal)
  end
  return { walk = u.toward(worm.position, e.position, math.max(stand, reach - u.ARRIVE)) }
end

-- Her move out of the worm's reach, in turns, else none: straight away from it; while the members are parted
-- (nest_together) out and round it toward the others.
local function out_of(order, cid, e, worm)
  local reach = threat.structure_reach(worm.name, e)
  if u.distance(e.position, worm.position) > reach then
    return nil
  elseif order.parted then
    return dodge.spiral(cid, e, worm.position)
  end
  return dodge.circle(cid, e, u.toward(worm.position, e.position, reach + u.ARRIVE))
end

-- One grenade thrown at `at` from her inventory; whether one was (a grenade left her, or the use
-- made something -- then one is taken, a capsule whose use keeps its stack).
local function throw(e, at)
  local main = e.get_main_inventory()
  local stack = main and main.find_item_stack(tools.GRENADE)
  if not stack then
    return false
  end
  local before = main.get_item_count(tools.GRENADE)
  local made = stack.use_capsule(e, at) or {}
  if main.get_item_count(tools.GRENADE) < before then
    return true
  end
  if #made == 0 then
    return false
  end
  main.remove({ name = tools.GRENADE, count = 1 })
  return true
end

-- A throw that threw nothing: counted, the order ending at MISSES in a row (false, why).
local function missed(st, cid, e, worm, stand)
  st.misses = (st.misses or 0) + 1
  if st.misses >= M.MISSES then
    return false,
      string.format("grenade: #%d's throws at %s threw nothing %d times", cid, worm.name, st.misses)
  end
  return dodge.circle(cid, e, u.toward(worm.position, e.position, stand))
end

-- The grenade technique's move of a member who holds no grenade (module header).
local function empty_handed(order, cid, e, worm)
  if not tools.any_holds(order.members, tools.GRENADE) then
    return false, "grenade: none left in the group, " .. worm.name .. " stands"
  end
  local round = order.parted and dodge.orbit(cid, e, worm.position, M.clear_of(e, worm))
  return out_of(order, cid, e, worm) or round or { stand = true }
end

-- The grenade technique's move (module header).
local function grenade_move(order, cid, e, worm, distance)
  local grenade = tools.grenade(e.force)
  local st = state(order, cid)
  if st.out then
    local away = out_of(order, cid, e, worm)
    if away then
      return away
    end
    st.out = false
  end
  if tools.held(e, tools.GRENADE) == 0 then
    return empty_handed(order, cid, e, worm)
  end
  local stand = grenade.range - u.ARRIVE
  if distance > grenade.range then
    return go(cid, e, worm, stand)
  end
  if distance < grenade.radius + u.ARRIVE or game.tick < (st.ready or 0) then
    return dodge.circle(cid, e, u.toward(worm.position, e.position, stand))
  end
  if not throw(e, worm.position) then
    return missed(st, cid, e, worm, stand)
  end
  st.out, st.ready, st.misses, order.acts = true, game.tick + grenade.cooldown, 0, (order.acts or 0) + 1
  return out_of(order, cid, e, worm) or { stand = true }
end

function M.goes_in(order, cid, e, target)
  local throws = target.type == "turret" and order.technique ~= nil and order.technique.kind == "grenade"
  return throws and not state(order, cid).out and tools.held(e, tools.GRENADE) > 0
    and u.distance(e.position, target.position) <= threat.structure_reach(target.name, e)
end

-- The worms standing in the nest of `order` as its parts' records ({unit, name, x, y}; order.units: the dead
-- dropped by nest_fight), the attacked worm `target`, an entity, first.
local function standing_worms(order, target)
  local at = target.position
  local worms = { { unit = target.unit_number, name = target.name, x = at.x, y = at.y } }
  for _, rec in ipairs(order.parts or {}) do
    if rec.type == "turret" and rec.unit ~= target.unit_number and order.units[rec.unit] then
      worms[#worms + 1] = rec
    end
  end
  return worms
end

function M.goes_from(order, e, nums, target)
  local healed = threat.HEAL_SHARE * e.max_health
  if target.type ~= "turret" or not order.technique or order.technique.kind ~= "grenade" then
    return healed
  end
  local worms = standing_worms(order, target)
  return math.min(healed, toll.throw(e, nums, worms[1], worms, tools.grenade(e.force)).needs)
end

-- What her body `e` keeps off `worms`, read once for all the points asked about: {x, y, range = the tiles a
-- worm spits, clear = its clear_of} each.
local function holds_of(e, worms)
  local holds = {}
  for i, worm in ipairs(worms) do
    holds[i] = { x = worm.x, y = worm.y, range = numbers.reach(worm.name), clear = M.clear_of(e, worm) }
  end
  return holds
end

local function in_range(p, holds)
  for _, hold in ipairs(holds) do
    if u.distance(p, hold) <= hold.range then
      return true
    end
  end
  return false
end

-- Whether the point `p` lies within the clear_of and `margin` more tiles of one of `holds`.
local function held_at(p, holds, margin)
  for _, hold in ipairs(holds) do
    if u.distance(p, hold) <= hold.clear + margin then
      return true
    end
  end
  return false
end

local function bearing_of(eighth)
  return eighth * math.pi / 4
end

-- The first point of her body `e`'s straight way along `bearing` that lies off every one of `holds`, with
-- the room her steps' turns take round it, and the tiles to it.
local function way_end(e, holds, bearing)
  local tiles, room = u.ARRIVE, threat.look_run(e)
  while held_at(geometry.at_bearing(e.position, tiles, bearing), holds, room) do
    tiles = tiles + u.ARRIVE
  end
  return geometry.at_bearing(e.position, tiles, bearing), tiles
end

-- The tiles of a walk from `from` through `points` that lie in the range of one of `holds`, and
-- whether its end does.
local function exposed(from, points, holds)
  local tiles = 0
  for _, to in ipairs(points) do
    local leg = geometry.leg_points(from, to, 1)
    for _, p in ipairs(leg) do
      tiles = tiles + (in_range(p, holds) and u.distance(from, to) / #leg or 0)
    end
    from = to
  end
  return tiles, in_range(from, holds)
end

-- The eight straight ways out, the one with the fewest tiles in a worm's range first, then the shortest.
local function straight_ways(e, holds)
  local ways = {}
  for eighth = 0, 7 do
    local goal, tiles = way_end(e, holds, bearing_of(eighth))
    local fire = exposed(e.position, { goal }, holds)
    ways[#ways + 1] = { eighth = eighth, goal = goal, tiles = tiles, fire = fire }
  end
  table.sort(ways, function(a, b)
    if a.fire ~= b.fire then
      return a.fire < b.fire
    end
    return a.tiles < b.tiles or (a.tiles == b.tiles and a.eighth < b.eighth)
  end)
  return ways
end

-- What `way` costs her as her body `e` walks it: the tiles in a worm's range; STUCK and what is left of it
-- for one that ends in one. From a place in none (not `inside`) nil for one that enters any or ends short of
-- its goal.
local function walk_cost(e, way, holds, inside)
  local track = way_walk.track(e, way.goal, DETOUR * way.tiles)
  local left = u.distance(track[#track], way.goal)
  local fire, stuck = exposed(e.position, track, holds)
  if not inside then
    return fire == 0 and left == 0 and 0 or nil
  end
  return stuck and STUCK + left or fire
end

-- The cheapest of her ways out (its eighth) but the `failed` ones, or nil. The ground is read for one way
-- after the other, only until none of those left could be cheaper even with nothing standing on it.
local function way_out(e, holds, inside, failed)
  local best, least
  for _, way in ipairs(straight_ways(e, holds)) do
    if (way.fire > 0 and not inside) or (best and least <= way.fire) then
      break
    end
    local cost = not failed[way.eighth] and walk_cost(e, way, holds, inside)
    if cost and (not best or cost < least) then
      best, least = way.eighth, cost
    end
  end
  return best
end

-- `way` with its next check of her progress begun here and now.
local function checked(e, way)
  way.judged = game.tick
  way.from = { x = e.position.x, y = e.position.y }
  return way
end

-- A way chosen from where she stands, but for the `failed` ones; in a worm's range she always gets one: with
-- none left each is tried again, from where the others brought her.
local function new_way(e, holds, inside, failed)
  local eighth = way_out(e, holds, inside, failed)
  if not eighth and inside then
    failed = {}
    eighth = way_out(e, holds, inside, failed)
  end
  return checked(e, { eighth = eighth, failed = failed, look = game.tick })
end

-- Whether `way` brought her on along its bearing since it was last judged.
local function brings_on(e, way)
  local bearing, p = bearing_of(way.eighth), e.position
  local on = (p.x - way.from.x) * math.cos(bearing) + (p.y - way.from.y) * math.sin(bearing)
  return on >= PROGRESS_SHARE * (game.tick - way.judged) * threat.run_speed(e)
end

-- Her way at this look: `last`, her last look's, while it brings her on, else one chosen anew (module header:
-- leave).
local function way_now(e, holds, last)
  local inside = in_range(e.position, holds)
  local goes_on = last and last.judged and game.tick - last.look <= 2 * threat.LOOK_TICKS
  if not goes_on or (inside and not last.eighth) then
    return new_way(e, holds, inside, {})
  end
  last.look = game.tick
  if game.tick - last.judged < way_walk.CHECK_TICKS then
    return last
  elseif not last.eighth then
    return new_way(e, holds, inside, {})
  elseif brings_on(e, last) then
    return checked(e, last)
  end
  last.failed[last.eighth] = true
  return new_way(e, holds, inside, last.failed)
end

function M.leave(order, cid, e, target)
  if target.type ~= "turret" then
    return nil
  end
  local st, holds = state(order, cid), holds_of(e, standing_worms(order, target))
  if not held_at(e.position, holds, 0) then
    st.way = nil
    return nil
  end
  st.way = way_now(e, holds, st.way)
  if not st.way.eighth then
    return nil
  end
  return dodge.circle(cid, e, (way_end(e, holds, bearing_of(st.way.eighth))))
end

-- The circling technique's move (module header).
local function circle_move(cid, e, worm, distance, nums)
  local reach = threat.structure_reach(worm.name, e)
  if distance > reach and e.health < threat.HEAL_SHARE * e.max_health then
    return { stand = true } -- (healed before she goes in)
  end
  local stand = nums.range - u.ARRIVE
  if distance > reach then
    return go(cid, e, worm, stand)
  end
  local move = dodge.orbit(cid, e, worm.position, stand)
  move.target = not dodge.acid_at(e) and worm or nil
  return move
end

function M.move(order, cid, e, target, nums)
  local technique, worm = order.technique, target.entity
  if worm.type ~= "turret" then
    return nil
  end
  if not technique then
    return false, "worm: " .. worm.name .. " is fought only on the move or by grenades (no technique)"
  end
  if technique.kind == "grenade" then
    return grenade_move(order, cid, e, worm, target.distance)
  end
  return circle_move(cid, e, worm, target.distance, nums)
end

-- Tiles off its worm the order's technique stands at for her body `e` (the judge's stand,
-- commands/nest_technique.lua): the grenade's range, or her gun's, less her walk's arrival.
function M.stand_off(order, e, nums)
  if order.technique.kind == "grenade" then
    return tools.grenade(e.force).range - u.ARRIVE
  end
  return nums.range - u.ARRIVE
end

return M

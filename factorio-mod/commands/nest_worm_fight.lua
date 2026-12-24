-- A clearing's worm fought by its technique (factorio-ai docs/combat.md 3.5; P28, his answer to
-- question 5 and his words on the clearing; the technique judged by commands/nest_technique.lua):
-- a member's next move against the worm she targets, for commands/nest_fight.lua.
--
-- Why: her gun does not outreach a worm, and a worm hits only a target that keeps one direction:
-- she fights it on the move, circling it with her gun, or throws grenades from the edge of its
-- range and goes out at once -- inside its range she never moves in a constant direction
-- (combat_dodge) nor stands in its acid. Never with static turrets.
-- What:
-- - stand_off(order, e, nums): the tiles off its worm her technique's step stands at at least
--   (a circling move carries its own circle's: move.off);
-- - leave(order, cid, e, target): her steps out of the reach of `target` when it is a worm, off the order's
--   other worms where she can, until she may mill where she waits without entering it again; else nil;
-- - move(order, cid, e, target, nums): her move against the worm `target` ({entity, distance}),
--   nil when `target` is no worm, false and why when the order cannot go on -- a worm with no
--   technique too (a worm is never a gun fight standing in its range);
--   circling -- out of the worm's keep-off (combat_threat.structure_reach) she heals to HEAL_SHARE
--   first; then in to the middle of her arc (nest_worm_arc.best: the longest part of a circle from
--   her gun's range less her walk's arrival out to her gun's range, out of every other standing
--   worm's reach), along it round the
--   worm (combat_dodge.orbit: turned 45 degrees to the other side at every look, off acid and off
--   the other worms' reach, back the other way at the arc's end -- no step at all: out of the
--   worm's reach), shooting it all the while; every member at the same worm;
--   grenades -- out of the worm's keep-off she heals to HEAL_SHARE first; then in, her goal the
--   grenade's range less her walk's arrival, never nearer than its blast's radius plus that
--   arrival; from anywhere in the grenade's range she throws one (the capsule's own use from her
--   inventory, LuaItemStack.use_capsule: a throw counts only when a grenade left her or the use made
--   something) and goes out of its reach at once; a member with none left keeps out, the order ends
--   when no member holds one;
-- - order.worm_state[cid] = {out, ready, misses}; order.acts counts each throw (a step of the
--   order's progress: commands/clear_progress.lua).
local u = require("commands.init")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local dodge = require("commands.combat_dodge")
local arcs = require("commands.nest_worm_arc")

local M = {}

M.MISSES = 3 -- throws in a row that throw nothing before the order ends

local function state(order, cid)
  order.worm_state = order.worm_state or {}
  order.worm_state[cid] = order.worm_state[cid] or {}
  return order.worm_state[cid]
end

-- Her move to `goal`: a walk out of the worm's reach (to its edge when `goal` lies inside -- her
-- walk's arrival into it), steps in turns inside it.
local function go(cid, e, worm, goal)
  local reach = threat.structure_reach(worm.name, e)
  if u.distance(e.position, worm.position) <= reach then
    return dodge.circle(cid, e, goal)
  end
  if u.distance(goal, worm.position) > reach then
    return { walk = goal }
  end
  return { walk = u.toward(worm.position, e.position, reach - u.ARRIVE) }
end

-- Her move out of the worm's reach (straight away from it, in turns), else none.
local function out_of(cid, e, worm)
  local reach = threat.structure_reach(worm.name, e)
  if u.distance(e.position, worm.position) > reach then
    return nil
  end
  return dodge.circle(cid, e, u.toward(worm.position, e.position, reach + u.ARRIVE))
end

-- Whether a member of the order still holds a grenade.
local function any_grenade(order)
  for cid in pairs(order.members) do
    local c = storage.companions and storage.companions[cid]
    if c and c.entity and c.entity.valid and tools.held(c.entity, tools.GRENADE) > 0 then
      return true
    end
  end
  return false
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

-- The grenade technique's move (module header).
local function grenade_move(order, cid, e, worm, distance)
  local grenade = tools.grenade(e.force)
  local st = state(order, cid)
  if st.out then
    local away = out_of(cid, e, worm)
    if away then
      return away
    end
    if e.health < threat.HEAL_SHARE * e.max_health then
      return { stand = true }
    end
    st.out = false
  end
  if tools.held(e, tools.GRENADE) == 0 then
    if not any_grenade(order) then
      return false, "grenade: none left in the group, " .. worm.name .. " stands"
    end
    return out_of(cid, e, worm) or { stand = true }
  end
  local stand = grenade.range - u.ARRIVE
  if distance > grenade.range then
    return go(cid, e, worm, u.toward(worm.position, e.position, stand))
  end
  if distance < grenade.radius + u.ARRIVE or game.tick < (st.ready or 0) then
    return dodge.circle(cid, e, u.toward(worm.position, e.position, stand))
  end
  if not throw(e, worm.position) then
    return missed(st, cid, e, worm, stand)
  end
  st.out, st.ready, st.misses, order.acts = true, game.tick + grenade.cooldown, 0, (order.acts or 0) + 1
  return out_of(cid, e, worm) or { stand = true }
end

-- The other worms of the order still standing (order.units: the dead dropped by nest_fight).
local function other_worms(order, worm)
  local others = {}
  for _, rec in ipairs(order.parts or {}) do
    if rec.type == "turret" and rec.unit ~= worm.unit_number and order.units[rec.unit] then
      others[#others + 1] = rec
    end
  end
  return others
end

function M.clear_of(e, worm)
  return threat.structure_reach(worm.name, e) + u.ARRIVE + threat.look_run(e)
end

function M.leave(order, cid, e, target)
  local clear = target.type == "turret" and M.clear_of(e, target)
  if not clear or u.distance(e.position, target.position) > clear then
    return nil
  end
  local goal = u.toward(target.position, e.position, clear + u.ARRIVE)
  local others = other_worms(order, target)
  local move = dodge.circle(cid, e, goal, function(q)
    return arcs.clear(e, q, others)
  end)
  return move.step and move or dodge.circle(cid, e, goal)
end

-- Her step along her arc round `worm` (nest_worm_arc): round it on the circle `stand` off it, her
-- turns only off the other worms' reach, back the other way once the arc ends ahead of her; no
-- such step: out of the worm's reach.
local function arc_step(cid, e, worm, stand, others)
  local function safe(q)
    return arcs.clear(e, q, others)
  end
  if not safe(dodge.orbit_goal(cid, e, worm.position, stand)) then
    dodge.reverse(cid) -- (the arc ends ahead of her)
  end
  local move = dodge.orbit(cid, e, worm.position, stand, safe)
  if not move.step then
    return out_of(cid, e, worm) or { stand = true }
  end
  move.target = worm
  return move
end

-- The circling technique's move (module header): healed out of its reach, in to the middle of her
-- arc at her gun's range less her arrival, then along the arc.
local function circle_move(order, cid, e, worm, distance, nums)
  local reach = threat.structure_reach(worm.name, e)
  if distance > reach and e.health < threat.HEAL_SHARE * e.max_health then
    return { stand = true } -- (healed before she goes in)
  end
  local others = other_worms(order, worm)
  local arc = arcs.best(e, worm, others, arcs.radii(nums.range))
  local stand = arc and arc.off or nums.range - u.ARRIVE
  local move
  if distance > reach then
    local p = worm.position
    local goal = arc and { x = p.x + stand * math.cos(arc.middle), y = p.y + stand * math.sin(arc.middle) }
    move = go(cid, e, worm, goal or u.toward(p, e.position, stand))
  else
    move = arc_step(cid, e, worm, stand, others)
  end
  move.off = stand -- (the circle her step stands on: nest_fight's technique_step)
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
  return circle_move(order, cid, e, worm, target.distance, nums)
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

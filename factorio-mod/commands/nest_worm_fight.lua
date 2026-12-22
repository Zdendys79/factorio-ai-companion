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
-- - move(order, cid, e, target, nums): her move against the worm `target` ({entity, distance}),
--   nil when `target` is no worm, false and why when the order cannot go on -- a worm with no
--   technique too (a worm is never a gun fight standing in its range);
--   circling -- out of the worm's keep-off (combat_threat.structure_reach) she heals to HEAL_SHARE
--   first; then in to her gun's range less her walk's arrival, round the worm on that circle
--   (combat_dodge.orbit: turned 45 degrees to the other side at every look, off acid), shooting it
--   all the while; every member at the same worm;
--   grenades -- out of the worm's keep-off she heals to HEAL_SHARE first; then in, to the
--   grenade's range less her walk's arrival, never nearer than its blast's radius plus that
--   arrival, throws one (the capsule's own use from her inventory, LuaItemStack.use_capsule: a
--   throw counts only when a grenade left her or the use made something) and goes out of its
--   reach at once; a member with none left keeps out, the order ends when no member holds one;
-- - order.worm_state[cid] = {out, ready, misses}; order.acts counts each throw (a step of the
--   order's progress: commands/clear_progress.lua).
local u = require("commands.init")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local dodge = require("commands.combat_dodge")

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

local function grenades_of(e)
  local main = e.get_main_inventory()
  return main and main.get_item_count(tools.GRENADE) or 0
end

-- Whether a member of the order still holds a grenade.
local function any_grenade(order)
  for cid in pairs(order.members) do
    local c = storage.companions and storage.companions[cid]
    if c and c.entity and c.entity.valid and grenades_of(c.entity) > 0 then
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
  if grenades_of(e) == 0 then
    if not any_grenade(order) then
      return false, "grenade: none left in the group, " .. worm.name .. " stands"
    end
    return out_of(cid, e, worm) or { stand = true }
  end
  local stand = grenade.range - u.ARRIVE
  if distance > stand then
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

-- The circling technique's move (module header).
local function circle_move(cid, e, worm, distance, nums)
  local reach = threat.structure_reach(worm.name, e)
  if distance > reach and e.health < threat.HEAL_SHARE * e.max_health then
    return { stand = true } -- (healed before she goes in)
  end
  local stand = nums.range - u.ARRIVE
  if distance > reach then
    return go(cid, e, worm, u.toward(worm.position, e.position, stand))
  end
  local move = dodge.orbit(cid, e, worm.position, stand)
  move.target = worm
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

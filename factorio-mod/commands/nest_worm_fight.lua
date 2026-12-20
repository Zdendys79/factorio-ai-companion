-- A clearing's worm fought by its technique (factorio-ai docs/combat.md 3.5; P28, his answer to
-- question 5; the technique judged by commands/nest_technique.lua): a member's next move against
-- the worm she targets, for commands/nest_clear.lua's fight.
--
-- Why: her gun does not outreach a worm; grenades thrown from the edge of its range and turrets
-- set at their range kill it while she spends as little time as she can in its range -- and inside
-- it she never moves in a constant direction (combat_dodge.circle) nor stands in its acid.
-- What:
-- - stand_off(order, e): the tiles off its worm her technique's step stands at;
-- - move(order, cid, e, target): her move against the worm `target` ({entity, distance}), nil when
--   `target` is no worm (the guns' fight then), false and why when the order cannot go on -- a worm
--   with no technique too (a worm is never a gun fight);
--   grenades -- out of the worm's keep-off (combat_threat.structure_reach) she heals to
--   HEAL_SHARE first; then in, to the grenade's range less her walk's arrival, never nearer than
--   its blast's radius plus that arrival, throws one (the capsule's own use from her inventory,
--   LuaItemStack.use_capsule: a throw counts only when a grenade left her or the use made
--   something) and goes out of its reach at once; a member with none left keeps out, the order
--   ends when no member holds one;
--   turret creep -- the holder walks to her reach of each of the worm's spots (chosen when the
--   order was judged, commands/nest_turret_spots.lua), fells the trees and rocks on one (P7),
--   places a turret from her inventory (taken first, given back when it cannot stand) and fills
--   it with what of its magazines fits (only what went in taken from her), then goes out of the
--   worm's reach; the others keep out of it; the guns of every member shoot the units that come;
-- - pickup(order, cid, e): the holder's move picking up the placed turrets whose worm is dead (her
--   own mining, at her reach); each pick-up checked -- the turret and its magazines back in her
--   inventory, else a fault logged; nil when none is due;
-- - pending(order): whether a placed turret still stands; check(order): the last pick-up checked
--   (the order's end: its turret gone before the holder's next look);
-- - order.placed = {{turret, worm, spot}} every turret placed in this order, across its worms;
--   order.worm_state[cid] = {out, ready, misses}; order.acted = true at each throw or placing (the
--   order's deadline is renewed).
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local threat = require("commands.combat_threat")
local tools = require("commands.combat_tools")
local dodge = require("commands.combat_dodge")
local spots = require("commands.nest_turret_spots")
local base_map = require("commands.base_map")

local M = {}

M.MISSES = 3 -- throws in a row that throw nothing before the order ends

local function state(order, cid)
  order.worm_state = order.worm_state or {}
  order.worm_state[cid] = order.worm_state[cid] or {}
  return order.worm_state[cid]
end

-- The point `off` tiles from `from` towards `to`.
local function toward(from, to, off)
  local length = u.distance(from, to)
  if length == 0 then
    return { x = from.x, y = from.y }
  end
  return { x = from.x + (to.x - from.x) / length * off, y = from.y + (to.y - from.y) / length * off }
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
  return { walk = toward(worm.position, e.position, reach - u.ARRIVE) }
end

-- Her move out of the worm's reach (straight away from it, in turns), else none.
local function out_of(cid, e, worm)
  local reach = threat.structure_reach(worm.name, e)
  if u.distance(e.position, worm.position) > reach then
    return nil
  end
  return dodge.circle(cid, e, toward(worm.position, e.position, reach + u.ARRIVE))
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
  return dodge.circle(cid, e, toward(worm.position, e.position, stand))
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
    return go(cid, e, worm, toward(worm.position, e.position, stand))
  end
  if distance < grenade.radius + u.ARRIVE or game.tick < (st.ready or 0) then
    return dodge.circle(cid, e, toward(worm.position, e.position, stand))
  end
  if not throw(e, worm.position) then
    return missed(st, cid, e, worm, stand)
  end
  st.out, st.ready, st.misses, order.acted = true, game.tick + grenade.cooldown, 0, true
  return out_of(cid, e, worm) or { stand = true }
end

-- Her magazines of `ammo` put into `turret`: what fits of `magazines`, only that taken from her.
local function fill(main, turret, ammo, magazines)
  local count = math.min(magazines, main.get_item_count(ammo))
  if count <= 0 then
    return
  end
  local put = turret.insert({ name = ammo, count = count })
  if put > 0 then
    main.remove({ name = ammo, count = put })
  end
end

-- One turret placed at `spot` from her inventory and filled; the turret, or nil and why. The
-- turret is taken from her first and given back when it cannot stand.
local function place(e, spot, ammo, magazines)
  local main = e.get_main_inventory()
  if main.remove({ name = tools.TURRET, count = 1 }) < 1 then
    return nil, "turret: none left in her inventory"
  end
  local surface, spec = e.surface, { name = tools.TURRET, position = spot, force = e.force }
  local turret = surface.can_place_entity(spec) and surface.create_entity(spec)
  if not turret then
    main.insert({ name = tools.TURRET, count = 1 })
    return nil, string.format("turret: it cannot stand at (%.1f,%.1f)", spot.x, spot.y)
  end
  base_map.add(turret)
  fill(main, turret, ammo, magazines)
  return turret
end

-- The plan's row of `worm` (its count, magazines and spots), or nil.
local function row_of(order, worm)
  for _, row in ipairs(order.technique.worms) do
    if row.unit == worm.unit_number then
      return row
    end
  end
  return nil
end

-- The turret placed on the worm's spot `i` in this order, when it still stands.
local function placed_at(order, worm, i)
  for _, rec in ipairs(order.placed or {}) do
    if rec.worm == worm.unit_number and rec.spot == i and rec.turret.valid then
      return rec.turret
    end
  end
  return nil
end

-- Her move at the worm's spot `i` within her reach: the nearest tree or rock on it felled (P7), a
-- member standing on it waited for, else the turret placed (nil once it stands); a spot where it
-- cannot stand given up for the next (next_spot; false and why once none is left).
-- Her mining of `entity` (a tree or rock on a spot, a turret picked up), stamped as a clearing's
-- (storage.clearing_mining: the stray-mining check of queues_harvest leaves it alone).
local function mine(cid, e, entity)
  storage.clearing_mining = storage.clearing_mining or {}
  storage.clearing_mining[cid] = game.tick
  e.selected = entity
  e.mining_state = { mining = true, position = entity.position }
  return { stand = true }
end

-- The worm's spot `i` given up for the next one round it (a unit, an item or new ground on it):
-- true, or false and why once TRIES x its count were given up.
local function next_spot(order, e, worm, row, i)
  row.moved = (row.moved or 0) + 1
  local taken = {}
  for _, spot in ipairs(row.spots) do
    taken[#taken + 1] = spot
  end
  for _, rec in ipairs(order.placed or {}) do
    taken[#taken + 1] = rec.turret.valid and rec.turret.position or nil
  end
  local off = tools.turret(e.force, order.technique.ammo).range - u.ARRIVE
  local base = e.force.get_spawn_position(e.surface)
  local found = row.moved <= spots.TRIES * row.count
    and spots.pick(e.surface, e.force, worm.position, base, off, 1, taken)
  if not found then
    return false, string.format("turret: no spot left round %s (%d given up)", worm.name, row.moved)
  end
  row.spots[i] = found[1]
  return true
end

local function at_spot(order, cid, e, worm, row, i)
  local spot = row.spots[i]
  local blocking = spots.blockers(e.surface, spot)
  if #blocking > 0 then
    return mine(cid, e, blocking[1])
  end
  local ready = spots.state(e.surface, e.force, spot)
  if ready == "fell" then
    return { stand = true } -- (a member on it: she moves on at her next look)
  end
  local turret, why
  if ready then
    turret, why = place(e, spot, order.technique.ammo, row.magazines)
  end
  if not turret then
    local moved, none = next_spot(order, e, worm, row, i)
    return moved and { stand = true } or false, why or none
  end
  order.placed = order.placed or {}
  order.placed[#order.placed + 1] = { turret = turret, worm = worm.unit_number, spot = i }
  order.acted = true
  return nil
end

-- The turret creep's move (module header).
local function turret_move(order, cid, e, worm)
  local row = row_of(order, worm)
  if cid ~= order.technique.holder or not row then
    return out_of(cid, e, worm) or { stand = true }
  end
  local reach = (e.reach_distance or 10) - 0.5
  for i, spot in ipairs(row.spots) do
    if not placed_at(order, worm, i) then
      local out = u.distance(e.position, worm.position) > threat.structure_reach(worm.name, e)
      if out and e.health < threat.HEAL_SHARE * e.max_health then
        return { stand = true } -- (healed before she goes in, as a thrower)
      end
      if u.distance(e.position, spot) > reach then
        return go(cid, e, worm, toward(spot, e.position, reach - u.ARRIVE))
      end
      local move, why = at_spot(order, cid, e, worm, row, i)
      if move ~= nil then
        return move, why
      end
    end
  end
  return out_of(cid, e, worm) or { stand = true }
end

function M.move(order, cid, e, target)
  local technique, worm = order.technique, target.entity
  if worm.type ~= "turret" then
    return nil
  end
  if not technique then
    return false, "worm: " .. worm.name .. " is fought only by turret creep or grenades (no technique)"
  end
  if technique.kind == "grenade" then
    return grenade_move(order, cid, e, worm, target.distance)
  end
  return turret_move(order, cid, e, worm)
end

-- Tiles off its worm the order's technique stands at for her body `e` (the judge's stand,
-- commands/nest_technique.lua): the grenade's range, or the turrets' range plus her reach, less
-- her walk's arrival.
function M.stand_off(order, e)
  if order.technique.kind == "grenade" then
    return tools.grenade(e.force).range - u.ARRIVE
  end
  return tools.turret(e.force, order.technique.ammo).range - u.ARRIVE + (e.reach_distance or 10)
end

function M.pending(order)
  for _, rec in ipairs(order.placed or {}) do
    if rec.turret.valid then
      return true
    end
  end
  return false
end

-- What she holds of the turret and its ammo (her main inventory and her ammo slots: a picked-up
-- magazine may go to either).
local function counts(e, ammo)
  local main = e.get_main_inventory()
  local slots = e.get_inventory(defines.inventory.character_ammo)
  return main.get_item_count(tools.TURRET),
    main.get_item_count(ammo) + (slots and slots.get_item_count(ammo) or 0)
end

-- The pick-up under way checked once its turret is gone: the turret and its magazines in her
-- inventory, else a fault logged.
local function checked(order, e)
  if not (e and e.valid) then
    return
  end
  local picking = order.picking
  if not picking or picking.turret.valid then
    return
  end
  order.picking = nil
  local turrets, ammo = counts(e, order.technique.ammo)
  if turrets < picking.turrets + 1 or ammo < picking.ammo + picking.inside then
    log(
      string.format(
        "[ai-companion] [FAULT] nest turrets: a picked-up turret gave %d turret(s), %d of %d magazines back",
        turrets - picking.turrets,
        ammo - picking.ammo,
        picking.inside
      )
    )
  end
end

-- The first placed turret whose worm is dead and still stands, or nil.
local function due(order)
  for _, rec in ipairs(order.placed or {}) do
    local worm = nest_book.entity_of(rec.worm)
    if rec.turret.valid and not (worm and worm.valid) then
      return rec.turret
    end
  end
  return nil
end

function M.check(order)
  local holder = order.technique and order.technique.holder
  local c = holder and storage.companions and storage.companions[holder]
  checked(order, c and c.entity)
end

function M.pickup(order, cid, e)
  if not order.technique or cid ~= order.technique.holder then
    return nil
  end
  checked(order, e)
  local turret = due(order)
  if not turret then
    return nil
  end
  local reach = (e.reach_distance or 10) - 0.5
  if u.distance(e.position, turret.position) > reach then
    return { walk = toward(turret.position, e.position, reach - u.ARRIVE) }
  end
  if not (order.picking and order.picking.turret == turret) then
    local turrets, ammo = counts(e, order.technique.ammo)
    local inside = turret.get_item_count(order.technique.ammo)
    order.picking = { turret = turret, turrets = turrets, ammo = ammo, inside = inside }
  end
  return mine(cid, e, turret)
end

return M

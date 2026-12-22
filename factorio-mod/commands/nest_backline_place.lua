-- A nest clearing's backline placed, fought beside and picked up (factorio-ai docs/combat.md 3.5;
-- P28, his words: the mod places a turret, fills it with ammunition at once and moves on or places
-- the next; the companions come back to the backline and run round it so that its turrets destroy
-- the units; the turrets are hers, picked up when the nest is done). The plan:
-- commands/nest_backline.lua.
--
-- Why: the units are the turrets' targets, not hers; each turret stands where the judge counted it
-- and goes back into her inventory once its work is done -- none is left behind (P6: they are made
-- of the base's plates).
-- What:
-- - place_move(order, cid, e, forward): member `cid`'s next move placing her spots of the backline
--   (`forward` false) or inside the nest (true): her walk to her reach of the spot (off it to the
--   backline's home when she stands on it), the trees and rocks on it felled (P7), another member
--   standing on it waited for, the turret placed from her inventory and filled with its magazines
--   from her main inventory and her ammo slots, as the judge counts them (turret_place.place:
--   taken first, given back when it cannot stand; only what went in taken); a spot where it
--   cannot stand given up for the next one on its arc (false and why once TRIES x the spots were
--   given up; at once when she holds no turret; a spot inside the nest dropped instead); nil once
--   she has none left;
-- - placed(order, forward): whether every spot of that kind had its turret placed; unready(order):
--   why the backline cannot take the lure yet -- a spot not placed, or a standing backline turret
--   short of its magazines (each member fills her own from what she carries: place_move, once her
--   spots stand) -- or nil (P28: the lure never starts before the backline is armed);
-- - armed(order): whether a turret of the backline (no forward one) stands holding ammo -- her
--   refuge (P28); none placed, or none armed, is no refuge;
-- - at_backline(order, e): whether she stands at the backline's home (within HOME_BACK: behind
--   its arc) with an armed turret of it standing: only there is a fight hers to take, in their
--   range she is not yet (P28: the run back to them is a flight, never an engagement);
-- - round(order, cid, e, reach): her step round the backline's home (combat_dodge.orbit at a
--   spot's gap) once she is within `reach` (the combat loop's refuge reach) of it, armed
--   while she fights units there; nil away from it;
-- - pickup(order, cid, e, moving): her move picking up her placed turrets once no structure of
--   the nest stands (`moving`: only the adopted ones to be set again, in the backline phase) --
--   her own mining at her reach, a damaged one repaired first while she holds a pack
--   (commands/nest_backline_repair.lua); each pick-up checked -- the turret and its magazines back in her
--   inventory, else a fault logged; nil when none is due;
-- - pending(order): whether a turret a member placed still stands (another's is booked at the
--   end: a pick-up task of hers); check(order): every member's last
--   pick-up checked (the order's end); book(order): the turrets still standing booked for a pick-up
--   of their own or a later order on the nest (commands/nest_turret_left.lua);
-- - adopted(order): an earlier order's turrets the order adopted (order.placed) marked as the
--   backline judged them (nest_backline.adopted): a kept one stands as a backline turret, a moving
--   one is picked up by its placer before she places her spots (place_move), its turret set again;
-- - on_died(ev): a turret under a member's pick-up destroyed (on_entity_died): her check logs it
--   as lost, not as a pick-up that gave nothing back;
-- - order.placed = {{turret, spot, placer, move}}; order.picking[cid] = her pick-up under way.
local u = require("commands.init")
local tools = require("commands.combat_tools")
local spots = require("commands.nest_turret_spots")
local turret_place = require("commands.turret_place")
local turrets_left = require("commands.nest_turret_left")
local dodge = require("commands.combat_dodge")
local repair = require("commands.nest_backline_repair")
local HOME_BACK = require("commands.nest_backline").HOME_BACK

local M = {}

-- Her mining of `entity` (a tree or rock on a spot, a turret picked up), stamped as a clearing's
-- (storage.clearing_mining: the stray-mining check of queues_harvest leaves it alone).
local function mine(cid, e, entity)
  storage.clearing_mining = storage.clearing_mining or {}
  storage.clearing_mining[cid] = game.tick
  e.selected = entity
  e.mining_state = { mining = true, position = entity.position }
  return { stand = true }
end

-- Whether spot `i` had its turret placed in this order, or was dropped (a spot inside the nest
-- that failed).
local function done_at(order, i)
  if order.backline.spots[i].dropped then
    return true
  end
  for _, rec in ipairs(order.placed or {}) do
    if rec.spot == i then
      return true
    end
  end
  return false
end

-- Spot `i` given up for the next one on its arc: true, or false and why once TRIES x the spots
-- were given up.
local function next_spot(order, e, i)
  local backline = order.backline
  local spot = backline.spots[i]
  backline.moved = (backline.moved or 0) + 1
  local taken = {}
  for _, other in ipairs(backline.spots) do
    taken[#taken + 1] = other
  end
  local radius = u.distance(backline.centre, spot)
  local found = backline.moved <= spots.TRIES * #backline.spots
    and spots.pick(e.surface, e.force, backline.centre, spot, radius, 1, taken)
  if not found then
    return false, string.format("turret: no spot left for the backline (%d given up)", backline.moved)
  end
  found[1].placer, found[1].forward = spot.placer, spot.forward
  backline.spots[i] = found[1]
  return true
end

-- Her move at spot `i` within her reach (module header); nil once its turret stands.
local function at_spot(order, cid, e, i)
  local backline = order.backline
  local spot = backline.spots[i]
  if u.distance(e.position, spot) < spots.SPOT_GAP then
    return { walk = backline.home } -- (she stands on it: the gather point lies on the arc)
  end
  local blocking = spots.blockers(e.surface, spot)
  if #blocking > 0 then
    return mine(cid, e, blocking[1])
  end
  local ready = spots.state(e.surface, e.force, spot)
  if ready == "fell" then
    return { stand = true } -- (a member on it: she moves on at her next look)
  end
  if e.get_main_inventory().get_item_count(tools.TURRET) < 1 then
    return false, "turret: none left in her inventory" -- (no spot's fault: the order cannot go on)
  end
  local turret, why
  if ready then
    local inventories = { e.get_main_inventory(), e.get_inventory(defines.inventory.character_ammo) }
    turret, why = turret_place.place(e, spot, backline.ammo, backline.each, inventories)
  end
  if not turret then
    local moved, none = next_spot(order, e, i)
    return moved and { stand = true } or false, why or none
  end
  order.placed = order.placed or {}
  order.placed[#order.placed + 1] = { turret = turret, spot = i, placer = cid }
  local text = "[ai-companion] backline: #%d set a turret at (%.1f,%.1f) holding %d of %d magazines"
  log(string.format(text, cid, spot.x, spot.y, turret.get_item_count(backline.ammo), backline.each))
  return nil
end

-- The magazines a standing backline turret (not one inside the nest, not one to be moved) lacks
-- of its `each`; 0 for any other.
local function short_of(order, rec)
  local spot = rec.spot and order.backline.spots[rec.spot]
  if not rec.turret.valid or (spot and spot.forward) or rec.move then
    return 0
  end
  return math.max(0, order.backline.each - rec.turret.get_item_count(order.backline.ammo))
end

-- Her move filling a backline turret of hers short of its magazines from her main inventory and
-- her ammo slots; nil when none is short or she holds none.
local function arm(order, cid, e)
  local sources = { e.get_main_inventory(), e.get_inventory(defines.inventory.character_ammo) }
  local ammo = order.backline.ammo
  if sources[1].get_item_count(ammo) + (sources[2] and sources[2].get_item_count(ammo) or 0) < 1 then
    return nil
  end
  local reach = (e.reach_distance or 10) - 0.5
  for _, rec in ipairs(order.placed or {}) do
    local short = rec.placer == cid and short_of(order, rec) or 0
    if short > 0 and u.distance(e.position, rec.turret.position) > reach then
      return { walk = u.toward(rec.turret.position, e.position, reach - u.ARRIVE) }
    elseif short > 0 then
      turret_place.fill(sources, rec.turret, ammo, short)
      return { stand = true }
    end
  end
  return nil
end

function M.unready(order)
  if not M.placed(order, false) then
    return "the backline not placed"
  end
  for _, rec in ipairs(order.placed or {}) do
    local short = short_of(order, rec)
    if short > 0 then
      local p, each = rec.turret.position, order.backline.each
      local text = "the backline not armed: its turret at (%.1f,%.1f) holds %d of %d magazines"
      return string.format(text, p.x, p.y, each - short, each)
    end
  end
  return nil
end

function M.adopted(order)
  local moving = order.backline and order.backline.moving or {}
  for _, rec in ipairs(order.placed or {}) do
    rec.move = moving[rec.turret.unit_number] or nil
  end
end

-- Her move at the next spot of hers of that kind not yet placed (place_move), nil with none.
local function spot_move(order, cid, e, forward)
  local reach = (e.reach_distance or 10) - 0.5
  for i, spot in ipairs(order.backline and order.backline.spots or {}) do
    if spot.placer == cid and (spot.forward or false) == forward and not done_at(order, i) then
      if u.distance(e.position, spot) > reach then
        return { walk = u.toward(spot, e.position, reach - u.ARRIVE) }
      end
      local move, why = at_spot(order, cid, e, i)
      if move == false and forward then
        spot.dropped = true -- (a turret inside the nest is optional: never the order's end)
        log(string.format("[ai-companion] backline: #%d's spot inside the nest dropped: %s", cid, why))
      elseif move ~= nil then
        return move, why
      end
    end
  end
  return nil
end

function M.place_move(order, cid, e, forward)
  local moved = not forward and M.pickup(order, cid, e, true)
  if moved then
    return moved -- (an earlier order's turret off the arc: picked up to be set again)
  end
  local move, why = spot_move(order, cid, e, forward)
  if move ~= nil then
    return move, why
  end
  return not forward and arm(order, cid, e) or nil
end

function M.placed(order, forward)
  for i, spot in ipairs(order.backline and order.backline.spots or {}) do
    if (spot.forward or false) == forward and not done_at(order, i) then
      return false
    end
  end
  return true
end

-- Whether a backline turret `rec` of `backline` stands armed: valid, no forward or moving one, and
-- holding its ammo or firing (a turret's shooting_target: a firing one is armed whatever its
-- inventory reads).
local function armed_one(backline, rec)
  local spot = rec.spot and backline.spots[rec.spot] -- (none: one adopted from an earlier order)
  if not rec.turret.valid or (spot and spot.forward) or rec.move then
    return false
  end
  return rec.turret.get_item_count(backline.ammo) > 0 or rec.turret.shooting_target ~= nil
end

-- The backline's turrets as read (place, valid, ammo), logged once when an armed backline reads
-- unarmed: what took her refuge (the next run's evidence).
local function lost_refuge(order)
  local parts = {}
  for _, rec in ipairs(order.placed or {}) do
    local t = rec.turret
    parts[#parts + 1] = t.valid and string.format("(%.0f,%.0f) %d", t.position.x, t.position.y,
      t.get_item_count(order.backline.ammo)) or "gone"
  end
  log("[ai-companion] backline: its armed turrets read unarmed: " .. table.concat(parts, ", "))
end

function M.armed(order)
  local backline = order.backline
  if not backline then
    return false
  end
  for _, rec in ipairs(order.placed or {}) do
    if armed_one(backline, rec) then
      order.was_armed = true
      return true
    end
  end
  if order.was_armed then
    order.was_armed = nil
    lost_refuge(order)
  end
  return false
end

function M.at_backline(order, e)
  return M.armed(order) and u.distance(e.position, order.backline.home) <= HOME_BACK
end

function M.round(order, cid, e, reach)
  if not (M.armed(order) and u.distance(e.position, order.backline.home) <= math.max(reach, HOME_BACK)) then
    return nil
  end
  return dodge.orbit(cid, e, order.backline.home, spots.SPOT_GAP)
end

-- What she holds of the turret and its ammo (her main inventory and her ammo slots: a picked-up
-- magazine may go to either).
local function counts(e, ammo)
  local main = e.get_main_inventory()
  local slots = e.get_inventory(defines.inventory.character_ammo)
  if not ammo then
    return main.get_item_count(tools.TURRET), 0
  end
  return main.get_item_count(tools.TURRET),
    main.get_item_count(ammo) + (slots and slots.get_item_count(ammo) or 0)
end

-- The ammo a placed turret holds: the backline's, else (one adopted by an order with no backline)
-- the item in its ammo slot, nil when empty.
local function ammo_of(order, turret)
  if order.backline then
    return order.backline.ammo
  end
  local inventory = turret.get_inventory(defines.inventory.turret_ammo)
  local slot = inventory and inventory[1]
  return slot and slot.valid_for_read and slot.name or nil
end

-- Her pick-up under way checked once its turret is gone: the turret and its magazines in her
-- inventory, else a fault logged.
local function checked(order, cid, e)
  local picking = order.picking and order.picking[cid]
  if not (e and e.valid) or not picking or picking.turret.valid then
    return
  end
  order.picking[cid] = nil
  if picking.died then
    local p = picking.position
    local text = "[ai-companion] backline: #%d's turret at (%.1f,%.1f) destroyed during her pick-up: lost"
    log(string.format(text, cid, p.x, p.y))
    return
  end
  local turrets, ammo = counts(e, picking.ammo_name)
  if turrets < picking.turrets + 1 or ammo < picking.ammo + picking.inside then
    log(
      string.format(
        "[ai-companion] [FAULT] backline: a picked-up turret gave %d turret(s), %d of %d magazines back",
        turrets - picking.turrets,
        ammo - picking.ammo,
        picking.inside
      )
    )
  end
end

function M.check(order)
  for cid in pairs(order.picking or {}) do
    local c = storage.companions and storage.companions[cid]
    checked(order, cid, c and c.entity)
  end
end

-- Her first placed turret still standing (`moving`: only one to be set again), or nil.
local function hers(order, cid, moving)
  for _, rec in ipairs(order.placed or {}) do
    if rec.placer == cid and rec.turret.valid and (rec.move or not moving) then
      return rec.turret
    end
  end
  return nil
end

function M.pickup(order, cid, e, moving)
  checked(order, cid, e)
  local turret = hers(order, cid, moving)
  if not turret then
    return nil
  end
  local reach = (e.reach_distance or 10) - 0.5
  if u.distance(e.position, turret.position) > reach then
    return { walk = u.toward(turret.position, e.position, reach - u.ARRIVE) }
  end
  local damaged = turret.health < turret.max_health and not (order.unrepaired or {})[turret.unit_number]
  local fix = damaged and repair.move(order, cid, e, turret)
  if fix then
    return fix -- (repaired before it goes back into her inventory)
  end
  order.picking = order.picking or {}
  local picking = order.picking[cid]
  if not (picking and picking.turret == turret) then
    local name = ammo_of(order, turret)
    local turrets, ammo = counts(e, name)
    local inside = name and turret.get_item_count(name) or 0
    order.picking[cid] = { turret = turret, turrets = turrets, ammo = ammo, inside = inside,
      ammo_name = name, unit = turret.unit_number, position = turret.position }
  end
  return mine(cid, e, turret)
end

function M.on_died(ev)
  local entity = ev.entity
  if not (entity and entity.valid and entity.name == tools.TURRET) then
    return
  end
  for _, order in pairs(storage.nest_clear or {}) do
    for _, picking in pairs(type(order) == "table" and order.picking or {}) do
      if picking.unit == entity.unit_number then
        picking.died = true
      end
    end
  end
end

function M.pending(order)
  for _, rec in ipairs(order.placed or {}) do
    if rec.turret.valid and order.members[rec.placer] then
      return true
    end
  end
  return false
end

function M.book(order)
  turrets_left.book(order.placed, order.units)
end

return M

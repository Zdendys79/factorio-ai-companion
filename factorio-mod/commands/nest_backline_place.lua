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
--   (`forward` false) or inside the nest (true): her walk to her reach of the spot -- a backline
--   spot's from behind it, round the arc, never across its inside (nest_backline_way; a walk that
--   does not move her told) -- (off it to the backline's home when she stands on it), the trees
--   and rocks on it felled (P7) -- every backline
--   spot's of every member before any turret is set, and none set while a seen unit is within a
--   unit's sight of a spot -- the whole backline moved, spots and home, by the judge's own tests
--   with the units seen then (set_hold, nest_backline.resite; the order breaks off only when no
--   place is left; P28, all placed and filled in one go before anything rouses the nest) --,
--   another member
--   standing on it waited for (every wait told once a cause: "backline: #N at (x,y) waits: ..."),
--   the turret placed from her inventory and filled with its magazines
--   from her main inventory and her ammo slots, as the judge counts them (turret_place.place:
--   taken first, given back when it cannot stand; only what went in taken); a spot where it
--   cannot stand given up for the next one on its arc (false and why once TRIES x the spots were
--   given up; at once when she holds no turret; a spot inside the nest dropped instead); nil once
--   she has none left;
-- - deadline(order, e): the tick the placing ends by -- WALK_SLACK x every spot not yet placed: her
--   run to it (from the gather point, spot to spot), its trees and rocks felled
--   (nest_turret_spots.fell_ticks) and a look each for its turret set and for its fill; set when
--   the backline phase begins (nest_clear) and again, never earlier, when the backline is moved;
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
--   backline judged them (nest_backline_adopt.standing): a kept one stands as a backline turret, a moving
--   one is picked up by its placer before she places her spots (place_move), its turret set again;
--   any other (`left`: nearer the nest) stands where it is, no turret of the backline (neither
--   filled nor her refuge), picked up once the nest is done;
-- - on_died(ev): a turret under a member's pick-up destroyed (on_entity_died): her check logs it
--   as lost, not as a pick-up that gave nothing back;
-- - order.placed = {{turret, spot, placer, move, left}}; order.picking[cid] = her pick-up under way.
local u = require("commands.init")
local command_args = require("commands.command_args")
local tools = require("commands.combat_tools")
local spots = require("commands.nest_turret_spots")
local turret_place = require("commands.turret_place")
local turrets_left = require("commands.nest_turret_left")
local dodge = require("commands.combat_dodge")
local repair = require("commands.nest_backline_repair")
local seen_map = require("commands.seen_map")
local backline_of = require("commands.nest_backline")
local safety = require("commands.nest_safety")
local threat = require("commands.combat_threat")
local way = require("commands.nest_backline_way")
local still_line = require("commands.combat_still_line")
local HOME_BACK = backline_of.HOME_BACK
local MOVED = 0.5 -- tiles: a smaller change of her place while she walks is no move
local STALL_TICKS = 600 -- ticks: a walk that has not moved her this long holds her (told)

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

-- Why: the arc is judged before she sees the nest's resting units, and those by their nest are
-- expected -- they end no order (what ends it is a unit coming for her, or more units than the
-- order reckoned with: nest_clear); her placing in their sight would rouse them. What: the whole
-- backline moved -- its spots and home sited anew by the judge's own tests, the units seen now
-- among them (nest_backline.resite) -- at most TRIES times: "wait" (she walks on; its search
-- carried on: the next look goes on with it), or the refusal when no place is left.
local function out_of_sight(order, e, spot, seen)
  local backline, group = order.backline, {}
  for _, m in ipairs(safety.members()) do
    group[#group + 1] = order.members[m.cid] and m or nil
  end
  backline.resited = (backline.resited or 0) + 1
  local evo = game.forces.enemy.get_evolution_factor(e.surface)
  local moved, why, carried = false, "moved " .. spots.TRIES .. " times", false
  if backline.resited <= spots.TRIES then
    moved, why, carried = backline_of.resite(group, order.parts, evo, order.gather, backline, order.placed)
  end
  if moved then
    M.adopted(order) -- (its adopted turrets judged anew: one off the new arc is set again)
    order.deadline = math.max(order.deadline, M.deadline(order, e)) -- (the moved spots' own placing)
  end
  if moved or carried then
    return "wait", string.format("%d unit(s) in sight of the spot at (%.0f,%.0f): the backline %s",
      #seen, spot.x, spot.y, moved and "moved" or "searched on")
  end
  local text = "turret: %d unit(s) in sight of the backline's spot at (%.0f,%.0f), the nearest at "
    .. "(%.0f,%.0f): nothing set -- %s"
  return string.format(text, #seen, spot.x, spot.y, seen[1].position.x, seen[1].position.y, why)
end

-- Why the backline is not set yet (P28: every turret placed and filled in one go, before anything
-- rouses the nest): a backline spot of the order -- any member's -- still holding trees or rocks,
-- or an earlier order's turret still to be picked up and set again ("wait" and what it waits for:
-- they come first), or seen units within a unit's sight of a spot (out_of_sight: the backline
-- moved, "wait" and why; no place left: its refusal); nil once its first turret may stand -- kept
-- for the order (order.setting): the rest follow at once.
local function set_hold(order, e)
  if order.setting then
    return nil
  end
  for _, rec in ipairs(order.placed or {}) do
    if rec.move and rec.turret.valid then
      local p = rec.turret.position
      return "wait", string.format("#%d's turret at (%.0f,%.0f) to be set again first", rec.placer, p.x, p.y)
    end
  end
  local backline = order.backline
  for i, spot in ipairs(backline.spots) do
    if not spot.forward and not done_at(order, i) then
      if #spots.blockers(e.surface, spot) > 0 then
        return "wait", string.format("the trees or rocks on #%d's spot at (%.0f,%.0f) first",
          spot.placer or 0, spot.x, spot.y)
      end
      local seen = seen_map.seen_units(e.surface, spot, backline.sight or 0)
      if #seen > 0 then
        return out_of_sight(order, e, spot, seen)
      end
    end
  end
  order.setting = true
  return nil
end

-- Her stand at the backline while she waits for `why` (B1: every hold of the placing named),
-- told once a cause (order.waits[cid]).
local function waits(order, cid, e, why)
  order.waits = order.waits or {}
  if order.waits[cid] ~= why then
    order.waits[cid] = why
    local p = e.position
    log(string.format("[ai-companion] backline: #%d at (%.1f,%.1f) waits: %s", cid, p.x, p.y, why))
  end
  return { stand = true }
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
    return waits(order, cid, e, string.format("a member stands on the spot at (%.0f,%.0f)", spot.x, spot.y))
  end
  if e.get_main_inventory().get_item_count(tools.TURRET) < 1 then
    return false, "turret: none left in her inventory" -- (no spot's fault: the order cannot go on)
  end
  local hold, cause = nil, nil
  if not spot.forward then
    hold, cause = set_hold(order, e)
  end
  if hold == "wait" then
    return waits(order, cid, e, cause) -- (another spot's trees or turret first: hers with the rest)
  elseif hold then
    return false, hold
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

-- Her walk to `stand` round the arc (nest_backline_way.toward: never across its inside); a walk
-- that has not moved her for STALL_TICKS is told once as her hold (waits), with the walk's own
-- state (combat_still_line.walk_of: its path, waypoint and stuck counts name what holds it).
local function walk_to(order, cid, e, stand)
  order.walking = order.walking or {}
  local last, p = order.walking[cid], e.position
  if not last or u.distance(last, p) > MOVED then
    order.walking[cid] = { x = p.x, y = p.y, since = game.tick }
  elseif game.tick - last.since >= STALL_TICKS and not last.told then
    last.told = true
    waits(order, cid, e, string.format("her walk to (%.1f,%.1f) has not moved her since tick %d: %s",
      stand.x, stand.y, last.since, still_line.walk_of(cid)))
  end
  return { walk = way.toward(order.backline, p, stand) }
end

-- The magazines a standing backline turret (not one inside the nest, not one to be moved) lacks
-- of its `each`; 0 for any other.
local function short_of(order, rec)
  local spot = rec.spot and order.backline.spots[rec.spot]
  if not rec.turret.valid or (spot and spot.forward) or rec.move or rec.left then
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
  local reach = command_args.reach(e) - 0.5
  for _, rec in ipairs(order.placed or {}) do
    local short = rec.placer == cid and short_of(order, rec) or 0
    if short > 0 and u.distance(e.position, rec.turret.position) > reach then
      return walk_to(order, cid, e, way.stand(order.backline, e, rec.turret.position, reach))
    elseif short > 0 then
      turret_place.fill(sources, rec.turret, ammo, short)
      return { stand = true }
    end
  end
  return nil
end

function M.deadline(order, e)
  local run, from, look = 0, order.gather, threat.LOOK_TICKS
  for i, spot in ipairs(order.backline.spots) do
    if not done_at(order, i) then
      local walk = u.distance(from, spot) / threat.run_speed(e)
      run, from = run + walk + spots.fell_ticks(e, spot, look) + 2 * look, spot
    end
  end
  return game.tick + math.ceil(threat.WALK_SLACK * run)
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
  local kept = order.backline and order.backline.kept or {}
  for _, rec in ipairs(order.placed or {}) do
    local unit = rec.turret.valid and rec.turret.unit_number -- (one picked up: gone)
    rec.move = unit and moving[unit] or nil
    rec.left = unit and rec.spot == nil and not (moving[unit] or kept[unit]) or nil
  end
end

-- Her spots of that kind not yet placed, by index: those still holding trees or rocks first (all
-- felled before any is set: set_hold), then the rest in order.
local function due_spots(order, cid, e, forward)
  local felling, rest = {}, {}
  for i, spot in ipairs(order.backline and order.backline.spots or {}) do
    if spot.placer == cid and (spot.forward or false) == forward and not done_at(order, i) then
      local list = #spots.blockers(e.surface, spot) > 0 and felling or rest
      list[#list + 1] = i
    end
  end
  for _, i in ipairs(rest) do
    felling[#felling + 1] = i
  end
  return felling
end

-- Her move at the next spot of hers of that kind not yet placed (place_move), nil with none.
local function spot_move(order, cid, e, forward)
  local reach = command_args.reach(e) - 0.5
  for _, i in ipairs(due_spots(order, cid, e, forward)) do
    local spot = order.backline.spots[i]
    if u.distance(e.position, spot) > reach and forward then
      return { walk = u.toward(spot, e.position, reach - u.ARRIVE) } -- (inside the nest: the fight's)
    elseif u.distance(e.position, spot) > reach then
      return walk_to(order, cid, e, way.stand(order.backline, e, spot, reach))
    end
    local move, why = at_spot(order, cid, e, i)
    if move == false and forward then
      spot.dropped = true -- (a turret inside the nest is optional: never the order's end)
      log(string.format("[ai-companion] backline: #%d's spot inside the nest dropped: %s", cid, why))
    elseif move ~= nil then
      return move, why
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
  if not rec.turret.valid or (spot and spot.forward) or rec.move or rec.left then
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
  local reach = command_args.reach(e) - 0.5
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

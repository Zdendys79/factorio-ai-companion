-- The backline's turrets repaired with repair packs (factorio-ai docs/combat.md 3.5; P28, his
-- words: the backline's turrets, and any turrets of ours she relies on, are repaired before the
-- fight, continuously in it and after it -- a damaged turret is repaired before she picks it up).
--
-- Why: a turret the units damaged in one round falls sooner in the next, and one picked up damaged
-- comes back into her inventory damaged. She repairs as a player does: the game's own repair by a
-- character holding repair packs (LuaControl.repair_state on the turret she selected), the packs'
-- durability spent by the game -- never a write of the turret's health (P5).
-- What:
-- - PACK: the item; pack_health(): the health one pack restores to a gun turret -- its
--   prototype's repair speed (health a point of durability) x its durability x the turret's
--   repair speed modifier (RepairToolPrototype; vanilla: 2 x 300 x 1 = 600), nil when the game has
--   no such repair tool;
-- - usable(group): whether the group may have packs (combat_tools.usable, a repair tool at all);
-- - packs(missing): the packs `missing` health takes;
-- - damaged(order, e): the nearest backline turret of the order (order.placed: hers or any
--   member's, not one inside the nest) below its full health that she and it stand off every
--   danger but the order's own spawners' (combat_flight.in_danger: the arc stands inside those),
--   or nil;
-- - move(order, cid, e, turret): her move repairing `turret`, nil when none is due (no turret, one
--   at its full health or given up, no pack on her: the kit asked for them): her walk to her
--   reach of it, then the game's repair (her selection and repair_state) while she holds a pack;
--   a repair under which its health stands still for STALL_LOOKS looks is a fault logged once and that turret
--   left as it is (order.unrepaired). Every pick-up of a turret asks it first: an order's
--   (nest_backline_place.pickup) and the "remove" step's of one an order or a stand left
--   (task_pool_remove: `order` its own table of the repair's two fields, repairing and unrepaired);
-- - mend(order, e): in the fight: the game's repair of the nearest damaged turret of the order in her reach,
--   beside whatever else she does (P28: repaired continuously) -- one under fire gains nothing for looks on
--   end, so none is given up here; whether one was. Her selection has one owner a look: with a repair of
--   her own move or a mining under way (a pick-up, a tree on a spot) it stays theirs;
-- - pending(order): whether a backline turret below its full health waits for a repair (a member
--   holds a pack): the backline phase ends only after it.
local u = require("commands.init")
local command_args = require("commands.command_args")
local faults = require("commands.faults")
local hand_mining = require("commands.hand_mining")
local load = require("commands.nest_backline_load")
local nearest = require("commands.nearest")
local reservations = require("commands.reservations")
local tools = require("commands.combat_tools")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")
local backline_way = require("commands.nest_backline_way")

local M = {}

M.PACK = "repair-pack"
-- looks of a fight (combat_threat.LOOK_TICKS each) a repair may restore nothing before it is given
-- up as a fault -- as ticks, since a pool step asks more often than a look comes
M.STALL_LOOKS = 4

function M.pack_health()
  local item = prototypes.item[M.PACK]
  if not (item and item.type == "repair-tool") then
    return nil
  end
  local turret = prototypes.entity[tools.TURRET]
  return item.speed * item.get_durability() * (turret and turret.repair_speed_modifier or 1)
end

function M.usable(group)
  return M.pack_health() ~= nil and tools.usable(group, M.PACK)
end

function M.packs(missing)
  local health = M.pack_health()
  if not health or missing <= 0 then
    return 0
  end
  return math.ceil(missing / health - 1e-9)
end

-- Whether `turret` stands below its full health and its repair was not given up in `order`.
local function worn(order, turret)
  return turret.valid and turret.health < turret.max_health
    and not (order.unrepaired or {})[turret.unit_number]
end

-- Whether placed record `rec` is a backline turret whose repair is due (worn).
local function needs_repair(order, rec)
  -- (one left nearer the nest too: it fires on, and she takes it back once the nest is done)
  return load.stands(order, rec, "left") and worn(order, rec.turret)
end

function M.damaged(order, e)
  local own = backline_way.own_spawners(order)
  if flight_way.in_danger(e, e.position, nil, own) then
    return nil
  end
  local due = {}
  for _, rec in ipairs(order.placed or {}) do
    due[#due + 1] = needs_repair(order, rec) and rec.turret or nil
  end
  return nearest.closest_in(due, e.position, function(turret)
    return not flight_way.in_danger(e, turret.position, nil, own)
  end)
end

-- Her repair of `turret` checked each time she is asked for her move: the turret's health
-- since then, a fault once it stood unchanged for STALL_LOOKS looks; false when given up.
local function progressing(order, cid, turret)
  order.repairing = order.repairing or {}
  local last = order.repairing[cid]
  -- (a repair a fight broke off, not asked for longer than a look: begun anew)
  local goes_on = last and last.turret == turret and game.tick - (last.asked or 0) <= threat.LOOK_TICKS
  if not goes_on then
    last = { turret = turret, health = turret.health, changed = game.tick }
    order.repairing[cid] = last
  end
  last.asked = game.tick
    -- (one under fire may lose faster than she restores: her repair works on)
  if turret.health ~= last.health then
    last.health, last.changed = turret.health, game.tick
  end
  if game.tick - last.changed < M.STALL_LOOKS * threat.LOOK_TICKS then
    return true
  end
  order.unrepaired = order.unrepaired or {}
  order.unrepaired[turret.unit_number] = true
  order.repairing[cid] = nil
  local text, p = "#%d's repair of the turret at (%.1f,%.1f) restored nothing in %d looks", turret.position
  faults.play_fault(string.format(text, cid, p.x, p.y, M.STALL_LOOKS), "backline")
  return false
end

function M.pending(order)
  for _, rec in ipairs(order.placed or {}) do
    if needs_repair(order, rec) then
      return tools.any_holds(order.members, M.PACK)
    end
  end
  return false
end

-- The game's own repair of `turret` by her body `e` begun, or gone on with.
local function repairs(e, turret)
  e.selected = turret
  e.repair_state = { repairing = true, position = turret.position }
end

-- The nearest damaged turret of the order in the reach of her body `e`, or nil.
local function worn_in_reach(order, e)
  local due, reach = {}, command_args.reach(e) - 0.5
  for _, rec in ipairs(order.placed) do
    due[#due + 1] = worn(order, rec.turret) and rec.turret or nil
  end
  return nearest.closest_in(due, e.position, function(one)
    return u.distance(e.position, one.position) <= reach
  end)
end

function M.mend(order, e)
  if not order.placed or tools.held(e, M.PACK) < 1 then
    return false
  end
  local cid = reservations.cid_of(e)
  local own = order.repairing and order.repairing[cid]
  if own and own.asked == game.tick then
    return true -- (her move's own repair, of this very look)
  end
  local turret = not hand_mining.mining(cid) and worn_in_reach(order, e) or nil
  if turret then
    repairs(e, turret)
  elseif e.repair_state and e.repair_state.repairing then
    e.repair_state = { repairing = false }
  end
  return turret ~= nil
end

function M.move(order, cid, e, turret)
  if not (turret and worn(order, turret)) or tools.held(e, M.PACK) < 1 then
    return nil
  end
  local reach = command_args.reach(e) - 0.5
  if u.distance(e.position, turret.position) > reach then
    return { walk = u.toward(turret.position, e.position, reach - u.ARRIVE) }
  end
  if not progressing(order, cid, turret) then
    return nil
  end
  repairs(e, turret)
  return { stand = true }
end

return M

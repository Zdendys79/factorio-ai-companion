-- The backline's turrets repaired with repair packs (factorio-ai docs/combat.md 3.5; P28, his
-- words: the backline's turrets, and any turrets of ours she relies on, are repaired before the
-- fight and after it -- a damaged turret is repaired before she picks it up).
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
--   a repair that restores nothing for STALL_LOOKS looks is a fault logged once and that turret
--   left as it is (order.unrepaired). Every pick-up of a turret asks it first: an order's
--   (nest_backline_place.pickup) and the "remove" step's of one an order or a stand left
--   (task_pool_remove: `order` its own table of the repair's two fields, repairing and unrepaired);
-- - pending(order): whether a backline turret below its full health waits for a repair (a member
--   holds a pack): the backline phase ends only after it.
local u = require("commands.init")
local command_args = require("commands.command_args")
local nearest = require("commands.nearest")
local tools = require("commands.combat_tools")
local threat = require("commands.combat_threat")
local flight_way = require("commands.combat_flight")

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
  local spot = rec.spot and order.backline and order.backline.spots[rec.spot]
  return not rec.move and not (spot and spot.forward) and worn(order, rec.turret)
end

-- The order's own spawners (unit -> true): its backline stands inside their danger by design.
local function own_spawners(order)
  local out = {}
  for _, rec in ipairs(order.parts or {}) do
    out[rec.unit] = rec.type ~= "turret" or nil
  end
  return out
end

function M.damaged(order, e)
  local own = own_spawners(order)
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

-- Her repair of `turret` checked each time she is asked for her move: the health it gained since
-- then, a fault once it gained none for STALL_LOOKS looks; false when given up.
local function progressing(order, cid, turret)
  order.repairing = order.repairing or {}
  local last = order.repairing[cid]
  -- (a repair a fight broke off, not asked for longer than a look: begun anew)
  local goes_on = last and last.turret == turret and game.tick - (last.asked or 0) <= threat.LOOK_TICKS
  if not goes_on then
    last = { turret = turret, health = turret.health, gained = game.tick }
    order.repairing[cid] = last
  end
  last.asked = game.tick
  if turret.health > last.health then
    last.health, last.gained = turret.health, game.tick
  end
  if game.tick - last.gained < M.STALL_LOOKS * threat.LOOK_TICKS then
    return true
  end
  order.unrepaired = order.unrepaired or {}
  order.unrepaired[turret.unit_number] = true
  order.repairing[cid] = nil
  log(
    string.format(
      "[ai-companion] [FAULT] backline: #%d's repair of the turret at (%.1f,%.1f) restored nothing"
        .. " in %d looks",
      cid,
      turret.position.x,
      turret.position.y,
      M.STALL_LOOKS
    )
  )
  return false
end

-- Whether a member of the order holds a pack.
local function packs_held(order)
  for cid in pairs(order.members) do
    local c = storage.companions and storage.companions[cid]
    if c and c.entity and c.entity.valid and tools.held(c.entity, M.PACK) > 0 then
      return true
    end
  end
  return false
end

function M.pending(order)
  for _, rec in ipairs(order.placed or {}) do
    if needs_repair(order, rec) then
      return packs_held(order)
    end
  end
  return false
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
  e.selected = turret
  e.repair_state = { repairing = true, position = turret.position }
  return { stand = true }
end

return M

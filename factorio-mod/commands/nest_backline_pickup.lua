-- The turrets of a nest clearing's backline picked up again (factorio-ai docs/combat.md 3.5; P28, his words:
-- the turrets are hers, picked up when the nest is done).
--
-- Why: they are made of the base's plates (P6), and the next nest takes them again: none is left behind, and
-- one that gives nothing back is a fault.
-- What:
-- - pickup(order, cid, e, which): her move picking up her placed turrets once no structure of
--   the nest stands (`which` "moving": only the adopted ones to be set again, in the backline phase;
--   for one out of rounds in the fight "inside": only those of hers inside the nest that hold magazines,
--   "loaded": any member's that hold some, those inside the nest first, for the line is the refuge) --
--   her way to one to be set again round the arc, false and why when none leads to it --
--   her own mining at her reach (felling.mine; one that stays up: told, her others first; one she has no
--   room for: told, its slots asked of her upkeep, first another that fits, else she waits), a damaged one
--   repaired first while she holds a pack (commands/nest_backline_repair.lua); each pick-up checked
--   -- the turret and its rounds back in her inventory, else a fault logged (its opened magazine and hers
--   become one: magazines counted, every such pick-up passed for a loss; one that came down while a fight
--   held her is told, not compared: she fired of its rounds since); nil when none is due;
-- - inside(order, cid): whether she has such a turret "inside"; loaded(order): whether any turret placed for
--   the order stands with magazines in it that nobody picks up;
-- - driven_off(order, cid): her flight while she was on her way to a turret for its magazines: after WAYS of
--   them its magazines count as out of the group's reach -- one with no round goes to and fro there for good
--   --, and so do those of every other turret of hers inside the nest: the same units stand by them;
-- - pending(order): whether a turret a member placed still stands (another's is booked at the
--   end: a pick-up task of hers); check(order): every member's last
--   pick-up checked (the order's end); book(order): the turrets still standing booked for a pick-up
--   of their own or a later order on the nest (commands/nest_turret_left.lua);
-- - on_died(ev): a turret of an open order destroyed (on_entity_died), its record marked (`died`); under a
--   member's pick-up her check logs it as lost, not as a pick-up that gave nothing back;
-- - order.picking[cid] = her pick-up under way; order.fetching[cid] = the unit number of the turret she walks
--   to for its magazines; order.driven_off = {[unit number] = the flights from the way to it}.
local u = require("commands.init")
local arms_kept = require("commands.arms_kept")
local command_args = require("commands.command_args")
local faults = require("commands.faults")
local felling = require("commands.felling")
local load = require("commands.nest_backline_load")
local nearest = require("commands.nearest")
local repair = require("commands.nest_backline_repair")
local threat = require("commands.combat_threat")
local Room = require("commands.upkeep_room")
local fell = require("commands.nest_backline_fell")
local tools = require("commands.combat_tools")
local turrets_left = require("commands.nest_turret_left")
local way = require("commands.nest_backline_way")

local M = {}

local WAYS = 2 -- ways to a turret's magazines that end in a flight before it is given up

-- The rounds in the magazines of the kind `ammo` in `inventory`, those left in an opened one counted.
local function rounds_of(inventory, ammo)
  local rounds, size = 0, prototypes.item[ammo].magazine_size
  for i = 1, #inventory do
    local stack = inventory[i]
    if stack.valid_for_read and stack.name == ammo then
      rounds = rounds + (stack.count - 1) * size + stack.ammo
    end
  end
  return rounds
end

-- How many turrets she holds, and how many rounds of the kind `ammo` (nil: none) in her main inventory and
-- her ammo slots: a picked-up magazine may go to either.
local function counts(e, ammo)
  local main, rounds = e.get_main_inventory(), 0
  if ammo then
    rounds = rounds_of(main, ammo) + rounds_of(e.get_inventory(defines.inventory.character_ammo), ammo)
  end
  return main.get_item_count(tools.TURRET), rounds
end

-- Her pick-up under way checked once its turret is gone: the turret and its rounds in her inventory -- but
-- what it and she fired since her last look at it, less than one magazine --, else a fault logged.
local function checked(order, cid, e)
  local picking = order.picking and order.picking[cid]
  if not e or not picking or picking.turret.valid then
    return
  end
  order.picking[cid] = nil
  local away = game.tick - (picking.looked or game.tick) > 2 * threat.LOOK_TICKS
  if picking.died or away then
    local p, how = picking.position, picking.died and "destroyed during her pick-up: lost"
      or "came down while she did something else: its rounds not compared"
    log(string.format("[ai-companion] backline: #%d's turret at (%.1f,%.1f) %s", cid, p.x, p.y, how))
    return
  end
  local turrets, rounds = counts(e, picking.ammo_name)
  local back = rounds - (picking.rounds or 0) -- (nil: begun before the rounds were counted)
  local lost = picking.ammo_name and picking.inside - back >= prototypes.item[picking.ammo_name].magazine_size
  if turrets < picking.turrets + 1 or lost then
    local text = "#%d's picked-up turret gave %d turret(s), %d of %d rounds back"
    faults.play_fault(string.format(text, cid, turrets - picking.turrets, back, picking.inside), "backline")
  end
end

function M.check(order)
  for cid in pairs(order.picking or {}) do
    checked(order, cid, u.body(cid))
  end
end

-- Whether another member than `cid` is picking `turret` up.
local function is_taken(order, cid, turret)
  for other, picking in pairs(order.picking or {}) do
    if other ~= cid and picking.turret == turret then
      return true
    end
  end
  return false
end

-- Whether the members' ways to `turret` for its magazines ended in flights (driven_off).
local function is_out_of_reach(order, turret)
  return ((order.driven_off or {})[turret.unit_number] or 0) >= WAYS
end

-- Whether the ways of `cid` to her turrets inside the nest, taken together, ended in flights (driven_off).
local function is_kept_out(order, cid)
  local flights = 0
  for _, rec in ipairs(order.placed or {}) do
    if rec.placer == cid and rec.turret.valid and not load.of_line(order, rec) then
      flights = flights + ((order.driven_off or {})[rec.turret.unit_number] or 0)
    end
  end
  return flights >= WAYS
end

-- Whether the turret of `rec` is one of those `which` asks of `cid` (module header).
local function is_asked(order, cid, rec, which)
  if not rec.turret.valid then
    return false
  elseif (which == "loaded" or which == "inside") and is_out_of_reach(order, rec.turret) then
    return false
  elseif which == "loaded" then
    return arms_kept.loaded(rec.turret) > 0 and not is_taken(order, cid, rec.turret)
  elseif rec.placer ~= cid then
    return false
  elseif which == "inside" then
    return not (load.of_line(order, rec) or is_kept_out(order, cid)) and arms_kept.loaded(rec.turret) > 0
  end
  return rec.move or which ~= "moving"
end

-- The first standing turret of those `which` asks of `cid`, or nil: one inside the nest before one of the
-- line, her own before another's, only where any member's will do ("loaded").
local function first_of(order, cid, which)
  local best, best_turn
  for _, rec in ipairs(order.placed or {}) do
    if is_asked(order, cid, rec, which) then
      if which ~= "loaded" then
        return rec.turret
      end
      local turn = (load.of_line(order, rec) and 2 or 0) + (rec.placer == cid and 0 or 1)
      if not best or turn < best_turn then
        best, best_turn = rec.turret, turn
      end
    end
  end
  return best
end

function M.inside(order, cid)
  return first_of(order, cid, "inside") ~= nil
end

function M.loaded(order)
  return first_of(order, nil, "loaded") ~= nil
end

-- Her pick-up of `turret` under way, else begun: the clock of her mining, and what she and it hold at this
-- look -- she and the turret fire on while she mines it.
local function picking_of(order, cid, e, turret)
  order.picking = order.picking or {}
  local before = order.picking[cid]
  local clock = before and before.turret == turret and before.clock or {}
  local _, name = arms_kept.loaded(turret)
  local turrets, rounds = counts(e, name)
  local inside = name and rounds_of(turret.get_inventory(defines.inventory.turret_ammo), name) or 0
  local picking = { turret = turret, turrets = turrets, rounds = rounds, inside = inside, ammo_name = name,
    unit = turret.unit_number, position = turret.position, clock = clock, looked = game.tick }
  order.picking[cid] = picking
  return picking
end

-- Her pick-up of `turret` given up for now: her other turrets come before it.
local function put_last(order, cid, turret)
  order.picking[cid] = nil
  for i, rec in ipairs(order.placed) do
    if rec.turret == turret then
      table.insert(order.placed, table.remove(order.placed, i))
      return
    end
  end
end

-- Why: with room for none of them each turret put behind the next leads her to and fro between them.
-- What: her pick-up of `turret`, for which she has no room, ended for now: its slots asked of her upkeep, and
-- the nearest other turret `which` asks of her that does fit comes first; none does: she stays at this one.
local function wait_for_room(order, cid, e, turret, which)
  local inventory, others = e.get_main_inventory(), {}
  order.picking[cid] = nil
  Room.request(cid, Room.slots_for(inventory, turret), fell.ROOM_TICKS, "her turret and its rounds")
  for _, rec in ipairs(order.placed) do
    if rec.turret ~= turret and is_asked(order, cid, rec, which) then
      others[#others + 1] = rec.turret
    end
  end
  local fitting = nearest.closest_in(others, e.position, function(other)
    return Room.room_for(inventory, other)
  end)
  for i, rec in ipairs(order.placed) do
    if rec.turret == fitting then
      table.insert(order.placed, 1, table.remove(order.placed, i))
      return
    end
  end
end

-- Her move taking `turret`, in her reach, back into her inventory; one that does not come down is told
-- and waits behind her others, one she has no room for as wait_for_room says.
local function take_back(order, cid, e, turret, which)
  local p, answer = turret.position, felling.mine(cid, e, picking_of(order, cid, e, turret).clock, turret)
  if answer == "mining" then
    return { still = true }
  end
  if answer == "full" then
    wait_for_room(order, cid, e, turret, which)
  else
    put_last(order, cid, turret)
  end
  local why = answer == "full" and "her inventory full" or "it does not come down"
  why = string.format("her turret at (%.0f,%.0f) is not picked up: %s", p.x, p.y, why)
  return way.waits(order, cid, e, why)
end

function M.pickup(order, cid, e, which)
  checked(order, cid, e)
  local turret = first_of(order, cid, which)
  if not turret then
    return nil
  end
  local reach = command_args.reach(e) - 0.5
  local far = u.distance(e.position, turret.position) > reach
  if far and which == "moving" then -- (before the backline stands: no way of hers wakes the nest)
    return way.go(order, cid, e, way.place_stand(order.backline, e, turret.position))
  elseif far then
    order.fetching = order.fetching or {}
    order.fetching[cid] = which and turret.unit_number or nil
    return { walk = u.toward(turret.position, e.position, reach - u.ARRIVE) }
  end
  -- (a damaged one repaired before she takes it back)
  return repair.move(order, cid, e, turret) or take_back(order, cid, e, turret, which)
end

function M.driven_off(order, cid)
  local unit = order.fetching and order.fetching[cid]
  if unit then
    order.driven_off = order.driven_off or {}
    order.driven_off[unit], order.fetching[cid] = (order.driven_off[unit] or 0) + 1, nil
  end
end

function M.on_died(ev)
  local entity = ev.entity
  if not (entity and entity.valid and entity.name == tools.TURRET) then
    return
  end
  for _, order in pairs(storage.nest_clear or {}) do
    for _, picking in pairs(order.picking or {}) do
      if picking.unit == entity.unit_number then
        picking.died = true
      end
    end
    for _, rec in ipairs(order.placed or {}) do
      if rec.turret.valid and rec.turret.unit_number == entity.unit_number then
        rec.died = true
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

-- The lure of a clearing's fight: a nest's units shot at and led to the backline's turrets (factorio-ai
-- docs/combat.md 3.5; P28) -- for commands/nest_fight.lua, which holds its rounds.
--
-- Why: she goes only for a unit she can shoot out of every worm's reach. And what she did in one round -- she
-- set out, she shot -- must not count for the next: a shot kept from a lure that was broken off sent her back
-- from the units without one, round after round. A nest breeds while its units are lured: a round that leaves
-- as many as the one before gains nothing on it.
-- What (order.lure: member -> {look = the tick of her last look at it, out, shot}):
-- - under_way(order, cid): her record while she goes on with it at every look, else nil: a look passed
--   without it -- she fled, or fought what came -- ends it, wherever she then stands;
-- - look(order, cid): her record, this look booked, a new one when none is under way; second, whether it is
--   new: she fought or fled since;
-- - has_shot(order, cid): whether she shot in the lure under way;
-- - shortest_gun(order): the range of the shortest gun its members hold loaded, and the body that holds it;
--   nil with none;
-- - lurable(order, units, worms): those of the live `units` every member can lure, nearest the backline's
--   home first: {unit, stand = the place at the shortest gun's range of it, off the keep-off of every one of
--   the standing `worms`}; nil while no gun is loaded;
-- - begins(order, found): whether her round of the lure of `found` (lurable) begins: with another member out
--   in one it is the same round; else it is a new one, only while the last left fewer of them
--   (order.lure_left: how many there were at its begin), or the lure is over for good (order.lure_over:
--   nest_stage.lured);
-- - move(order, e, nums, found): the lure of the first of `found` she has a way to from where her body `e`
--   stands: her walk to her stand off it, her shot once there; nil with none, the lure over.
local u = require("commands.init")
local arms = require("commands.combat_arms")
local backline_way = require("commands.nest_backline_way")
local flight_way = require("commands.combat_flight")
local threat = require("commands.combat_threat")

local M = {}

function M.under_way(order, cid)
  local rec = order.lure and order.lure[cid]
  return rec and game.tick - rec.look < 2 * threat.LOOK_TICKS and rec or nil
end

function M.look(order, cid)
  local rec = M.under_way(order, cid)
  local new = rec == nil
  rec = rec or {}
  rec.look = game.tick
  order.lure = order.lure or {}
  order.lure[cid] = rec
  return rec, new
end

function M.has_shot(order, cid)
  local rec = M.under_way(order, cid)
  return rec ~= nil and rec.shot == true
end

-- Her walk to `goal` in the lure off the order's own worms: straight there where the leg enters no
-- keep-off, else her next place round the one it enters; nil when that leg enters one too.
local function walk_to(order, e, goal)
  local skip = backline_way.own_spawners(order)
  local bar = flight_way.nest_on_leg(e, e.position, goal, skip)
  if not bar then
    return { walk = goal }
  end
  local round = { centre = bar, radius = threat.structure_reach(bar.name, e) + 2 * u.ARRIVE }
  local point = backline_way.toward(round, e.position, goal)
  return not flight_way.nest_on_leg(e, e.position, point, skip) and { walk = point } or nil
end

function M.begins(order, found)
  for cid in pairs(order.members) do
    local rec = M.under_way(order, cid)
    if rec and rec.out then
      return true
    end
  end
  if #found >= (order.lure_left or math.huge) then
    order.lure_over = true
  end
  order.lure_left = #found
  return not order.lure_over
end

-- The range of the loaded gun of `body`, or nil.
local function gun_range(body)
  local _, nums = arms.armed(body)
  return nums and nums.range
end

function M.shortest_gun(order)
  local least, holder
  for cid in pairs(order.members) do
    local body = u.body(cid)
    local range = body and gun_range(body)
    if range and range < (least or math.huge) then
      least, holder = range, body
    end
  end
  return least, holder
end

function M.lurable(order, units, worms)
  local home, out = order.backline.home, {}
  local range, holder = M.shortest_gun(order)
  if not range then
    return nil
  end
  for _, unit in ipairs(units) do
    local stand = u.toward(unit.position, home, range - u.ARRIVE)
    if threat.off_worms(holder, stand, worms) then
      out[#out + 1] = { unit = unit, stand = stand }
    end
  end
  table.sort(out, function(a, b)
    return u.distance(a.unit.position, home) < u.distance(b.unit.position, home)
  end)
  return out
end

function M.move(order, e, nums, found)
  for _, one in ipairs(found) do
    if u.distance(e.position, one.unit.position) <= nums.range then
      return { target = one.unit }
    end
    local move = walk_to(order, e, one.stand)
    if move then
      return move
    end
  end
  order.lure_over = true -- (no way to any of them)
  return nil
end

return M

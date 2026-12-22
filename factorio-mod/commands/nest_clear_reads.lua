-- What a companion's combat loop reads of her open nest clearing (factorio-ai docs/combat.md 3.5;
-- the reads named in commands/nest_clear.lua's header, which re-exports them).
--
-- Why: the loop asks the order, each look, what of the nest is her fight, where her backline's
-- home is and whether a fight there is the one the judge expected; the order itself
-- (commands/nest_clear.lua) keeps its phases and bounds.
-- What: fighting(cid, stepping), fought_worm(cid, stepping) -- the one worm her technique's own
-- step fights while that step moved her at her last look ({[unit] = true}; standing, or a
-- neighbour's spit on her, is a threat: combat_worm_hit),
-- unroused(cid, e, group), backed(cid), lined(cid), luring(cid),
-- round(cid, e, reach), expects(cid, e, group, kit) -- each nil or false with no current order.
local u = require("commands.init")
local nest_book = require("commands.nest_book")
local numbers = require("commands.combat_numbers")
local threat = require("commands.combat_threat")
local safety = require("commands.nest_safety")
local place = require("commands.nest_backline_place")
local fight = require("commands.nest_fight")

local M = {}

-- The open order of companion `cid` in the shape this version writes, or nil.
local function order_of(cid)
  local order = storage.nest_clear and storage.nest_clear[cid]
  if type(order) == "table" and type(order.members) == "table" and order.phase ~= nil then
    return order
  end
  return nil
end

-- Whether the technique step `step` ({unit, x, y, off}) stands in worm `rec`'s range: its target,
-- or a worm whose range covers the stand `off` tiles from it.
local function stepped_in(step, rec)
  return rec.unit == step.unit or u.distance(rec, step) <= numbers.reach(rec.name) + step.off
end

function M.fought_worm(cid, stepping)
  local order = stepping and order_of(cid)
  local step = order and order.phase == "fight" and order.technique_step and order.technique_step[cid]
  local moving = step and step.moving and game.tick - step.moving <= threat.LOOK_TICKS
  return moving and { [step.unit] = true } or nil
end

function M.fighting(cid, stepping)
  local order = order_of(cid)
  if not (order and (order.phase == "fight" or order.phase == "backline")) then
    return nil
  end
  local step = stepping and order.technique_step and order.technique_step[cid]
  local out = {}
  for _, rec in ipairs(order.parts) do
    if rec.type ~= "turret" or (step and stepped_in(step, rec)) then
      out[rec.unit] = true
    end
  end
  return out
end

-- The defenders the judge counts at the order's spawners still standing (nest_safety.defenders).
local function defenders(order)
  local parts = {}
  for unit in pairs(order.units) do
    local part = nest_book.entity_of(unit)
    if part and part.valid then
      parts[#parts + 1] = { type = part.type, name = part.name }
    end
  end
  return safety.defenders(parts)
end

-- Whether the order's members within reach of the fight (her watch of `group`'s centre plus its
-- spread), as they stand now, outlast `group` while their guns kill it (nest_safety.swarm_damage
-- against their HP above the reserve: every unit in touch).
local function withstood(order, group)
  local members, rate = {}, 0
  local reach = threat.WATCH + (group.spread or 0)
  for _, m in ipairs(safety.members()) do
    local near = not group.x or u.distance(m.e.position, group) <= reach
    if order.members[m.cid] and m.nums and near then
      members[#members + 1] = m
      rate = rate + m.nums.rate
    end
  end
  local seconds = rate > 0 and group.rounds / rate or math.huge
  return safety.swarm_damage(group.dps or 0, seconds, #group.units) < safety.above_reserve(members, true)
end

function M.unroused(cid, e, group)
  local order = order_of(cid)
  return order ~= nil and order.phase ~= "fight" and fight.at_home(order, e, group)
end

function M.backed(cid)
  local order = order_of(cid)
  return order ~= nil and place.armed(order) and order.backline.home or nil
end

-- Whether her order has a backline (planned, placed or armed): its turrets are kept for it.
function M.lined(cid)
  local order = order_of(cid)
  return order ~= nil and order.backline ~= nil
end

function M.luring(cid)
  local order = order_of(cid)
  return order ~= nil and order.phase == "fight" and fight.stage(order) == "units"
end

function M.round(cid, e, reach)
  local order = order_of(cid)
  if not (order and order.phase == "fight") then
    return nil
  end
  local move = place.round(order, cid, e, reach)
  return move and move.step
end

function M.expects(cid, e, group, kit)
  local order = order_of(cid)
  return order ~= nil
    and order.phase == "fight"
    and not (order.backline and not place.at_backline(order, e))
    and kit ~= nil
    and not group.immune
    and group.rounds <= kit.rounds
    and e.health >= threat.RESERVE_SHARE * e.max_health
    and #group.units <= (order.camp and order.camp.units or defenders(order))
    and withstood(order, group)
end

return M

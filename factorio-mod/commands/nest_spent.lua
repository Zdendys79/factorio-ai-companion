-- When a nest given up as spent is offered again (factorio-ai docs/combat.md 3.5; P28: a fight that was lost
-- is not fought again the same way; the ring never stops for good).
--
-- Why: a nest lost to twice what the reckoning takes (nest_strength.lesson) would be lost the same way again
-- however long she waits, and each such attack costs both companions their turn. What changes it is fewer
-- enemies or better arms, never the time; until then the ring clears what it can win.
-- What:
-- - arms(group): what the members (each with `e`, `kit`, `nums`: combat_arms.armed) fight with, as numbers
--   a change of the arms moves: how many they are, their guns' damage a second, their armour, a gun turret's
--   damage a second and a grenade's damage (0: neither made nor held);
-- - loss(units, fought): the record of the spent nest of the structures `units`: the arms it was fought with
--   (`fought`: arms' answer) and how many of the structures stand;
-- - better(before, group): whether any of the arms of `group` is better than among those `before` (arms'
--   answer; one lost and had again is none);
-- - changed(record, group): whether fewer of its structures stand now, or an arm is better than in the lost
--   fight;
-- - hold(record): whether the nest stays set aside now (record.asked: the tick it was last refused so): not
--   once it is asked for again with nothing else on offer since -- no order ended, and no other target's
--   fight asks the companions for items --: it is judged with the strength it proved then.
local Asks = require("commands.arms_asks")
local combat_arms = require("commands.combat_arms")
local nest_book = require("commands.nest_book")
local tools = require("commands.combat_tools")

local M = {}

local function damage_of(round)
  local total = 0
  for _, amount in pairs(round) do
    total = total + amount
  end
  return total
end

function M.arms(group)
  local out = { members = #group, fire = 0, armour = 0, turret = 0, grenade = 0 }
  if #group == 0 then
    return out
  end
  for _, m in ipairs(group) do
    out.fire = out.fire + m.nums.rate * damage_of(m.nums.round)
    out.armour = out.armour + combat_arms.armour_strength(m.kit.armor)
  end
  local force = group[1].e.force
  local turret = tools.usable(group, tools.TURRET) and tools.turret(force, group[1].kit.ammo)
  local grenade = tools.usable(group, tools.GRENADE) and tools.grenade(force)
  out.turret = turret and turret.rate * damage_of(turret.round) or 0
  out.grenade = grenade and damage_of(grenade.damage) or 0
  return out
end

-- How many of the structures `units` ({[unit number] = true}) stand.
local function standing(units)
  local count = 0
  for unit in pairs(units) do
    local part = nest_book.entity_of(unit)
    count = count + (part and part.valid and 1 or 0)
  end
  return count
end

function M.loss(units, fought)
  return { arms = fought, units = units, standing = standing(units) }
end

function M.better(before, group)
  for kind, now in pairs(M.arms(group)) do
    if now > (before[kind] or 0) then
      return true
    end
  end
  return false
end

function M.changed(record, group)
  return standing(record.units) < record.standing or M.better(record.arms, group)
end

-- Whether the fight of another target than the nest of `units` asks the companions for items (arms_asks
-- visits every booked target; none is dropped here).
local function others_ask(units)
  local other = false
  Asks.keep(function(target)
    local same = false
    for unit in pairs(target.units or {}) do
      same = same or units[unit] ~= nil
    end
    other = other or not same
    return true
  end)
  return other
end

function M.hold(record)
  local asked, ended = record.asked, storage.nest_cleared
  local none_else = asked and asked < game.tick and not (ended and ended.tick > asked)
  if none_else and not others_ask(record.units) then
    return false
  end
  record.asked = game.tick
  return true
end

return M

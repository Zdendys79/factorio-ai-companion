-- What stands on a backline's spot cleared by the member who places it (factorio-ai docs/combat.md
-- 3.5; P7: what stands in a build's way is felled; commands/nest_backline_place.lua: when and where).
--
-- Why: the clearing a build runs (clearing.step) sets her walk itself and makes room at a chest,
-- while here her walk is the combat errand's; and a tree comes down only from the clearing's own
-- reach, much nearer than the reach she places from.
-- What:
-- - stand(backline, e, spot, obstacle): where she walks to first: behind the obstacle, off the
--   units' sight (nest_backline_way.stand), at a spot inside the nest straight at it; nil once she is
--   within STEP_FROM of it;
-- - move(order, cid, e, obstacle): her next move there: her steps straight at it, the last tiles the
--   walker does not take her ({step}), then the one mining act (felling.mine) or a lying item
--   picked up ({still}: she stands while she mines) -- or nil and why it does not come away: not
--   reached within STEP_TICKS, not down in the act's time (both without a break: a fight, a lure or a
--   heal between two looks starts them afresh), her inventory full (a slot is asked of her upkeep,
--   for the order after this one);
-- - order.felling[cid] = {steps, mining}: the clocks (felling.ran) of her work on an obstacle.
local u = require("commands.init")
local clearable = require("commands.clearable")
local felling = require("commands.felling")
local ground_pick = require("commands.ground_pick")
local inv_watch = require("commands.inventory_watch")
local Room = require("commands.upkeep_room")
local way = require("commands.nest_backline_way")

local M = {}

-- tiles: the walker leaves her no farther off than this (its arrival, u.ARRIVE, off a stand moved to
-- a free place at most as far again)
local STEP_FROM = felling.REACH + u.ARRIVE
local STEP_TICKS = 200 -- the longest those last steps last: another tree or a rock holds her then
local ROOM_TICKS = 3600 -- the longest the slot asked of her upkeep is waited for
local WHY = { far = "not reached", full = "her inventory is full", spent = "it does not come down" }

function M.stand(backline, e, spot, obstacle)
  local at = felling.reach_point(obstacle, e.position)
  if u.distance(e.position, at) <= STEP_FROM then
    return nil
  end
  if spot.forward then
    return u.toward(at, e.position, felling.REACH - u.ARRIVE)
  end
  return way.stand(backline, e, at, felling.REACH)
end

-- What lies near her picked up, the gain reported; false when nothing of it fits in her inventory.
local function pick_up(e)
  if ground_pick.pick_near(e) == 0 then
    return false
  end
  inv_watch.gained(e)
  return true
end

function M.move(order, cid, e, obstacle)
  order.felling = order.felling or {}
  local work = order.felling[cid] or { steps = {}, mining = {} }
  order.felling[cid] = work
  local at = felling.reach_point(obstacle, e.position)
  local lies = obstacle.type == clearable.LYING
  local answer
  if u.distance(e.position, at) > (lies and ground_pick.PICK_R or felling.REACH) then
    if felling.ran(work.steps, obstacle) < STEP_TICKS then
      return { step = u.get_direction(e.position, at) }
    end
    answer = "far"
  elseif lies then
    answer = pick_up(e) and "mining" or "full"
  else
    answer = felling.mine(cid, e, work.mining, obstacle, at)
  end
  if answer == "mining" then
    return { still = true }
  end
  order.felling[cid] = nil
  if answer == "full" then
    Room.request(cid, 1, ROOM_TICKS, "a tree or an item on a backline's spot")
  end
  return nil, string.format("%s: %s", obstacle.name, WHY[answer])
end

return M

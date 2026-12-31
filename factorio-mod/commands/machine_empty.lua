-- Taking items out of a machine or a chest, or off a belt, into the companion's inventory.
--
-- Why: a take of the task pool (its "take" and "take_out" steps), a fetch of a build's material
-- (task_pool_fetch.lua) and /fac_building_empty are one hand-over: from the entity that was meant,
-- never more than she has room for.
-- What:
-- - move(c, inv, source, item, count): the hand-over itself;
-- - share(source, item, task_id): how much of it a store still gives on her arrival;
-- - empty(c, pos, item, count, from): the take from the machine or chest at a position;
-- - from_lane(c, lane, item, count): off one lane of a belt, whatever stands on it (a belt cleared of
--   a wrong item); from_belt(c, last, item, count): off a belt's full end `last`, what stands farthest
--   back within her reach first (belt_stock: what is hers there).
local belt_stock = require("commands.belt_stock")
local command_args = require("commands.command_args")
local Sources = require("commands.item_sources")
local give_back = require("commands.give_back")
local nearest = require("commands.nearest")
local step_cause = require("commands.step_cause")

local M = {}

-- Where a machine or a chest holds what she may take out: a chest's own inventory, a crafter's
-- output (a furnace's too) and the fuel (the surplus of a self-fuelling burner: the caller asks
-- less than the whole, so it keeps a running buffer).
local TAKEN_FROM = {
  defines.inventory.chest,
  defines.inventory.crafter_output,
  defines.inventory.fuel,
}

-- The early coal wait's trace: who takes what.
local function log_coal(got, inv, source)
  log(
    string.format(
      "[ai-companion] [COALTAKE] %d coal from %s at (%.1f,%.1f) (%d left)",
      got,
      source.name,
      source.position.x,
      source.position.y,
      inv.get_item_count("coal")
    )
  )
end

-- Up to `count` of `item` out of the inventory `inv` of the entity `source` into hers; what she
-- has no room for stays there.
-- @return number how many she got, string|nil why none, table|nil its cause (step_cause.lua)
function M.move(c, inv, source, item, count)
  local wanted = math.min(count, c.entity.get_main_inventory().get_insertable_count(item))
  if wanted <= 0 then
    return 0, "no room in her inventory for " .. item, step_cause.no_room(item)
  end
  local removed = inv.remove { name = item, count = wanted }
  if removed <= 0 then
    return 0, "the " .. source.name .. " gave no " .. item
  end
  local got = give_back.give(c.entity, { name = item, count = removed }, c.entity.position, "machine_empty")
  if item == "coal" then
    log_coal(got, inv, source)
  end
  return got
end

-- How many of `item` a take from the store `source` may still take on her arrival
-- (item_sources.share_there; `task_id`: the take's own task): an inserter set up while she walked
-- there is not robbed.
-- @return number|nil the share (> 0), string|nil why none
function M.share(source, item, task_id)
  local share = Sources.share_there(source, item, task_id)
  if share > 0 then
    return share
  end
  return nil,
    "the " .. source.name .. " is no store of " .. item
      .. " now (an inserter picks from it, or only its keep is left)"
end

-- Up to `count` of `item` out of `target` (nil: none there), from all it holds of it.
local function take_all(c, target, item, count)
  local got = 0
  for _, kind in ipairs(target and TAKEN_FROM or {}) do
    local inv = target.get_inventory(kind)
    local held = inv and inv.get_item_count(item) or 0
    if held > 0 and got < count then
      got = got + M.move(c, inv, target, item, math.min(count - got, held))
    end
  end
  return got
end

-- Up to `count` of `item` out of the machine or chest at `pos` (nearest.hand_target). The caller
-- has checked her reach. Nothing to take is no failure: the caller reads `extracted`.
-- @param from table|nil what a step knows of its source: {entity = the name it must have, store =
--   true: it must still be a store of the item (M.share), task = the step's task id}
-- @return table {extracted = n, item = item} or {error = reason, cause = why (step_cause)|nil}
function M.empty(c, pos, item, count, from)
  from = from or {}
  local target = nearest.hand_target(c, pos, from.entity)
  if from.entity and not target then
    return { error = "take_out: no " .. from.entity .. " at the target", cause = step_cause.gone() }
  end
  if target and from.store then
    local share, why = M.share(target, item, from.task)
    if not share then
      return { error = "take_out: " .. why, cause = step_cause.short(item, count) }
    end
    count = math.min(count, share)
  end
  return { extracted = take_all(c, target, item, count), item = item }
end

-- (what she has no room for stays on the belt: her inventory may have filled on the walk to it)
-- @return number how many came off
function M.from_lane(c, lane, item, count)
  local wanted = math.min(count, c.entity.get_main_inventory().get_insertable_count(item))
  if wanted <= 0 then
    return 0
  end
  local lifted = lane.remove_item { name = item, count = wanted }
  if lifted > 0 then
    -- (never onto a belt: a spill there is the contamination a clearing takes off)
    give_back.give(c.entity, { name = item, count = lifted }, c.entity.position, "take_belt", true)
  end
  return lifted
end

-- Why from the back of what stands: a belt's end is hers only while its lanes are full from the last tile
-- on (belt_stock), so one lift there closed all that stood behind it to the companion who comes next for
-- her part of it (item_sources: the claims).
-- @return number how many she got
function M.from_belt(c, last, item, count)
  local got = 0
  local lanes = belt_stock.standing_lanes(last, c.entity.position, command_args.reach(c.entity))
  for i = #lanes, 1, -1 do
    local lane = lanes[i]
    if got < count and lane.get_item_count(item) > 0 then
      got = got + M.from_lane(c, lane, item, count - got)
    end
  end
  if got > 0 then
    local text = "[ai-companion] %d %s taken off the full belt end at (%.1f,%.1f)"
    log(text:format(got, item, last.position.x, last.position.y))
  end
  return got
end

return M

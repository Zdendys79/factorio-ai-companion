-- Loading a machine or a chest from the companion's inventory.
--
-- Why: whatever gives a machine, a chest or a burner something of hers -- a task's step, a command, the
-- clearing's put-away -- is one hand-over: into the entity that was meant, and what it took is what she
-- lost.
-- What:
-- - put(c, target, item, count): the hand-over itself;
-- - put_fuel(c, burner, item, count): the same into a burner's fuel slots;
-- - full_of(burner, item): whether a burner burns the item and takes no more of it;
-- - fill(c, pos, item, count, name): the load into the machine or chest at a position.
local u = require("commands.init")
local faults = require("commands.faults")
local nearest = require("commands.nearest")
local step_cause = require("commands.step_cause")

local M = {}

-- `taken` of `item` went into a target: out of her inventory with them; what she turns out not to have
-- goes back out of it (`take_out`: the target's own removal).
-- @return number how many she gave
local function settle(c, item, taken, take_out)
  if taken <= 0 then
    return 0
  end
  local removed = c.entity.get_main_inventory().remove { name = item, count = taken }
  if removed < taken then
    take_out { name = item, count = taken - removed }
    u.log_error(
      string.format("%d %s put in, only %d taken from her inventory", taken, item, removed),
      "machine_fill"
    )
  end
  return removed
end

-- Up to `count` of `item` from her inventory into `target`.
-- @return number|nil how many went in (nil: the target takes nothing by hand -- a pole, a tree --,
--   which must not stop the task pool's tick), number how many the target was ready to take,
--   string|nil the engine's words where it took nothing by hand
function M.put(c, target, item, count)
  local wanted = { name = item, count = count }
  local ok, taken = faults.try("machine_fill", target.name .. ".insert " .. item, target.insert, wanted)
  if not ok then
    return nil, 0, taken
  end
  return settle(c, item, taken, target.remove_item), taken
end

-- Up to `count` of `item` from her inventory into the fuel slots of `burner`: how many went in (0 for a
-- machine without any).
function M.put_fuel(c, burner, item, count)
  local slots = burner.get_fuel_inventory()
  if not slots then
    return 0
  end
  return settle(c, item, slots.insert { name = item, count = count }, slots.remove)
end

-- Whether `burner`'s fuel inventory holds `item` and has no room for one more: fuelled with it to full,
-- so a load of it finds its work done.
function M.full_of(burner, item)
  local slots = burner.get_fuel_inventory()
  if not slots then
    return false
  end
  return slots.get_item_count(item) > 0 and not slots.can_insert({ name = item, count = 1 })
end

-- What the load of `item` that `target` took nothing of came to: done where its fuel slots are full of
-- it; else refused, with its cause where they hold other fuel (step_cause.fuelled).
local function took_none(target, item, taken)
  if M.full_of(target, item) then
    return { inserted = 0, item = item, into = target.name, full = true }
  end
  local slots = prototypes.item[item].fuel_value > 0 and target.get_fuel_inventory()
  local text = "Could not insert (%s was ready for %d %s, 0 went in)"
  return {
    error = string.format(text, target.name, taken, item),
    cause = slots and not slots.is_empty() and step_cause.fuelled() or nil,
  }
end

-- Up to `count` of `item` from her inventory into the machine or chest at `pos`
-- (nearest.hand_target; `name`: the name it must have, nil: any). The caller has checked her reach.
-- @return table {inserted = n, item = item, into = name, full = true|nil: a burner that holds all it
--   takes of it already} or {error = reason, cause = step_cause|nil}
function M.fill(c, pos, item, count, name)
  local have = c.entity.get_main_inventory().get_item_count(item)
  if have == 0 then
    return { error = "No " .. item }
  end
  local target = nearest.hand_target(c, pos, name)
  if name and not target then
    return { error = "fill: no " .. name .. " at the target" }
  end
  if not target then
    return { error = string.format("Could not insert (no machine or chest at (%.1f,%.1f))", pos.x, pos.y) }
  end
  local put, taken, why = M.put(c, target, item, math.min(count, have))
  if not put then
    return { error = "Could not insert (" .. target.name .. " takes no " .. item .. ": " .. why .. ")" }
  end
  if put <= 0 then
    return took_none(target, item, taken)
  end
  return { inserted = put, item = item, into = target.name }
end

return M

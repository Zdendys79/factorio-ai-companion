-- Loading a machine or a chest from the companion's inventory.
--
-- Why: the task pool's "insert" and "fill" steps (the mod walks to it) and /fac_building_fill are
-- one hand-over: into the entity that was meant, and what it took is what she lost.
-- What:
-- - put(c, target, item, count): the hand-over itself;
-- - fill(c, pos, item, count, name): the load into the machine or chest at a position.
local u = require("commands.init")
local nearest = require("commands.nearest")

local M = {}

-- Up to `count` of `item` from her inventory into `target`; what she turns out not to have goes back
-- out of it.
-- @return number|nil how many went in (nil: the target takes nothing by hand -- a pole, a tree --,
--   which must not stop the task pool's tick), number how many the target was ready to take
function M.put(c, target, item, count)
  local ok, taken = pcall(target.insert, { name = item, count = count })
  if not ok then
    u.log_error(target.name .. ".insert failed: " .. tostring(taken), "machine_fill")
    return nil, 0
  end
  if taken <= 0 then
    return 0, 0
  end
  local removed = c.entity.get_main_inventory().remove { name = item, count = taken }
  if removed < taken then
    target.remove_item { name = item, count = taken - removed }
    u.log_error(
      string.format("%d %s put in, only %d taken from her inventory", taken, item, removed),
      "machine_fill"
    )
  end
  return removed, taken
end

-- Up to `count` of `item` from her inventory into the machine or chest at `pos`
-- (nearest.hand_target; `name`: the name it must have, nil: any). The caller has checked her reach.
-- @return table {inserted = n, item = item, into = name} or {error = reason}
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
    return { error = "Could not insert" }
  end
  local put = M.put(c, target, item, math.min(count, have))
  if not put then
    return { error = "Could not insert (" .. target.name .. " takes no " .. item .. ")" }
  end
  if put <= 0 then
    return { error = "Could not insert" }
  end
  return { inserted = put, item = item, into = target.name }
end

return M

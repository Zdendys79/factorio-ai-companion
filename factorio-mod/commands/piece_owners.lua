-- Who owns a standing piece of ours (factorio-ai B6; commands/queues_build_place.lua's adoption).
--
-- Why: a build may take a piece of ours already standing on its exact spot as placed (adopt) --
-- but never one another live record owns: two owners, and the other's pick-up removes it from
-- under this build. What: owner(entity, own_task) -- the first live task (status "active") other
-- than `own_task` that put the piece down (its t.placed: its pick-up after a failure takes it) or
-- whose step not run yet removes it (a "remove" step at its spot: a pick-up queued), as
-- "task <id>"; nil when none.
local task_book = require("commands.task_book")

local M = {}

local SPOT = 0.01 -- (a record's spot and the entity's position agree within it)

local function at(rec, entity)
  local x, y = tonumber(rec.x), tonumber(rec.y)
  return x ~= nil
    and y ~= nil
    and rec.entity == entity.name
    and math.abs(x - entity.position.x) <= SPOT
    and math.abs(y - entity.position.y) <= SPOT
end

-- Whether task `t` holds `entity`: it put it down, or a step of it not run yet removes it.
local function holds(t, entity)
  for _, rec in ipairs(t.placed or {}) do
    if at(rec, entity) then
      return true
    end
  end
  for i = t.cursor or 1, #(t.steps or {}) do
    local step = t.steps[i]
    if step.type == "remove" and at(step, entity) then
      return true
    end
  end
  return false
end

function M.owner(entity, own_task)
  for id, t in task_book.open_of() do
    if id ~= own_task and holds(t, entity) then
      return "task " .. tostring(id)
    end
  end
  return nil
end

return M

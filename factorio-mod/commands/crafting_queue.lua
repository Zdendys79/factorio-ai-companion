-- Her character's own crafting queue, read.
--
-- Why: whoever begins a craft, waits for one or leaves one running asks the same queue; one reading of it.
-- What: queued_of(c, recipe) -- the crafts of `recipe` still in the queue of companion `c`; ticks(c) -- the
-- time all of it still takes.
local M = {}

-- How many of `recipe` her crafting queue still holds (the intermediates the game queued for
-- it are other recipes, prerequisites).
function M.queued_of(c, recipe)
  local n = 0
  for _, item in pairs(c.entity.crafting_queue or {}) do
    if item.recipe == recipe and not item.prerequisite then
      n = n + item.count
    end
  end
  return n
end

-- The ticks her crafting queue still takes, the intermediates the game queued included.
function M.ticks(c)
  local seconds = 0
  for _, item in pairs(c.entity.crafting_queue or {}) do
    seconds = seconds + item.count * (prototypes.recipe[item.recipe].energy or 0.5)
  end
  return math.ceil(seconds * 60)
end

return M

-- Her character's own crafting queue, read.
--
-- Why: whoever begins a craft, waits for one or leaves one running asks the same queue; one reading of it.
-- What: queued_of(c, recipe) -- the crafts of `recipe` still in the queue of companion `c`; next_of(c)
-- -- the recipe it makes next; ticks(c) -- the time all of it still takes; ticks_for_builds(c) -- the same
-- without the science packs, which give way to a build's crafts.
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

-- The recipe her queue makes next, whose intermediates it may be making now; nil: nothing.
function M.next_of(c)
  for _, item in ipairs(c.entity.crafting_queue or {}) do
    if not item.prerequisite then
      return item.recipe
    end
  end
  return nil
end

-- Whether `recipe` makes a science pack (the item has the recipe's name).
local function makes_pack(recipe)
  local made = prototypes.item[recipe]
  return made ~= nil and made.subgroup.name == "science-pack"
end

-- The ticks the crafts of her queue still take, the intermediates the game queued included; `no_packs`:
-- without the science packs and the intermediates queued for them (they lie before what they are made for).
local function ticks_of(c, no_packs)
  local seconds, before = 0, 0
  for _, item in ipairs(c.entity.crafting_queue or {}) do
    before = before + item.count * (prototypes.recipe[item.recipe].energy or 0.5)
    if not item.prerequisite then
      seconds = seconds + (no_packs and makes_pack(item.recipe) and 0 or before)
      before = 0
    end
  end
  return math.ceil((seconds + before) * 60)
end

function M.ticks(c)
  return ticks_of(c, false)
end

function M.ticks_for_builds(c)
  return ticks_of(c, true)
end

return M

-- The raw items of the parts a build gathers one after another, got at once before the first is crafted.
--
-- Why: each part is an ensure_item step of its own, and each asked for its own plates, stone and wood: a unit
-- of four drills and four furnaces walked to the same store and the same ore once for every part of it, and a
-- part that waited for plates left the stone of the next one undug.
-- What: the plain gathers of a build that follow each other (goes_on) are reckoned down their hand recipes to
-- what no recipe of hers makes (task_pool_claims.of_free, the one expansion of a need), less what she holds
-- of it all and what the places hold of the made parts; push(c, t) puts what lacks on top of the step's
-- stack as needs of their own (`ahead`). Such a need is a trip, never a wait nor a failure: where nothing of
-- it can be had now give_up takes it off, and the part's own need judges as ever. What she got stays the
-- task's between these steps (goes_on: task_pool_ensure_gathered.hand_over).
local Claims = require("commands.task_pool_claims")
local Fetch = require("commands.task_pool_fetch")
local Held = require("commands.task_pool_ensure_held")
local Waits = require("commands.task_pool_ensure_waits")
local priority = require("commands.priority")

local M = {}

-- a gather with any other field (an option of its step: stock, arms, to_labs, ...) goes by its own rule
local PLAIN_FIELDS = { type = true, item = true, count = true, optional = true }

-- Whether `step` is a plain gather.
local function is_plain(step)
  if not (step and step.type == "ensure_item") or type(step.count) ~= "number" then
    return false
  end
  for field in pairs(step) do
    if not PLAIN_FIELDS[field] then
      return false
    end
  end
  return true
end

-- Whether the step at the cursor of `t` is a plain gather of a build.
local function gathers(t)
  return (t.kind or priority.DEFAULT_KIND) == priority.DEFAULT_KIND and is_plain(t.steps[t.cursor])
end

-- Whether another plain gather follows the one at the cursor of the build `t`.
function M.goes_on(t)
  return gathers(t) and is_plain(t.steps[t.cursor + 1])
end

-- What the plain gathers of `t` from its cursor on ask her to hold, [{item = count}] in their order: of an
-- item asked for twice the most (each asks for the whole count).
local function wanted(t)
  local wants, of_item = {}, {}
  for i = t.cursor, #t.steps do
    local step = t.steps[i]
    if not is_plain(step) then
      break
    end
    local want = of_item[step.item]
    if not want then
      want = {}
      of_item[step.item], wants[#wants + 1] = want, want
    end
    want[step.item] = math.max(want[step.item] or 0, step.count)
  end
  return wants
end

-- The raw items the plain gathers of `t` from its cursor on lack pushed on its step's stack (module header).
function M.push(c, t)
  if not gathers(t) then
    return
  end
  local held = Held.counter(c, c.entity.get_main_inventory(), t, t.ctx.ensure_stack[1])
  local function had(item)
    local places = Claims.hand_recipe(item) and Fetch.held_in_places(c, item) or 0
    return math.max(0, held(item)) + places
  end
  local _, lacks = Claims.of_free(wanted(t), had)
  for item, lack in pairs(lacks) do
    local count = math.max(0, held(item)) + lack
    t.ctx.ensure_stack[#t.ctx.ensure_stack + 1] = { item = item, count = count, ahead = true }
  end
end

-- The need on top of the stack of `t`, one of push's, taken off: nothing of it can be had now. What its
-- tries counted is no part of the later need of the item (task_pool_ensure_item: its gathers, its trees, its
-- waits).
function M.give_up(t)
  local need = table.remove(t.ctx.ensure_stack)
  Waits.forget(t.ctx, need.item)
  if t.ctx.gather_attempts then
    t.ctx.gather_attempts[need.item] = nil
  end
  if need.item == "wood" then
    t.ctx.wood_chop_max, t.ctx.wood_chop_count = nil, nil
  end
end

return M

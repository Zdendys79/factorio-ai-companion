-- The crafts of the parts a build gathers one after another, queued at once.
--
-- Why: each part is an ensure_item step of its own, and each part's craft began only once she was back at the
-- task from the work she did during the craft before it: her hands rested while she walked, and a gun
-- turret with its magazines, 1,400 ticks of crafting, took her 4,000 (factorio-ai P2, P28).
-- What: start(c, cid, task_id, t) queues, in the order of the build's gathers (task_pool_ensure_ahead.run),
-- the crafts of what they lack and she holds free all of the raw items of -- the game crafts the
-- intermediates first --, until her queue has QUEUE_TICKS of work, and leaves them to it
-- (task_pool_left_craft). It ends at the first item it does not craft: one whose raw items are not all in her
-- hands, that a place holds, that her hands craft no more freely (hand_craft_policy, P3), or an
-- intermediate of which another task's pieces lie in her inventory (the game would use them up); the step's
-- own way gets that one. Never behind the crafts of others: those are waited for as ever (Waits.craft_wait).
local Ahead = require("commands.task_pool_ensure_ahead")
local Claims = require("commands.task_pool_claims")
local Fetch = require("commands.task_pool_fetch")
local Gathered = require("commands.task_pool_ensure_gathered")
local Held = require("commands.task_pool_ensure_held")
local LeftCraft = require("commands.task_pool_left_craft")
local Policy = require("commands.hand_craft_policy")
local crafting_queue = require("commands.crafting_queue")
local queues = require("commands.queues")

local M = {}

-- a queue this long has her hands busy until she is back; a longer one keeps the crafts of others waiting
local QUEUE_TICKS = 1800
-- while the step waits for its own craft the run is looked at again after this
local LOOK_TICKS = 60

-- Whether her hands can craft `item` and no place holds any.
local function hands_alone(c, item)
  local unlocked = c.entity.force.recipes[item]
  return Claims.hand_recipe(item) ~= nil
    and unlocked ~= nil
    and unlocked.enabled
    and Fetch.held_in_places(c, item) == 0
end

-- Whether `item` is crafted by her hands now: nothing but her hands gives it, and freely.
local function by_hand(c, item)
  return Policy.reason(item) == "free" and hands_alone(c, item)
end

-- The items `lack` of `item` is crafted of, item -> what she holds of it now, or nil where the craft is not
-- queued ahead (module header).
local function ingredients_held(c, item, lack, held)
  local inv = c.entity.get_main_inventory()
  if inv.get_insertable_count(item) < lack then
    return nil
  end
  local claims, lacks = Claims.of_free({ { [item] = lack } }, function(part)
    return part == item and 0 or held(part)
  end)
  if next(lacks) or not by_hand(c, item) then
    return nil
  end
  local had = {}
  for part in pairs(claims) do
    had[part] = inv.get_item_count(part)
    local made = part ~= item and Claims.hand_recipe(part)
    if made and (had[part] ~= held(part) or not by_hand(c, part)) then
      return nil
    end
  end
  return had
end

-- What the craft took of the parts `had` before it booked off what the task had got of them, and asked for no
-- more by the needs got ahead (task_pool_ensure_ahead): they count what she holds.
local function book_spent(c, t, had)
  local inv = c.entity.get_main_inventory()
  local spent = {}
  for part, count in pairs(had) do
    spent[part] = math.max(0, count - inv.get_item_count(part))
    Gathered.give_back(t, part, spent[part])
  end
  for _, need in ipairs(t.ctx.ensure_stack) do
    need.count = need.count - (need.ahead and spent[need.item] or 0)
  end
end

-- Up to `crafts` crafts of `item` begun, as many as her queue takes until it is full: the first tells how
-- long one is with its intermediates; `owner`: queues_craft's. Returns how many, and why none.
local function begin(c, cid, item, crafts, owner)
  local before = crafting_queue.ticks(c)
  local first = queues.start_craft(cid, item, 1, owner)
  if first.error or crafts == 1 then
    return first.target or 0, first.error
  end
  local after = crafting_queue.ticks(c)
  local more = math.min(crafts - 1, math.floor((QUEUE_TICKS - after) / math.max(1, after - before)))
  local rest = more > 0 and queues.start_craft(cid, item, more, owner) or {}
  return first.target + (rest.target or 0)
end

-- `lack` of `item` queued for task `t` as far as her queue takes it. Returns whether all of it was.
local function queue_craft(c, cid, task_id, t, item, lack, had)
  local _, yield = Claims.hand_recipe(item)
  local crafts = math.ceil(lack / yield)
  local begun, err = begin(c, cid, item, crafts, { task = task_id, why = "free" })
  if err then
    log(string.format("[ai-companion] [WARNING] crafts ahead: #%d %s: %s", cid, item, err))
    return false
  end
  book_spent(c, t, had)
  LeftCraft.leave(task_id, cid, c, item, begun)
  Policy.note(item, begun * yield, "free")
  return begun == crafts
end

-- Whether the run of `t` may be looked at: nothing but its raw items is on their way (what is in her hands
-- already is crafted meanwhile), her queue holds no other's crafts alone.
local function may_look(c, task_id, t)
  if LeftCraft.of_task(t, t.ctx.ensure_stack[1].item) and game.tick < (t.ctx.crafts_look or 0) then
    return false
  end
  for i = 2, #t.ctx.ensure_stack do
    if not t.ctx.ensure_stack[i].ahead then
      return false
    end
  end
  return c.entity.crafting_queue_size == 0 or LeftCraft.under_way(task_id)
end

-- Why: with nothing left to fetch she need not stand where she got it until it is crafted
-- (task_pool_site_way). What: whether all that the plain gathers of the build `t` from its cursor on ask for
-- is in her hands, in her queue for `t` (`making`: the item of the step's own craft that still runs there,
-- nil: none), or made by her hands alone of what is; false where the step at the cursor is no such gather.
function M.at_hand(c, t, making)
  local asked = Ahead.wanted(t)
  if #asked == 0 then
    return false
  end
  local held = Held.counter(c, c.entity.get_main_inventory(), t, t.ctx.ensure_stack[1])
  local _, yield = Claims.hand_recipe(making or "")
  local function has(item)
    local queued = item == making and yield and crafting_queue.queued_of(c, item) * yield or 0
    return math.max(0, held(item)) + LeftCraft.coming(t, item) + queued
  end
  local wants = {}
  for _, want in ipairs(asked) do
    local item, count = next(want)
    if has(item) < count then
      wants[#wants + 1] = { [item] = count }
    end
  end
  local claims, lacks = Claims.of_free(wants, has)
  for item, claimed in pairs(claims) do
    -- (she has no more of it than is asked for: the rest, if any, is made by hand)
    local short = Claims.hand_recipe(item) and claimed >= has(item)
    if short and (Policy.reason(item) == "waits" or not hands_alone(c, item)) then
      return false
    end
  end
  return next(lacks) == nil
end

-- The crafts of the run of the build `t` queued as far as they can be (module header).
function M.start(c, cid, task_id, t)
  if not may_look(c, task_id, t) then
    return
  end
  t.ctx.crafts_look = game.tick + LOOK_TICKS
  local held = Held.counter(c, c.entity.get_main_inventory(), t, t.ctx.ensure_stack[1])
  for _, gather in ipairs(Ahead.run(t)) do
    local item, coming = gather.item, LeftCraft.coming(t, gather.item)
    local lack = gather.count - held(item) - coming
    if lack > 0 then
      -- (one in her queue that is not booked for this task is another's, or stands still)
      local free = crafting_queue.ticks(c) < QUEUE_TICKS
        and (coming > 0 or crafting_queue.queued_of(c, item) == 0)
      local had = free and ingredients_held(c, item, lack, held)
      if not had or not queue_craft(c, cid, task_id, t, item, lack, had) then
        return
      end
    end
  end
end

return M

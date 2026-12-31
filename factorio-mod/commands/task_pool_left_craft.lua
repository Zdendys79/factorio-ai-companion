-- A craft of a task's own that goes on in her crafting queue while she does another task's work.
--
-- Why: she crafts while she walks and places, so a gather that stood beside its own craft until it was
-- made held her from every other ready step for a third of her working time. What is made meanwhile is
-- still the task's: unbooked it would be free stock, and the first needy task would take it.
-- What: storage.left_crafts["<task id>/<item>"] = {task (its id), cid, item, left (crafts still queued),
-- yield (items a craft), due (made and not in her main inventory yet: the engine puts a gun, ammunition or
-- armour into a free slot of hers first, and queues_craft brings it back, just before the sweep), until_tick
-- (the bound: a craft whose result finds no room stands still)}. sweep books what the queue finished on the
-- task (task_pool_ensure_gathered) and drops the record once none is left -- the task is ready again at once
-- --, the bound is past, or the task ended or went to another companion; a stop of her crafts drops them
-- (queues_craft.stop_craft). While one runs, whoever would craft its item too waits (making): two crafts of
-- one item in her queue could not be told apart. A task may leave several items at once
-- (task_pool_crafts_ahead).
local Fit = require("commands.recipe_fit")
local Gathered = require("commands.task_pool_ensure_gathered")
local queue = require("commands.crafting_queue")
local task_book = require("commands.task_book")

local M = {}

-- a shorter rest of her queue is waited for: no walk away and back pays for it
local WORTH_LEAVING_TICKS = 300
-- past twice the queue's own time and this margin the craft is told as over
local MARGIN_TICKS = 1800

local function key_of(task_id, item)
  return task_id .. "/" .. item
end

-- Whether enough of her queue is left for another task's step, `way_ticks` of it (nil: none) being spent on
-- a walk of its own task.
function M.worth_leaving(c, way_ticks)
  return queue.ticks(c) - (way_ticks or 0) >= WORTH_LEAVING_TICKS
end

-- `crafts` more of `item` that task `task_id` queued left to her queue.
function M.leave(task_id, cid, c, item, crafts)
  storage.left_crafts = storage.left_crafts or {}
  local key = key_of(task_id, item)
  local craft = storage.left_crafts[key] or { task = task_id, cid = cid, item = item, left = 0 }
  craft.left = craft.left + crafts
  craft.yield = Fit.yield_of(prototypes.recipe[item], item)
  craft.until_tick = game.tick + 2 * queue.ticks(c) + MARGIN_TICKS
  storage.left_crafts[key] = craft
end


-- Companion `cid`'s left crafts forgotten: her queue was cancelled.
function M.drop(cid)
  for key, craft in pairs(storage.left_crafts or {}) do
    if craft.cid == cid then
      storage.left_crafts[key] = nil
    end
  end
end

-- Whether a craft of task `task_id` still runs in her queue.
function M.under_way(task_id)
  for _, craft in pairs(storage.left_crafts or {}) do
    if craft.task == task_id then
      return true
    end
  end
  return false
end

-- Whether a craft of `item` left by any task runs in companion `cid`'s queue.
function M.making(cid, item)
  for _, craft in pairs(storage.left_crafts or {}) do
    if craft.cid == cid and craft.item == item then
      return true
    end
  end
  return false
end

-- Companion `cid` while her character stands (a read only: her death is recorded by init.get_companion).
local function body_of(cid)
  local c = (storage.companions or {})[cid]
  return c and c.entity and c.entity.valid and c or nil
end

-- How many of `item` the crafts task `t` left still bring.
function M.coming(t, item)
  local n = 0
  for _, craft in pairs(storage.left_crafts or {}) do
    if craft.item == item and storage.tasks[craft.task] == t then
      n = n + craft.left * craft.yield + (craft.due or 0)
    end
  end
  return n
end

-- Whether a craft of `item` that task `t` itself left runs still.
function M.of_task(t, item)
  return M.coming(t, item) > 0
end

-- What her queue finished of `craft` since the last look booked on task `t`, never more than she holds; the
-- rest stays due.
local function book(c, t, craft)
  local left = queue.queued_of(c, craft.item)
  local made = (craft.due or 0) + math.max(0, craft.left - left) * craft.yield
  local booked = math.min(made, c.entity.get_main_inventory().get_item_count(craft.item))
  craft.left, craft.due = left, made - booked
  Gathered.add(t, craft.item, booked)
end

-- What is made of the craft of `item` that task `t` left (none, where a fight ended its step) booked on it,
-- and the craft forgotten: the rest of it is cancelled by the caller next.
function M.cut_short(c, t, item)
  local key = key_of(t.id, item)
  local craft = (storage.left_crafts or {})[key]
  if craft then
    book(c, t, craft)
    storage.left_crafts[key] = nil
  end
end

-- Every left craft one look on (task_pool.tick, before the refresh reads her inventory).
function M.sweep()
  for key, craft in pairs(storage.left_crafts or {}) do
    local t = storage.tasks[craft.task]
    local c = t and t.status == "active" and t.cid == craft.cid and body_of(craft.cid)
    if c then
      book(c, t, craft)
    end
    if c and craft.left == 0 then
      task_book.unpark(t)
    end
    if not c or craft.left == 0 or game.tick >= craft.until_tick then
      storage.left_crafts[key] = nil
    end
  end
end

return M

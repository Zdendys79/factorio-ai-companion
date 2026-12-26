-- A craft of a task's own that goes on in her crafting queue while she does another task's work.
--
-- Why: she crafts while she walks and places, so a gather that stood beside its own craft until it was
-- made held her from every other ready step for a third of her working time. What is made meanwhile is
-- still the task's: unbooked it would be free stock, and the first needy task would take it.
-- What: storage.left_crafts[task id] = {cid, item, left (crafts still queued), yield (items a craft), due
-- (made and not in her main inventory yet: the engine puts a gun, ammunition or armour into a free slot of
-- hers first, and queues_craft brings it back as its run ends, just before the sweep), until_tick (the bound:
-- a craft whose result finds no room stands still)}. sweep books what the queue
-- finished on the task (task_pool_ensure_gathered) and drops the record once none is left -- the task is
-- ready again at once --, the bound is past, or the task ended or went to another companion; a stop of her
-- crafts drops them (queues_craft.stop_craft). While one runs, whoever would craft its item too waits
-- (making): two crafts of one item in her queue could not be told apart.
local Fit = require("commands.recipe_fit")
local Gathered = require("commands.task_pool_ensure_gathered")
local queue = require("commands.crafting_queue")
local task_book = require("commands.task_book")

local M = {}

-- a shorter rest of her queue is waited for: no walk away and back pays for it
local WORTH_LEAVING_TICKS = 300
-- past twice the queue's own time and this margin the craft is told as over
local MARGIN_TICKS = 1800

-- Whether task `task_id` may leave its craft of `item` to her queue: enough of the queue is left for
-- another task's step, and no other craft of its own is left there.
function M.may_leave(task_id, c)
  return not M.under_way(task_id) and queue.ticks(c) >= WORTH_LEAVING_TICKS
end

-- Task `task_id`'s craft of `item` left to her queue.
function M.leave(task_id, cid, c, item)
  storage.left_crafts = storage.left_crafts or {}
  storage.left_crafts[task_id] = {
    cid = cid,
    item = item,
    left = queue.queued_of(c, item),
    yield = Fit.yield_of(prototypes.recipe[item], item),
    until_tick = game.tick + 2 * queue.ticks(c) + MARGIN_TICKS,
  }
end

-- Companion `cid`'s left crafts forgotten: her queue was cancelled.
function M.drop(cid)
  for task_id, craft in pairs(storage.left_crafts or {}) do
    if craft.cid == cid then
      storage.left_crafts[task_id] = nil
    end
  end
end

-- Whether a craft of task `task_id` still runs in her queue.
function M.under_way(task_id)
  return (storage.left_crafts or {})[task_id] ~= nil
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

-- Whether a craft of `item` that task `t` itself left runs still.
function M.of_task(t, item)
  for task_id, craft in pairs(storage.left_crafts or {}) do
    if craft.item == item and storage.tasks[task_id] == t then
      return true
    end
  end
  return false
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

-- Every left craft one look on (task_pool.tick, before the refresh reads her inventory).
function M.sweep()
  for task_id, craft in pairs(storage.left_crafts or {}) do
    local t = storage.tasks[task_id]
    local c = t and t.status == "active" and t.cid == craft.cid and body_of(craft.cid)
    if c then
      book(c, t, craft)
    end
    if c and craft.left == 0 then
      task_book.unpark(t)
    end
    if not c or craft.left == 0 or game.tick >= craft.until_tick then
      storage.left_crafts[task_id] = nil
    end
  end
end

return M

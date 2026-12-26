-- What every part of her upkeep does alike (factorio-ai docs/mod_upkeep_supply.md, "Common rules";
-- P4: the upkeep is the mod's): the book of its open tasks and the back-off of what failed.
--
-- Why: each part kept its own copy of the end of a task, the wait after a failure, the keeping and
-- cancelling of open tasks, the switch-off and the status list, and the copies disagreed: one never
-- doubled its wait, another waited a fight's hold out though the danger was gone.
-- What: a part's record is storage.upkeep[<its name>]; its `tasks` book holds {[cid] = task_id}
-- (one task a companion) or {[cid] = {[key] = task_id}} (several). A `book` below is a table of task
-- ids by key: the first form itself with the key cid, or a companion's table of the second.
-- - record(name, books): the part's record with each of its `books` standing;
-- - per(book, cid): the companion's table in `book`;
-- - drop_tasks(book, key): what `book` holds of `key` -- a task, or a companion's tasks -- dropped with
--   the records of those tasks;
-- - ended(book, key, on_end): the task of `key` when it is open, else nil with its record forgotten
--   -- on_end(t) told first of a task that ended (its hold, its back-off's end: the part's own);
-- - ended_all(book, on_end): the same for every key, on_end(key, t);
-- - prune(k, places, what): of a companion's tasks by item (k.mine) the ended ones forgotten, with their
--   chests or machines (places[item] = "x,y"); a failed one holds its place off for its item (k.off, by
--   "x,y|item"; logged, `what` naming the part and its task), one done ends that place's back-off;
-- - cancel_or_forget(book, key, acting, why): the task of `key` cancelled when it is open and its
--   record forgotten; false when she is acting on it (kept: cleared by a later call);
-- - refresh(book, keep, acting, why, forget): every open task kept while keep(key, t) -- which also
--   brings its priority up to date --, any other cancelled or forgotten; forget(key): the part's
--   own notes of a task that went;
-- - stop(book, acting, forget): the upkeep switched off: every task of the book cancelled or
--   forgotten;
-- - open_count(book), open_list(book, extra): how many tasks a book holds; the open ones for the
--   status, {task_id, priority} and the fields extra(t, key) names;
-- - has_tasks(name, cid): whether the companion has a task record of the part `name` left;
-- - hold_off(off, key, cause, body, rule): a failure of `key` booked in the back-off book `off` by `rule`
--   (nil: RULE; SHORT_RULE for arms merely short of their plates: they are made of what is there at the next
--   look, and a first wait of a minute left a turret or her gun without them all that time); the place of the
--   danger its `cause` names (step_cause.lua; nil: none known) kept with it, on the surface of her `body`
--   (nil: she is gone); the ticks it waits and the failures in a row;
-- - tidy_holds(off, si, stands): of a back-off book and of the books by companion or surface
--   within it, the holds of a danger on the surface `si` that is gone (stands(si, place) false:
--   task_pool_hold_refusal.refusal_stands) ended -- what a fight refused is hers again at once --,
--   and what is not worth keeping dropped: a count that would start afresh (back_off.over).
-- Whether a key waits now is back_off.held(off, key).
local ledger = require("commands.task_pool_ledger")
local BackOff = require("commands.back_off")

local M = {}

M.RULE = { base = 3600, doublings = 4 } -- a minute at the least, sixteen at the most
M.SHORT_RULE = { base = 240, doublings = 3 } -- two scans at first, half a minute at the most
M.SWITCHED_OFF = "upkeep switched off"

function M.record(name, books)
  storage.upkeep = storage.upkeep or {}
  local record = storage.upkeep[name] or {}
  for _, book in ipairs(books) do
    record[book] = record[book] or {}
  end
  storage.upkeep[name] = record
  return record
end

function M.per(book, cid)
  book[cid] = book[cid] or {}
  return book[cid]
end

local function is_open(t)
  return t ~= nil and t.status == "active"
end

local function forget_task(book, key)
  if book[key] then
    storage.tasks[book[key]] = nil
    book[key] = nil
  end
end

function M.drop_tasks(book, key)
  if type(book[key]) == "table" then
    for item in pairs(book[key]) do
      forget_task(book[key], item)
    end
    book[key] = nil
  else
    forget_task(book, key)
  end
end

function M.ended(book, key, on_end)
  local t = book[key] and storage.tasks[book[key]]
  if is_open(t) then
    return t
  end
  if t then
    on_end(t)
  end
  forget_task(book, key)
  return nil
end

function M.ended_all(book, on_end)
  for key in pairs(book) do
    M.ended(book, key, function(t)
      on_end(key, t)
    end)
  end
end

function M.prune(k, places, what)
  M.ended_all(k.mine, function(item, t)
    local key = places[item] and (places[item] .. "|" .. item)
    if key and t.status == "failed" then
      local ticks = M.hold_off(k.off, key, t.cause, k.c.entity)
      local text = "[ai-companion] upkeep %s of %s at %s failed (%s) -- held off %d ticks"
      log(string.format(text, what, item, places[item], tostring(t.error), ticks))
    elseif key and t.status == "done" then
      k.off[key] = nil
    end
  end)
  for item in pairs(places) do
    if not k.mine[item] then
      places[item] = nil
    end
  end
end

function M.cancel_or_forget(book, key, acting, why)
  local task_id = book[key]
  if task_id and is_open(storage.tasks[task_id]) then
    if acting(task_id) then
      return false
    end
    ledger.cancel_task(task_id, why)
  end
  forget_task(book, key)
  return true
end

function M.refresh(book, keep, acting, why, forget)
  for key, task_id in pairs(book) do
    local t = storage.tasks[task_id]
    local kept = t and keep(key, t)
    if not kept and M.cancel_or_forget(book, key, acting, why) and forget then
      forget(key)
    end
  end
end

function M.stop(book, acting, forget)
  M.refresh(book, function()
    return false
  end, acting, M.SWITCHED_OFF, forget)
end

function M.open_count(book)
  local count = 0
  for _ in pairs(book) do
    count = count + 1
  end
  return count
end

function M.open_list(book, extra)
  local out = {}
  for key, task_id in pairs(book or {}) do
    local t = storage.tasks[task_id]
    if is_open(t) then
      local row = extra(t, key)
      row.task_id, row.priority = task_id, t.priority
      out[#out + 1] = row
    end
  end
  return out
end

function M.has_tasks(name, cid)
  local record = storage.upkeep and storage.upkeep[name]
  local mine = record and record.tasks and record.tasks[cid]
  if type(mine) == "table" then
    return next(mine) ~= nil
  end
  return mine ~= nil
end

-- The place of the danger `cause` names, on the surface of her `body`, or nil.
local function danger_named(cause, body)
  local danger = cause and cause.danger
  if not danger then
    return nil
  end
  return { x = danger.x, y = danger.y, surface = body and body.surface.index }
end

function M.hold_off(off, key, cause, body, rule)
  local entry = BackOff.hold_off(off, key, rule or M.RULE)
  entry.danger = danger_named(cause, body)
  return entry.until_tick - game.tick, entry.n
end

-- Whether the hold `entry` named a danger on the surface `si` that is gone: the camp's booking
-- ended, the nest or worm dead, the wave at rest.
local function danger_gone(entry, si, stands)
  local danger = entry.danger
  return danger ~= nil and (danger.surface or si) == si and not stands(si, danger)
end

function M.tidy_holds(off, si, stands)
  for key, entry in pairs(off) do
    local gone
    if entry.until_tick then
      gone = BackOff.over(off, key, M.RULE) or danger_gone(entry, si, stands)
    else
      M.tidy_holds(entry, si, stands)
      gone = next(entry) == nil
    end
    if gone then
      off[key] = nil
    end
  end
end

return M

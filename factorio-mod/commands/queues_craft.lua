-- Her hand crafts under way: the one place a craft of hers is begun, watched, ended and booked.
--
-- Why: P3 counts what she really made by hand, and the engine fires no craft research trigger for
-- a scripted craft. A craft begun beside this book is missing from the count; one booked as it
-- begins counts what her death or a stop takes back, and researches what is not made yet.
-- What: storage.craft_queues[cid] = {[recipe] = run}, no entry while she crafts nothing. Her own
-- crafting queue takes a run whole and crafts it in game time while she walks and places. A run is
-- booked (hand_crafts: her count, the research triggers) once her queue holds none of its recipe
-- any more, for what was made of it. A run past its deadline is told as over (a craft whose result
-- finds no room stands still) and stays recorded until it leaves her queue.
-- A gun, ammo or armour the engine put into a free slot of hers as it was crafted is hers to give, wield or
-- load like any other: it is moved to her main inventory as its run is booked (arms_kept.to_hand), of a run
-- left to her queue for a build (task_pool_left_craft) as each comes.
-- What gave way to another task's craft (packs_make_way) waits in storage.packs_waiting[cid] =
-- {[recipe] = {labs, crafts}} and is begun again once her queue is empty.
-- labs = {task (the id of the task that brings packs to the labs it is for), why (hand_craft_policy.note's)}
--   run = {recipe, target (crafts), crafted (made so far), deadline (tick), force, worn (what of the
--   recipe's item her slots held as the run began), labs (whose packs for the labs it is)}
local ArmsKept = require("commands.arms_kept")
local Gathered = require("commands.task_pool_ensure_gathered")
local Fit = require("commands.recipe_fit")
local Held = require("commands.task_pool_ensure_held")
local HandCrafts = require("commands.hand_crafts")
local LeftCraft = require("commands.task_pool_left_craft")
local Policy = require("commands.hand_craft_policy")
local CraftingQueue = require("commands.crafting_queue")
local core = require("commands.queues_core")

local M = { queued_of = CraftingQueue.queued_of }

local MIN_ACTION_TICKS = 30
-- A run's deadline: its own crafting time, doubled for the intermediates the game queues before
-- it, after the runs ahead of it, plus this margin.
local DEADLINE_MARGIN_TICKS = 1200

-- What is made of `run` read from her queue (first in, first out: what is left of the recipe is
-- the newest, this run's). Kept on the run, so it is known when she has no body any more.
local function see(c, run)
  run.crafted = run.target - math.min(run.target, M.queued_of(c, run.recipe))
  run.force = c.entity.force
end

-- What the `made` crafts of `run` put into her slots moved to her main inventory (the recipe of a gun, an
-- ammo or an armour is named as its item).
local function to_hand(cid, run, made)
  local c = run.worn and core.valid_companion(cid)
  local worn = c and ArmsKept.in_slots(c.entity, run.recipe) - run.worn or 0
  if worn > 0 then
    ArmsKept.to_hand(c.entity, run.recipe, math.min(worn, made))
  end
end

-- What was made of `run` as last seen, booked once: the run goes on with the rest.
local function book(cid, run)
  local made = run.crafted
  if made < 1 then
    return
  end
  HandCrafts.fire_triggers(run.force, run.recipe, made)
  HandCrafts.note(cid, run.recipe, made)
  to_hand(cid, run, made)
  run.target, run.crafted = run.target - made, 0
end

-- Why `count` crafts of `recipe` cannot be begun by `c`, or nil.
local function refusal(c, recipe, count)
  if not prototypes.recipe[recipe] then
    return "Unknown recipe: " .. recipe
  end
  if not (count and count >= 1) then
    return "Nothing to craft: " .. tostring(count) .. " " .. recipe .. " asked"
  end
  local unlocked = c.entity.force.recipes[recipe]
  if not (unlocked and unlocked.enabled) then
    return "Recipe not unlocked yet: " .. recipe
  end
  if c.entity.get_craftable_count(recipe) < 1 then
    return "Missing ingredients"
  end
  return nil
end

-- The tick the last of `runs` is due, or now: her queue comes to a new craft after them.
local function queue_due(runs)
  local due = game.tick
  for _, run in pairs(runs) do
    due = math.max(due, (run.deadline or 0) - DEADLINE_MARGIN_TICKS)
  end
  return due
end

-- `count` crafts of `recipe` begun (at most what she holds the ingredients of): {started, recipe,
-- target = crafts begun by this call, ticks_per}, or {error}. `labs`: for
-- whom they are crafted, when that task brings packs to the labs (module header).
function M.start_craft(cid, recipe, count, labs)
  local c = core.valid_companion(cid)
  if not c then
    return { error = "Invalid companion" }
  end
  local why = refusal(c, recipe, count)
  if why then
    return { error = why }
  end

  local runs = storage.craft_queues[cid] or {}
  local run = runs[recipe] or { recipe = recipe, target = 0, worn = ArmsKept.in_slots(c.entity, recipe) }
  see(c, run)
  book(cid, run) -- (what an earlier run of the recipe made; its rest is this run's too)
  if labs and storage.packs_waiting and storage.packs_waiting[cid] then
    storage.packs_waiting[cid][recipe] = nil -- (their task begins them itself)
  end
  local crafts = math.min(count, c.entity.get_craftable_count(recipe))
  local queued = c.entity.begin_crafting { recipe = recipe, count = crafts }
  if queued < 1 then
    return { error = "Crafting could not start: " .. recipe }
  end

  local ticks = math.max(MIN_ACTION_TICKS, (prototypes.recipe[recipe].energy or 0.5) * 60)
  run.target = run.target + queued
  local same = run.target == queued or run.labs and labs and run.labs.task == labs.task
  run.labs = same and labs or nil -- (one of two tasks makes no way)
  run.deadline = queue_due(runs) + 2 * queued * ticks + DEADLINE_MARGIN_TICKS
  runs[recipe] = run
  storage.craft_queues[cid] = runs
  return { started = true, recipe = recipe, target = queued, ticks_per = ticks }
end

-- Companion `cid`'s runs one pass on: those her queue holds no more end, and all of them once she
-- has no body -- booked for what was made by then.
local function advance(cid)
  local c = core.valid_companion(cid)
  local runs = storage.craft_queues[cid]
  for recipe, run in pairs(runs) do
    if c then
      see(c, run)
    end
    if not c or run.crafted >= run.target then
      book(cid, run)
      runs[recipe] = nil
    elseif run.worn and LeftCraft.making(cid, recipe) and ArmsKept.in_slots(c.entity, recipe) > run.worn then
      book(cid, run) -- (a build waits for these, and more of them are made behind)
    end
  end
  if next(runs) == nil then
    storage.craft_queues[cid] = nil
  end
end

-- What main inventory `inv` holds, item -> count over all qualities.
local function held_in(inv)
  local held = {}
  for _, it in pairs(inv.get_contents()) do
    held[it.name] = (held[it.name] or 0) + it.count
  end
  return held
end

-- What changed in main inventory `inv` since it held `had` booked on task `t`: what came is its own, what
-- went is booked no more. Returns what came, in words.
local function book_change(t, inv, had)
  local held, came = held_in(inv), {}
  for item, count in pairs(held) do
    local more = count - (had[item] or 0)
    Gathered.add(t, item, more)
    came[#came + 1] = more > 0 and more .. " " .. item or nil
  end
  for item, count in pairs(had) do
    Gathered.give_back(t, item, math.max(0, count - (held[item] or 0)))
  end
  return table.concat(came, ", ")
end

-- The step of task `t` for the labs in hand, else its next one; nil with none left.
local function labs_step(t)
  for i = t.cursor, #t.steps do
    if t.steps[i].to_labs then
      return t.steps[i]
    end
  end
  return nil
end

-- How many of `item` the step for the labs of task `t` of companion `c` still lacks: of a
-- step not begun (`stack`: the needs of one in hand) what it asks for, nothing of what goes into it.
local function lacks(t, c, item, step, stack)
  if not stack then
    return step.item == item and (step.more or step.count) or 0
  end
  for _, need in ipairs(stack) do
    if need.item == item then
      return need.count - Held.counter(c, c.entity.get_main_inventory(), t, need)(item)
    end
  end
  return 0
end

-- How many of the `crafts` of `recipe` that gave way task `t` of companion `cid` still wants: none once its
-- step for the labs is over, no more than that step lacks by now.
local function still_wanted(t, cid, recipe, crafts)
  local step = t and t.status == "active" and t.cid == cid and labs_step(t)
  if not step then
    return 0
  end
  local stack = step == t.steps[t.cursor] and t.ctx and t.ctx.ensure_stack or nil
  local lack = lacks(t, core.valid_companion(cid), recipe, step, stack)
  return math.min(crafts, math.max(0, math.ceil(lack / Fit.yield_of(prototypes.recipe[recipe], recipe))))
end

-- The packs of companion `cid` that gave way begun again: left to her queue for their task, as before.
local function packs_go_on(cid)
  local c = core.valid_companion(cid)
  if c and c.entity.crafting_queue_size > 0 then
    return
  end
  local waiting = storage.packs_waiting[cid]
  storage.packs_waiting[cid] = nil
  for recipe, packs in pairs(c and waiting or {}) do
    local t = storage.tasks[packs.labs.task]
    local crafts = still_wanted(t, cid, recipe, packs.crafts)
    local inv = c.entity.get_main_inventory()
    local had = held_in(inv)
    local begun = crafts > 0 and M.start_craft(cid, recipe, crafts, packs.labs)
    if begun and begun.target then -- (else the task's own step begins them)
      book_change(t, inv, had)
      LeftCraft.leave(packs.labs.task, cid, c, recipe, begun.target)
      local pieces = begun.target * Fit.yield_of(prototypes.recipe[recipe], recipe)
      Policy.note(recipe, pieces, packs.labs.why)
    end
  end
end

function M.tick_craft_queues()
  for cid in pairs(storage.craft_queues or {}) do
    advance(cid)
  end
  for cid in pairs(storage.packs_waiting or {}) do
    packs_go_on(cid)
  end
end

-- The run her queue comes to last, or nil.
local function newest(runs)
  local last = nil
  for _, run in pairs(runs) do
    if not last or (run.deadline or 0) > (last.deadline or 0) then
      last = run
    end
  end
  return last
end

-- How her run of `recipe` stands (nil: her newest run); not active once it ended or is overdue.
function M.get_craft_status(cid, recipe)
  local runs = storage.craft_queues[cid] or {}
  local run = runs[recipe]
  if recipe == nil then
    run = newest(runs)
  end
  if not run or game.tick >= (run.deadline or 0) then
    return { active = false }
  end
  return {
    active = true,
    recipe = run.recipe,
    crafted = run.crafted,
    target = run.target,
    progress = math.floor(run.crafted / math.max(1, run.target) * 100),
  }
end

-- The crafts of `runs` still in her queue cancelled, from the back (the ingredients return).
local function cancel(c, runs)
  for i = c.entity.crafting_queue_size, 1, -1 do
    local queue = c.entity.crafting_queue
    local item = queue and queue[i]
    if item and runs[item.recipe] and not item.prerequisite then
      c.entity.cancel_crafting { index = item.index, count = item.count }
    end
  end
end

-- Every run of hers ended: what was made booked, the rest cancelled. {stopped, crafted}.
function M.stop_craft(cid)
  if storage.packs_waiting then
    storage.packs_waiting[cid] = nil
  end
  local runs = storage.craft_queues[cid]
  if not runs then
    return { stopped = false }
  end
  local c = core.valid_companion(cid)
  local crafted = 0
  for _, run in pairs(runs) do
    if c then
      see(c, run)
    end
    crafted = crafted + run.crafted
    book(cid, run)
  end
  if c then
    cancel(c, runs)
  end
  storage.craft_queues[cid] = nil
  LeftCraft.drop(cid) -- (what was cancelled is no craft a task left to her queue)
  return { stopped = true, crafted = crafted }
end

-- What cancelling the queue of body `e` brings back, item -> count: what each craft left in it took, less
-- the intermediates not made yet.
local function refund(e)
  local back = {}
  for _, entry in pairs(e.crafting_queue or {}) do
    for _, part in ipairs(prototypes.recipe[entry.recipe].ingredients) do
      back[part.name] = (back[part.name] or 0) + part.amount * entry.count
    end
    if entry.prerequisite then
      back[entry.recipe] = (back[entry.recipe] or 0) - entry.count
    end
  end
  return back
end

-- How many crafts of `recipe` body `e` can begin with her queue cancelled, from what she holds itself.
function M.crafts_first(e, recipe)
  local main, back, crafts = e.get_main_inventory(), refund(e), math.huge
  for _, part in ipairs(prototypes.recipe[recipe].ingredients) do
    local has = main.get_item_count(part.name) + (back[part.name] or 0)
    crafts = math.min(crafts, math.floor(has / part.amount))
  end
  return crafts
end

-- Why: her crafting queue is first in, first out, and the parts of a build fill it for half a minute: arms
-- needed in a fight are above every build (factorio-ai P28). What: her queue cancelled for a craft of
-- `recipe`, unless one is next in it or what she holds makes none then; what comes back is free stock, so
-- that the arms may take it. Returns whether it was.
function M.make_way(cid, recipe)
  local c = core.valid_companion(cid)
  if not c or CraftingQueue.next_of(c) == nil or CraftingQueue.next_of(c) == recipe then
    return false
  end
  return M.crafts_first(c.entity, recipe) >= 1 and M.stop_craft(cid).stopped
end

-- The run `run` of the packs task `t` makes for the labs taken out of her queue: what is made is booked,
-- what the rest took comes back and stays the task's, and the rest waits for her queue (packs_go_on).
local function take_back(cid, c, run, t)
  see(c, run)
  LeftCraft.cut_short(c, t, run.recipe)
  book(cid, run)
  local inv = c.entity.get_main_inventory()
  local had = held_in(inv)
  cancel(c, { [run.recipe] = run })
  local back = book_change(t, inv, had)
  local text = "[ai-companion] [WHY] #%d: %d %s of task %d make way for another task's craft (back: %s)"
  log(string.format(text, cid, run.target, run.recipe, t.id, back))
  storage.packs_waiting = storage.packs_waiting or {}
  storage.packs_waiting[cid] = storage.packs_waiting[cid] or {}
  storage.packs_waiting[cid][run.recipe] = { labs = run.labs, crafts = run.target }
  local pieces = run.target * Fit.yield_of(prototypes.recipe[run.recipe], run.recipe)
  Policy.unnote(run.recipe, pieces, run.labs.why)
end

-- Whether more than the craft in hand is left of her `runs`: that one would be begun anew.
local function more_than_one(c, runs)
  local left = 0
  for recipe in pairs(runs) do
    left = left + M.queued_of(c, recipe)
  end
  return left > 1
end

-- Whether every one of the `runs` of companion `cid` is crafted for an open task of hers that brings packs to
-- the labs.
local function all_for_labs(cid, runs)
  for _, run in pairs(runs) do
    local t = run.labs and storage.tasks[run.labs.task]
    if not t or t.status ~= "active" or t.cid ~= cid then
      return false
    end
  end
  return true
end

-- Why: packs made by hand are to be made while something else is built (factorio-ai P2, P23), and a lot of
-- them fills her one queue for minutes, so each short craft of another task stood behind it. What: a queue
-- that holds nothing but packs for the labs is emptied for such a craft; the rest is begun again
-- behind it (packs_go_on). Returns whether it was.
function M.packs_make_way(cid)
  local c, runs = core.valid_companion(cid), storage.craft_queues[cid]
  if not c or not runs or not more_than_one(c, runs) or not all_for_labs(cid, runs) then
    return false
  end
  for _, run in pairs(runs) do
    take_back(cid, c, run, storage.tasks[run.labs.task])
  end
  storage.craft_queues[cid] = nil
  return true
end

return M

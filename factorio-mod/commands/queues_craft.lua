-- AI Companion -- CRAFT queue (2026-07-19 size-refactor split out of queues.lua).
-- Fully self-contained: owns storage.craft_queues exclusively, no cross-section calls.

local HandCrafts = require("commands.hand_crafts")
local core = require("commands.queues_core")

local M = {}

local MIN_ACTION_TICKS = 30

-- A craft run starts at once: her own crafting queue takes the whole count and crafts it in
-- game time while she walks and places. The queue record watches its own recipe in her queue:
-- the run ends when none of it is queued any more, or at its deadline (its own crafting time,
-- doubled for the intermediates the game queues before it, plus a margin). What was made is
-- counted at the end -- the research triggers and the hand-craft book get only real crafts.
local DEADLINE_MARGIN_TICKS = 1200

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

-- The run's end: what was made booked once -- its target less what of it is still queued
-- (her queue is first in, first out: what is left of the recipe is the newest, this run's).
local function finish(cid, q, c)
  local made = q.target - math.min(q.target, M.queued_of(c, q.recipe))
  if made > 0 then
    -- headless: fire craft-item research triggers the scripted craft would otherwise miss
    HandCrafts.fire_triggers(c.entity.force, q.recipe, made)
    HandCrafts.note(cid, q.recipe, made)
  end
  q.crafted = made
  q.run_end_tick = game.tick
end

function M.start_craft(cid, recipe, count)
  local c = core.valid_companion(cid)
  if not c then
    return { error = "Invalid companion" }
  end

  local proto = prototypes.recipe[recipe]
  if not proto then
    return { error = "Unknown recipe: " .. recipe }
  end
  if not (count and count >= 1) then
    return { error = "Nothing to craft: " .. tostring(count) .. " " .. recipe .. " asked" }
  end

  local unlocked = c.entity.force.recipes[recipe]
  if not (unlocked and unlocked.enabled) then
    return { error = "Recipe not unlocked yet: " .. recipe }
  end
  local craftable = c.entity.get_craftable_count(recipe)
  if craftable < 1 then
    return { error = "Missing ingredients" }
  end

  -- (a run still recorded is booked now: one record a companion; of the same recipe, what
  -- it still has queued is carried into this run, the rest booked)
  local old = storage.craft_queues[cid]
  local carried = 0
  if old and old.recipe == recipe then
    carried = math.min(old.target, M.queued_of(c, recipe))
    old.target = old.target - carried
  end
  if old then
    finish(cid, old, c)
  end
  local actual = math.min(count, craftable)
  local ticks = math.max(MIN_ACTION_TICKS, (proto.energy or 0.5) * 60)
  local queued = c.entity.begin_crafting { recipe = recipe, count = actual }
  if queued < 1 then
    return { error = "Crafting could not start: " .. recipe }
  end

  storage.craft_queues[cid] = {
    recipe = recipe,
    target = queued + carried,
    crafted = 0,
    ticks_per = ticks,
    tick_start = game.tick,
    -- run_start_tick: a stable whole-run marker for the action-timing instrumentation
    -- (the entry is deleted the same tick the run ends, see tick_craft_queues)
    run_start_tick = game.tick,
    deadline = game.tick + 2 * (queued + carried) * ticks + DEADLINE_MARGIN_TICKS,
  }

  return { started = true, recipe = recipe, target = queued, ticks_per = ticks }
end

function M.tick_craft_queues()
  core.process_queue("craft_queues", function(cid, q, c)
    -- while her queue holds the run's recipe the universal stale backstop must not count the
    -- flat inventory against the run (a batch's first product can be more than its stale
    -- limit away)
    if M.queued_of(c, q.recipe) > 0 and game.tick < (q.deadline or 0) then
      q._stale_ticks = 0
      return false
    end
    finish(cid, q, c)
    return true
  end)
end

function M.get_craft_status(cid)
  local q = storage.craft_queues[cid]
  if not q then
    return { active = false }
  end
  return {
    active = true,
    recipe = q.recipe,
    crafted = q.crafted,
    target = q.target,
    progress = math.min(
      100,
      math.floor((game.tick - q.tick_start) / (q.ticks_per * math.max(1, q.target)) * 100)
    ),
    run_start_tick = q.run_start_tick,
    run_end_tick = q.run_end_tick,
  }
end

function M.stop_craft(cid)
  local q = storage.craft_queues[cid]
  if not q then
    return { stopped = false }
  end
  local c = core.valid_companion(cid)
  if c then
    -- the run's own crafts still queued end with it, from the back (the ingredients return);
    -- what was made is booked, other crafts in her queue stay
    for i = c.entity.crafting_queue_size, 1, -1 do
      local cq = c.entity.crafting_queue
      local item = cq and cq[i]
      if item and item.recipe == q.recipe and not item.prerequisite then
        c.entity.cancel_crafting { index = item.index, count = item.count }
      end
    end
    finish(cid, q, c)
  end
  storage.craft_queues[cid] = nil
  return { stopped = true, crafted = q.crafted }
end

return M

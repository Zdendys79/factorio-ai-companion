-- What of an arms item can be had now with no wait (factorio-ai docs/combat.md 3.7, 3.9; P28).
--
-- Why: an arms step ranks above every build and never waits -- for a furnace, a drill, room --, so one
-- asked for what is not there can only fail. A shortage is no failure of hers: whoever arms her or a
-- turret asks here first, and looks again at its next scan, so arms are made as soon as their plates
-- are there, not when a wait after a failure ends.
-- What:
-- - own_free(cid, c, item, task): what of `item` she holds free for an arms top-up (`task`: her open
--   one; nil: one at RANK not submitted yet): no other task's, no stock of a build ranked at or
--   above it (her own arms still in it);
-- - in_places(c, item, least): what the places she may take it from give: all that is worth a walk,
--   else `least` when one of them holds that (a place holding little gives the whole of a small need);
-- - at_hand(cid, c, item, least, rank): both together, for a top-up at `rank` (nil: RANK);
-- - missing(cid, c, item, count, opts): nil when `count` more of `item` than she has can be had now --
--   from the places, or by her hands down its recipes from what is at hand --, else the first item it
--   lacks and how many. `opts`: rank -- the top-up's (nil: RANK), carried -- from what she carries
--   alone (no place), keep -- crafted though the hand-craft rule lets it wait (her own magazines'
--   keep: task_pool_ensure_item);
-- - some(cid, c, item, count, opts): how many of `count` more of an ammo `item`, all of which cannot be
--   had, can: what is worth a walk in the places and what she crafts of the ingredients she carries and
--   of those worth a walk in the places (a walk for the plates of one magazine is none); `opts` as
--   missing's.
-- For all of her arms but her gun's magazines an item whose restart is open (commands/dead_restart.lua)
-- counts as not there: what is left of it is the restart's, and all else waits for that (factorio-ai P25).
local Free = require("commands.free_stock")
local Fetch = require("commands.task_pool_fetch")
local Policy = require("commands.hand_craft_policy")
local Fit = require("commands.recipe_fit")
local priority = require("commands.priority")
local arms_kept = require("commands.arms_kept")
local dead_restart = require("commands.dead_restart")

local M = {}

M.RANK = priority.BASE.dismantle -- an arms top-up's rank: above every build kind (armed first)

-- A top-up at `rank` not submitted yet, as free_stock judges it.
local function asked(rank)
  return { kind = priority.UPKEEP_KIND, priority = rank, steps = { { type = "ensure_item", arms = true } } }
end

function M.own_free(cid, c, item, task)
  local count = c.entity.get_main_inventory().get_item_count(item)
  return math.max(0, (Free.balance(cid, item, count, { task = task or asked(M.RANK), hold = "stock" })))
end

function M.in_places(c, item, least)
  local worth = Fetch.held_in_places(c, item)
  if worth == 0 and Fetch.held_by_place(c, item, least) then
    return least
  end
  return worth
end

function M.at_hand(cid, c, item, least, rank)
  return M.own_free(cid, c, item, asked(rank or M.RANK)) + M.in_places(c, item, least)
end

-- The recipe her hands may make `item` by now, or nil.
local function hand_recipe(look, item)
  local recipe = prototypes.recipe[item]
  local unlocked = look.c.entity.force.recipes[item]
  if not (recipe and unlocked and unlocked.enabled and Fit.hand_craftable(recipe)) then
    return nil
  end
  if Policy.reason(item) == "waits" and not (look.keep and item == look.item) then
    return nil
  end
  return recipe
end

-- The look at what `item` takes (missing, some) with the options `opts`.
local function look_for(cid, c, item, opts)
  local look = { cid = cid, c = c, item = item, keep = opts.keep, carried = opts.carried }
  look.task, look.left, look.making = asked(opts.rank or M.RANK), {}, {}
  if item ~= arms_kept.AMMO then
    for _, dead in ipairs(dead_restart.items()) do
      look.left[dead] = 0
    end
  end
  return look
end

-- `count` of `item` taken from what the look `look` has left of it, the rest from its recipe's
-- ingredients; the first item with neither noted (look.lacks, look.short).
local function take(look, item, count)
  if not look.left[item] then
    local places = look.carried and 0 or M.in_places(look.c, item, count)
    -- (of the item asked for she has none beyond what her keep counts already)
    look.left[item] = places + (item == look.item and 0 or M.own_free(look.cid, look.c, item, look.task))
  end
  local got = math.min(count, look.left[item])
  look.left[item] = look.left[item] - got
  local short = count - got
  if short <= 0 or look.lacks then
    return
  end
  local recipe = not look.making[item] and hand_recipe(look, item)
  if not recipe then
    look.lacks, look.short = item, short
    return
  end
  look.making[item] = true
  local crafts = math.ceil(short / Fit.yield_of(recipe, item))
  for _, ingredient in ipairs(recipe.ingredients) do
    take(look, ingredient.name, ingredient.amount * crafts)
  end
  look.making[item] = nil
end

function M.some(cid, c, item, count, opts)
  local look = look_for(cid, c, item, opts)
  local held = look.carried and 0 or M.in_places(c, item, count)
  local recipe = prototypes.recipe[item]
  local crafts = recipe and math.huge or 0
  for _, ingredient in ipairs(recipe and recipe.ingredients or {}) do
    local name = ingredient.name
    local fetched = look.carried and 0 or Fetch.held_in_places(c, name)
    local free = look.left[name] or (M.own_free(cid, c, name, look.task) + fetched)
    crafts = math.min(crafts, math.floor(free / ingredient.amount))
  end
  return math.min(count, held + crafts * Fit.yield_of(recipe, item))
end

function M.missing(cid, c, item, count, opts)
  local look = look_for(cid, c, item, opts)
  take(look, item, count)
  return look.lacks, look.short
end

return M

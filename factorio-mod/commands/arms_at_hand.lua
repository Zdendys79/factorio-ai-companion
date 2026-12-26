-- What of an arms item can be had now with no wait (factorio-ai docs/combat.md 3.7, 3.9; P28).
--
-- Why: an arms step ranks above every build (a turret's fill only in an attack: upkeep_turret) and never
-- waits -- for a furnace, a drill, room --, so one asked for what is not there can only fail. A shortage is
-- no failure of hers: whoever arms her or a turret asks here first, and looks again at its next scan, so
-- arms are made as soon as their plates are there, not when a wait after a failure ends.
-- What:
-- - own_free(cid, c, item, task): what of `item` she holds free for an arms top-up (`task`: her open
--   one; nil: one at RANK not submitted yet): no other task's, no stock of a build ranked at or
--   above it (her own arms still in it);
-- - in_places(c, item, least): what the places she may take it from give: all that is worth a walk,
--   else `least` when one of them holds that (a place holding little gives the whole of a small need);
-- - at_hand(cid, c, item, least, rank): both together, for a top-up at `rank` (nil: RANK);
-- - at_most(cid, c, name, rank): never less than at_hand, and no place judged for it: what this does not
--   cover is not there (the cheap question before the dear one);
-- - missing(cid, c, item, count, opts): nil when `count` more of `item` than she has can be had now --
--   from the places, or by her hands down its recipes from what is at hand --, else the first item it
--   lacks and how many. `opts`: rank -- the top-up's (nil: RANK), task -- the open task that asks (nil: a
--   top-up not submitted yet), carried -- from what she carries alone (no place), keep -- crafted though the
--   hand-craft rule lets it wait (her own magazines' keep: task_pool_ensure_item);
-- - some(cid, c, item, count, opts): how many of `count` more of an ammo `item`, all of which cannot be
--   had, can: what is worth a walk in the places and what she crafts of the ingredients she carries and
--   of those worth a walk in the places (a walk for the plates of one magazine is none); `opts` as
--   missing's;
-- - short_of_restart(cid, c, item, crafts, opts): the first ingredient of `crafts` crafts of `item` of which
--   too little is there beyond the restart of its dead maker, and how many, else nil. The step asks it again
--   right before it takes plates for a craft and before it spends them (task_pool_ensure_item): two looks
--   count the same plates, and only what the first left is the second's. `opts`: task, carried as missing's.
-- Of a plate with no living maker all of these leave what the restart of one takes
-- (hand_craft_policy.kept): the rest of it is her gun's and the empty turrets'.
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

-- What of `own` that she holds free and of what the places give of `item` (`in_places`, `count` asked for)
-- is there beyond the restart of its dead maker (module header).
local function beyond_restart(c, item, own, in_places, count)
  local kept = Policy.kept(item)
  return math.max(0, own + in_places(c, item, count + kept) - kept)
end

function M.at_hand(cid, c, item, least, rank)
  return beyond_restart(c, item, M.own_free(cid, c, item, asked(rank or M.RANK)), M.in_places, least)
end

function M.at_most(cid, c, item, rank)
  return beyond_restart(c, item, M.own_free(cid, c, item, asked(rank)), Fetch.held_at_most, 0)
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

-- The look at what `item` takes (missing, some) with the options `opts`; `in_places(c, name, count)`: what
-- the places have of an item when `count` of it is asked for.
local function look_for(cid, c, item, opts, in_places)
  local look = { cid = cid, c = c, item = item, keep = opts.keep, carried = opts.carried }
  look.task, look.had, look.left, look.making = opts.task or asked(opts.rank or M.RANK), {}, {}, {}
  look.in_places = in_places
  return look
end

-- `look` with none of the items whose restart is open, for all of her arms but her gun's magazines
-- (module header).
local function after_restarts(look)
  if look.item ~= arms_kept.AMMO then
    for _, dead in ipairs(dead_restart.items()) do
      look.had[dead] = 0
    end
  end
  return look
end

-- What a look from what she carries alone finds in the places.
local function in_none()
  return 0
end

-- What there is of `name` for the look before anything is taken of it, `count` of it asked for.
local function had(look, name, count)
  if not look.had[name] then
    -- (of the item asked for she has none beyond what her keep counts already)
    local own = name == look.item and 0 or M.own_free(look.cid, look.c, name, look.task)
    local lacked = math.max(0, count - own)
    local in_places = look.carried and in_none or look.in_places
    look.had[name] = beyond_restart(look.c, name, own, in_places, lacked)
  end
  return look.had[name]
end

-- `count` of `item` taken from what the look `look` has left of it, the rest from its recipe's
-- ingredients; the first item with neither noted (look.lacks, look.short), and nothing asked after it.
local function take(look, item, count)
  if look.lacks then
    return
  end
  local left = look.left[item] or had(look, item, count)
  local got = math.min(count, left)
  look.left[item] = left - got
  local short = count - got
  if short <= 0 then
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
  local look = after_restarts(look_for(cid, c, item, opts, Fetch.held_in_places))
  local held = look.carried and 0 or M.in_places(c, item, count)
  local recipe = prototypes.recipe[item]
  local crafts = recipe and math.huge or 0
  for _, ingredient in ipairs(recipe and recipe.ingredients or {}) do
    if crafts > 0 then -- (one of them not there: the others are not asked for)
      crafts = math.min(crafts, math.floor(had(look, ingredient.name, 1) / ingredient.amount))
    end
  end
  return math.min(count, held + crafts * Fit.yield_of(recipe, item))
end

-- (what all the places hold is asked first: most of the time it already tells what lacks, and only of that
-- item the places are then judged, for how many)
function M.missing(cid, c, item, count, opts)
  local most = after_restarts(look_for(cid, c, item, opts, Fetch.held_at_most))
  take(most, item, count)
  local look = after_restarts(look_for(cid, c, item, opts, M.in_places))
  if most.lacks then
    local over = most.had[most.lacks] - had(look, most.lacks, count)
    return most.lacks, most.short + math.max(0, over)
  end
  take(look, item, count)
  return look.lacks, look.short
end

function M.short_of_restart(cid, c, item, crafts, opts)
  local look = look_for(cid, c, item, opts, M.in_places)
  for _, ingredient in ipairs(prototypes.recipe[item].ingredients) do
    local name, count = ingredient.name, ingredient.amount * crafts
    local short = Policy.kept(name) > 0 and count - had(look, name, count) or 0
    if short > 0 then
      return name, short
    end
  end
  return nil
end

return M

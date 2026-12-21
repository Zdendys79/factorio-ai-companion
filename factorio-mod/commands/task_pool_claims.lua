-- The claims of the short tasks ranked above a task on what she holds free (factorio-ai P25: the
-- build that closes the largest shortage comes first; P15: a broken plant is repaired before the
-- builds below it).
--
-- Why: a task's reservation holds only the items its steps place (task_pool_ledger), never the
-- plates they are crafted of, so a lower-ranked task's ensure_item step crafted the plates a
-- higher-ranked one still lacked into its own parts (factorio-ai run 0102w: the plant's repair at
-- the top rank waited for steam engines while the turrets below it used every plate she got).
-- What: `above(t, item, inv)` -- what the open tasks of `t`'s helper that rank above it (no
-- upkeep task: her upkeep ranks by its own rule), still miss part of their needs and can run now
-- (ready, its step's place in no wave: a task whose start is refused claims nothing) claim of
-- `item`: of each missing item what she holds free of it (her stock less every reservation --
-- never a task's own reserved part), and for the rest of it the ingredients of its hand recipe,
-- level by level (a steam engine: its gears and pipes, their plates) -- so a plate she holds free
-- goes to the highest-ranked short task first. A task that builds a maker of `item` (its
-- submit's "makes": a plate line) is held by no claim on it: it raises the very supply the claims
-- wait for. The claims of one helper above one rank are worked out once a tick and reservation
-- epoch (storage.claims_cache).
local u = require("commands.init")
local R = require("commands.reservations")
local priority = require("commands.priority")
local Surplus = require("commands.stock_surplus")
local targeting = require("commands.task_pool_targeting")
local wave_guard = require("commands.wave_guard")

local M = {}

-- recipe levels a claim is followed down (a bound against a recipe loop)
local MAX_DEPTH = 6

-- Whether task `t` builds a maker of `item` (its submit's "makes").
local function makes(t, item)
  for _, made in ipairs(t.makes or {}) do
    if made == item then
      return true
    end
  end
  return false
end

-- The hand recipe of `item`: its ingredients and its yield, or nil when it is no hand craft.
local function hand_recipe(item)
  local recipe = prototypes.recipe[item]
  if not (recipe and Surplus.hand_craftable(recipe)) then
    return nil
  end
  local yield = 1
  for _, product in ipairs(recipe.products) do
    if product.name == item then
      yield = product.amount or 1
      break
    end
  end
  return recipe.ingredients, yield
end

-- `count` of `item` claimed into `book.claims`: what she holds free of it (`book.left`, counted
-- down), and for the rest its hand recipe's ingredients.
local function claim(book, item, count, depth)
  local free = book.left[item]
  if free == nil then
    local cid = book.cid
    free = math.max(0, book.inv.get_item_count(item) - R.get(cid, item))
  end
  local taken = math.min(count, free)
  book.left[item] = free - taken
  book.claims[item] = (book.claims[item] or 0) + taken
  local short = count - taken
  if short <= 0 or depth >= MAX_DEPTH then
    return
  end
  local ingredients, yield = hand_recipe(item)
  if not ingredients then
    return
  end
  local crafts = math.ceil(short / yield)
  for _, ingredient in ipairs(ingredients) do
    if ingredient.type ~= "fluid" then
      claim(book, ingredient.name, ingredient.amount * crafts, depth + 1)
    end
  end
end

-- Whether task `t` can run now: ready, and the place of its step in no wave at the base (the
-- dispatch would refuse its start).
local function can_run(t)
  if not targeting.task_ready(t) then
    return false
  end
  local c = u.get_companion(t.cid)
  if not (c and c.entity and c.entity.valid) then
    return false
  end
  return wave_guard.on_way(c.entity, targeting.step_target_pos(t, t.steps[t.cursor])) == nil
end

-- Whether task `t` claims for helper `cid` above `rank` (module header).
local function claims_above(t, cid, rank)
  return t.cid == cid
    and t.status == "active"
    and t.kind ~= priority.UPKEEP_KIND
    and priority.task_rank(t) > rank
    and next(t.needs or {}) ~= nil
    and t.cursor <= #t.steps
    and can_run(t)
end

-- The claimers of helper `cid` above `rank`, the highest rank first, the older on a tie.
local function claimers(cid, rank)
  local out = {}
  for task_id, t in pairs(storage.tasks) do
    if claims_above(t, cid, rank) then
      out[#out + 1] = task_id
    end
  end
  table.sort(out, function(a, b)
    local ra, rb = priority.task_rank(storage.tasks[a]), priority.task_rank(storage.tasks[b])
    if ra ~= rb then
      return ra > rb
    end
    return a < b
  end)
  return out
end

-- Every claim of helper `cid`'s tasks above `rank` (item -> count), once a tick and reservation
-- epoch.
local function claims_of(cid, rank, inv)
  local epoch = storage.reservation_epoch or 0
  local cache = storage.claims_cache
  if not (cache and cache.tick == game.tick and cache.epoch == epoch) then
    cache = { tick = game.tick, epoch = epoch, by = {} }
    storage.claims_cache = cache
  end
  local key = cid .. ":" .. rank
  if cache.by[key] == nil then
    local book = { cid = cid, inv = inv, left = {}, claims = {} }
    for _, task_id in ipairs(claimers(cid, rank)) do
      for need, count in pairs(storage.tasks[task_id].needs) do
        claim(book, need, count, 0)
      end
    end
    cache.by[key] = book.claims
  end
  return cache.by[key]
end

-- What the short tasks ranked above task `t` claim of `item` (module header); `inv`: her main
-- inventory. 0 when `t` builds a maker of `item` or nothing above it is short.
function M.above(t, item, inv)
  if makes(t, item) then
    return 0
  end
  return claims_of(t.cid, priority.task_rank(t), inv)[item] or 0
end

return M

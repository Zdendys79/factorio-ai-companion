-- The claims of the short tasks ranked above a task on what she holds free (factorio-ai P25: the
-- build that closes the largest shortage comes first; P15: a broken plant is repaired before the
-- builds below it).
--
-- Why: a task's reservation holds only the items its steps place (task_pool_ledger), never what
-- they are crafted of -- the plates, and the pieces a build places too (a boiler's furnace and pipes) --,
-- so a lower-ranked task's gather and its reservation took what a higher-ranked one still lacked for its
-- own parts (the plant's repair at the top rank waited for steam engines while the turrets below
-- it used every plate she got).
-- What: `above(t, item, inv)` (asked by free_stock.takeable alone) -- what the open tasks of `t`'s helper
-- that rank above it (of her upkeep, which ranks by its own rule, her arms' top-ups and turret fills
-- alone: armed first, P28), still miss part of their needs and can run now (ready, its step's place in no
-- wave: a task whose start is refused claims nothing) and the parts of the build that follows it (its
-- submit's "later": the opening plant's block after its pump, P23: it never waits for them itself) claim
-- of `item`: of each missing item what she holds free of it (her stock less every reservation -- never a
-- task's own reserved part), and for the rest of it the ingredients of its hand recipe, less what its own
-- step has got of either already (task_pool_ensure_gathered: held for it, not free), level by level (a
-- steam engine: its gears and pipes, their plates) -- so a plate she holds free goes to the highest-ranked
-- short task first. An arms step's item (ensure_item `arms`: a clearing kit's, which never waits) is
-- claimed as a need, by the kit's rank as every claim (its submitter ranks it below power and the first
-- lab). So is what of her arms goes before all others (arms_kept.first_load) while its top-up waits, a few
-- plates short (upkeep_carry's book `short`) -- not while a dead item is restarted, whose plates those are
-- (dead_restart). A task that builds a maker of `item` (its submit's "makes": a plate line) is held by no
-- claim on it: it raises the very supply the claims wait for -- but not while an attack hits her surface
-- and a machine of ours still makes the item (attack_book.hot, smelt_makers.working): the turret group at
-- the wave's rank gets that plate first (P28), a dead plate's maker still goes over it. The claims
-- of one helper above one rank are worked out once a tick, reservation epoch and task given
-- (storage.claims_cache).
-- Against her upkeep (P25: the most fundamental broken production first -- a dead plate's
-- restart before topping up burners that still burn): `short_of(cid, item)` -- what her tasks
-- other than the upkeep's still miss of `item` in their required steps ahead (a dead line's
-- first furnace fuelled; a build plan's best-effort fills claim nothing), and those claimers;
-- only a task that can run now claims (as above), and only for UNMET_GIVEUP_TICKS from its
-- first claim: the pool gives up no submitted task whose needs stay unmet, it stays open until
-- its submitter ends it, and the burners are not held back without end for it. The upkeep gives no
-- coal to a burner with fuel left while it stands and yields its open top-ups to it
-- (upkeep_scan_tasks). A burner about to go dry is about to break and comes first:
-- `lend(cid, item, n, claimers)` gives it what those claimers hold (reserved, or got by
-- their waiting step) and cannot use yet -- never the one she is acting on (a restart walking to
-- its furnace keeps its coal).
local u = require("commands.init")
local task_book = require("commands.task_book")
local ledger = require("commands.task_pool_ledger")
local Free = require("commands.free_stock")
local priority = require("commands.priority")
local Surplus = require("commands.stock_surplus")
local targeting = require("commands.task_pool_targeting")
local wave_guard = require("commands.wave_guard")
local Needs = require("commands.task_pool_needs")
local Fit = require("commands.recipe_fit")
local attack_book = require("commands.attack_book")
local Makers = require("commands.smelt_makers")
local ArmsKept = require("commands.arms_kept")
local dead_restart = require("commands.dead_restart")

local M = {}

-- recipe levels a claim is followed down (a bound against a recipe loop)
local MAX_DEPTH = 6

-- Whether an attack hits the surface of `t`'s helper while a machine of ours makes `item` (module
-- header: its maker's build is held by the claims then).
local function attacked_while_made(t, item)
  local c = u.get_companion(t.cid)
  if not (c and c.entity and c.entity.valid) then
    return false
  end
  local e = c.entity
  return attack_book.hot(e.surface.index) ~= nil and Makers.working(e.force, e.surface, item)
end

-- Whether task `t` builds a maker of `item` (its submit's "makes") that counts now (module header).
local function makes(t, item)
  for _, made in ipairs(t.makes or {}) do
    if made == item then
      return not attacked_while_made(t, item)
    end
  end
  return false
end
M.makes = makes

-- The hand recipe of `item`: its ingredients and its yield, or nil when it is no hand craft.
local function hand_recipe(item)
  local recipe = prototypes.recipe[item]
  if not (recipe and Surplus.hand_craftable(recipe)) then
    return nil
  end
  return recipe.ingredients, Fit.yield_of(recipe, item)
end
M.hand_recipe = hand_recipe

-- `count` of `item` less what the claimer's own step has got of it (`book.got`, counted down).
local function still_missing(book, item, count)
  local got = math.min(count, book.got[item] or 0)
  book.got[item] = (book.got[item] or 0) - got
  return count - got
end

-- `count` of `item` claimed into `book.claims`: what she holds free of it (`book.free_of`, counted
-- down in `book.left`), and for the rest its hand recipe's ingredients; what no such recipe makes is
-- lacking (`book.lacks`).
local function claim(book, item, count, depth)
  count = still_missing(book, item, count)
  local free = book.left[item]
  if free == nil then
    free = math.max(0, book.free_of(item))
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
    book.lacks[item] = (book.lacks[item] or 0) + short
    return
  end
  local crafts = math.ceil(short / yield)
  for _, ingredient in ipairs(ingredients) do
    if ingredient.type ~= "fluid" then
      claim(book, ingredient.name, ingredient.amount * crafts, depth + 1)
    end
  end
end

-- What the `wants` ([{item = count}], the first served first) claim of what she holds free
-- (free_of(item)), item -> count: of each item itself, and for what is missing of it of its hand
-- recipe's ingredients, level by level -- the one expansion of a need into her stock (her put-aways
-- leave her ready builds' needs by it: task_pool_ready_builds). `got` (nil: none): what the step of
-- each want's task has got itself, [{item = count}] in the order of `wants`: no part of the claim. Then what
-- lacks beyond the claims of what her hands cannot make, item -> count.
function M.of_free(wants, free_of, got)
  local book = { free_of = free_of, left = {}, claims = {}, lacks = {} }
  for i, want in ipairs(wants) do
    book.got = {}
    for item, count in pairs(got and got[i] or {}) do
      book.got[item] = count
    end
    for item, count in pairs(want) do
      claim(book, item, count, 0)
    end
  end
  return book.claims, book.lacks
end

-- Whether task `t` can run now: ready, its step held by no wave or camp, and its place in no wave at the
-- base (the dispatch would refuse its start).
local function can_run(t)
  if task_book.held(t) or not targeting.task_ready(t) then
    return false
  end
  local c = u.get_companion(t.cid)
  if not (c and c.entity and c.entity.valid) then
    return false
  end
  local step = t.steps[t.cursor]
  local pos = targeting.step_target_pos(t, step)
  return wave_guard.on_way(c.entity, pos, pos and targeting.step_reach(c.entity, step), t.cid) == nil
end

-- What task `t` claims from a task ranked below it (item -> count; what its step has got of it still
-- counted: of_free takes that off, `got`): its needs, the parts of the build that follows it, and the
-- item of each arms step ahead of it (ensure_item with `arms`: it never waits for plates -- where they
-- are not there it fails at once -- so a lower task must leave them for its turn: a clearing kit's
-- turrets, magazines, armour or gun).
local function claimed(t)
  local out = {}
  for item, count in pairs(t.needs or {}) do
    out[item] = count
  end
  for item, count in pairs(t.later or {}) do
    out[item] = (out[item] or 0) + count
  end
  for i = t.cursor, #t.steps do
    local step = t.steps[i]
    if step.type == "ensure_item" and step.arms then
      out[step.item] = math.max(out[step.item] or 0, step.count) -- (a fill's insert needs the same ones)
    end
  end
  return out
end

-- What her open task `t` claims (claimed) while it can run now, false for one that cannot or claims
-- nothing: kept in `wants` by its id, one answer for every rank of the tick.
local function want_of(task_id, t, wants)
  if wants[task_id] == nil then
    local want = t.cursor <= #t.steps and claimed(t) or {}
    wants[task_id] = next(want) ~= nil and can_run(t) and want
  end
  return wants[task_id]
end

-- The claimers of helper `cid` above `rank` (priority.turn_of), the highest rank first, the older on a
-- tie; what each claims in `wants` (want_of).
local function claimers(cid, rank, wants)
  local out, turn = {}, priority.turn_of(rank)
  for task_id, t in task_book.open_of(cid) do
    if Free.build_rank(t) ~= nil and priority.turn_rank(t) > turn and want_of(task_id, t, wants) then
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

-- What of her arms goes first and waits for its plates (module header), item -> the count she is to have.
local function awaited_arms(cid, rank)
  local carry, out = (storage.upkeep or {}).carry or {}, {}
  local c = u.get_companion(cid)
  local top_up = priority.BASE.dismantle -- (an arms top-up's rank: arms_at_hand.RANK)
  if rank >= top_up or not (c and c.entity and c.entity.valid) or #dead_restart.items() > 0 then
    return out
  end
  for item in pairs((carry.short or {})[cid] or {}) do
    local lacks = ArmsKept.first_load(c, item) - ArmsKept.in_slots(c.entity, item)
    if lacks > 0 then
      out[item] = lacks
    end
  end
  return out
end

-- Every claim of helper `cid`'s tasks above `rank` (item -> count), once a tick, reservation
-- epoch and task given.
local function claims_of(cid, rank, inv)
  local epoch, given = storage.reservation_epoch or 0, storage.next_task_id
  local cache = storage.claims_cache
  if not (cache and cache.tick == game.tick and cache.epoch == epoch and cache.given == given) then
    cache = { tick = game.tick, epoch = epoch, given = given, by = {}, wants = {} }
    storage.claims_cache = cache
  end
  local key = cid .. ":" .. rank
  if cache.by[key] == nil then
    local wants, got = { awaited_arms(cid, rank) }, { {} }
    for i, task_id in ipairs(claimers(cid, rank, cache.wants)) do
      wants[i + 1] = cache.wants[task_id]
      got[i + 1] = storage.tasks[task_id].gathered or {}
    end
    cache.by[key] = M.of_free(wants, function(item)
      return (Free.balance(cid, item, inv.get_item_count(item)))
    end, got)
  end
  return cache.by[key]
end

-- What her open task `t` claims of `item` against her upkeep (module header): what
-- its required steps ahead still miss, while it can run now and its claim is younger than
-- UNMET_GIVEUP_TICKS (t.claim_since[item]: the tick it was first claimed, cleared once
-- nothing is missing); 0 otherwise.
local function upkeep_claim(t, item)
  if t.kind == priority.UPKEEP_KIND then
    return 0
  end
  local missing = ledger.required_missing(t, item)
  if missing <= 0 then
    if t.claim_since then
      t.claim_since[item] = nil
    end
    return 0
  end
  if t.cursor > #t.steps or not can_run(t) then
    return 0
  end
  t.claim_since = t.claim_since or {}
  t.claim_since[item] = t.claim_since[item] or game.tick
  if game.tick - t.claim_since[item] >= Needs.UNMET_GIVEUP_TICKS then
    return 0
  end
  return missing
end

-- What helper `cid`'s tasks other than the upkeep's claim of `item` (module header), and the
-- claimers [{task_id, missing}], the lowest rank first, the newer on a tie (the last to be
-- served lends first) -- worked out once a scan, the claimers handed to lend.
function M.short_of(cid, item)
  local out, total = {}, 0
  for task_id, t in task_book.open_of(cid) do
    local missing = upkeep_claim(t, item)
    if missing > 0 then
      out[#out + 1] = { task_id = task_id, missing = missing }
      total = total + missing
    end
  end
  table.sort(out, function(a, b)
    local ra = priority.task_rank(storage.tasks[a.task_id])
    local rb = priority.task_rank(storage.tasks[b.task_id])
    if ra ~= rb then
      return ra < rb
    end
    return a.task_id > b.task_id
  end)
  return total, out
end

-- Whether task `t` is past its gather of `item`: an ensure_item step of it lies behind its
-- cursor (what it holds of it was gathered for its next steps, not to be lent).
local function gathered(t, item)
  for i = 1, math.min(t.cursor - 1, #t.steps) do
    local step = t.steps[i]
    if step.type == "ensure_item" and step.item == item then
      return true
    end
  end
  return false
end

-- Whether helper `cid`'s task `task_id` may lend `item` (lend's rule).
local function may_lend(cid, task_id, item, at_gather)
  local t = storage.tasks[task_id]
  if not t or gathered(t, item) then
    return false
  end
  local active = storage.active_step and storage.active_step[cid]
  local acting = active and active.task_id == task_id
  return not acting or at_gather and (t.steps[t.cursor] or {}).type == "ensure_item"
end

-- How many of `item` lend gives at the most.
function M.lendable(cid, item, short, at_gather)
  local total = 0
  for _, claimer in ipairs(short or {}) do
    if may_lend(cid, claimer.task_id, item, at_gather) then
      total = total + Free.own_of(storage.tasks[claimer.task_id], item)
    end
  end
  return total
end

-- Up to `n` of `item` the claimers `short` (short_of's) of helper `cid` hold as their own given back to
-- her free stock for a burner about to go dry (module header) or an empty turret (upkeep_turret_lend) -- the
-- task she is acting on (`at_gather`: but in a gather of its own, which counts anew what it has) and
-- a task past its gather of the item (a restart waiting for its turn keeps its coal) excepted;
-- each owes it again as its need. Returns how many.
function M.lend(cid, item, n, short, at_gather)
  local lent = 0
  for _, claimer in ipairs(short or {}) do
    if lent >= n then
      break
    end
    if may_lend(cid, claimer.task_id, item, at_gather) then
      lent = lent + ledger.unreserve(storage.tasks[claimer.task_id], item, n - lent)
    end
  end
  return lent
end

-- What the short tasks ranked above task `t` claim of `item` (module header); `inv`: her main
-- inventory. 0 when `t` builds a maker of `item` or nothing above it is short.
function M.above(t, item, inv)
  if makes(t, item) then
    return 0
  end
  return claims_of(t.cid, priority.task_rank(t), inv)[item] or 0
end
Free.know_claims(M.above)

return M

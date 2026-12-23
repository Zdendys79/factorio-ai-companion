-- AI Companion -- task pool ensure_item procurement engine (2026-07-19 size-refactor
-- split out of task_pool.lua). This is the fully self-contained piece of that file:
-- recipe resolution, fetching from the stores, and the recursive gather/craft/chop
-- resolution loop for a single "ensure_item" step's ctx.ensure_stack. Zero calls to/from
-- the step-handler cluster or the scheduler tick, which both stay in task_pool.lua,
-- which requires this module and calls into it for start_ensure_item_action below.

local R = require("commands.reservations")
local Hold = require("commands.controller_hold")
local Gathered = require("commands.task_pool_ensure_gathered")
local wood_pick = require("commands.task_pool_wood_pick")
local queues = require("commands.queues")
local fetch = require("commands.task_pool_fetch")
local Stores = require("commands.supply_stores")
local Policy = require("commands.hand_craft_policy")
local Waits = require("commands.task_pool_ensure_waits")
local Surplus = require("commands.stock_surplus")
local Claims = require("commands.task_pool_claims")
local ArmsKept = require("commands.arms_kept")
local Makers = require("commands.smelt_makers")
local Fit = require("commands.recipe_fit")

local M = {}

-- ensure_item (2026-07-17, Zdendys's own architecture correction: procurement was
-- kept OUT of this module by the ORIGINAL v1 task-pool design, back when neither
-- recipe resolution nor a hand-craftable check existed anywhere in this repo --
-- both now do (resolve_recipe below, stock_surplus.hand_craftable, mirroring
-- companion.py's get_recipe_ingredients; queues.start_gather/start_craft), so
-- there is no longer a reason to keep this Python's job). Recursively resolves
-- missing INGREDIENTS first (bottom-up, exactly like ColdStartOpening.ensure_item,
-- spatial_demo.py) via an explicit stack in ctx.ensure_stack, ending with the recipe
-- tree (an item already on the stack below is a recipe loop and fails; no depth cap)
-- -- a raw/minable resource (no recipe) is gathered via the
-- existing gather_queues machinery, a non-hand-craftable recipe (smelting) fails
-- fast instead of wasting a doomed start_craft attempt, and wood (no
-- gather()-compatible resource-tile path -- trees are type="tree", not
-- type="resource") is chopped via its own small bounded walk+mine sub-state.
-- Should normally be the FIRST step of a task whose later place/fuel steps
-- consume the same item, so the whole task is self-sufficient once submitted.
-- the trees a step's chop may fell beyond those its wood need asks for (tree_wood: a tree's
-- wood read from its prototype), a bound on a step that never gets enough
local WOOD_CHOP_SPARE_TREES = 10
-- The gathers of a raw item one step starts at most: a scarce or partly unreachable patch must
-- end in a failure, not in gathers started for ever (like the chop's WOOD_CHOP_SPARE_TREES).
local ENSURE_ITEM_GATHER_MAX_ATTEMPTS = 5
-- the start of a no_mine step's failure when it would have to mine (the controller's
-- cue to mine itself -- CompanionAPI.ensure_raw; with no_mine "never" nobody mines)
local NO_MINE_REASON = "would mine "
M.NO_MINE_REASON = NO_MINE_REASON
-- the start of a stock step's failure where it would have to mine, await a furnace, craft past
-- the hand-craft policy or use an ingredient that is no surplus (the option `stock`:
-- upkeep_carry's top-up of her own stock; stock_surplus)
M.STOCK_REASON = "stock: none taken of "
-- an arms step's failure where it would wait (option `arms`: task_pool_ensure_step.act)
M.ARMS_REASON = "arms: no wait for "
-- the start of a step's failure where it would wait for a smelt no machine of ours makes now
-- (smelt_makers.working)
M.NO_MAKER_REASON = "no maker of "
-- the start of a step's failure where it found no store and a drill of it stands
-- (task_pool_ensure_waits)
M.DRILL_WAIT_REASON = Waits.DRILL_WAIT_REASON
-- How long a step waits for a running furnace to make a smelted item no place holds: she never
-- smelts (furnaces do, factorio-ai P3), and a fuelled furnace makes far more than a small craft
-- needs within it; bounded, then the failure.
local SMELT_WAIT_TICKS = 14400
-- Real Factorio recipe data for `item`, or nil if `item` has no recipe at all
-- (every raw/minable resource -- ore, coal, stone, wood -- has zero recipe
-- ingredients; nil means "raw resource, gather it, don't craft it"). Mirrors
-- companion.py's get_recipe_ingredients EXACTLY -- same prototypes.recipe[item]
-- access path (NOT game.recipe_prototypes, confirmed via that method's own
-- docstring/ground-truth citation not to exist in Factorio 2.0) -- just native
-- Lua instead of a JSON round-trip over RCON, since this now runs INSIDE the mod.
local function resolve_recipe(item)
  local r = prototypes.recipe[item]
  if not r then
    return nil
  end
  local ingredients = {}
  for _, x in ipairs(r.ingredients) do
    ingredients[#ingredients + 1] = { name = x.name, amount = x.amount }
  end
  return {
    ingredients = ingredients,
    yield = Fit.yield_of(r, item),
    hand_craftable = Surplus.hand_craftable(r),
  }
end

-- The need's shortfall taken from the places holding it (task_pool_fetch): "fetch" (a
-- walk set up), "satisfied" or "push" (something taken: judged again next pass), "far"
-- (far_ok: so small and its place so far that she crafts it -- hand_craft_policy.is_far),
-- nil (no place gave any).
local function from_places(c, t, need, held, far_ok)
  local fetched, got = fetch.start(c, t, need.item, need.count - held(need.item), far_ok)
  if fetched == "fetch" or fetched == "far" then
    return fetched
  end
  if fetched == "taken" and got > 0 then
    if held(need.item) >= need.count then
      return "satisfied"
    end
    return "push" -- (the rest from the next place: judged again next tick)
  end
  return nil
end

-- held(item) for the need at the top of the stack: what she holds of it less what OTHER
-- tasks have reserved and what another build's fetched stock holds -- a build ranked at or above
-- this task's: a lower one's yields (controller_hold.held_stock,
-- the task's own build's stock -- t.stock_owners, named by its submit -- left out: a build
-- short of its stock keeps what it gathered for its next try, factorio-ai build_stock_ops)
-- and what the short tasks ranked above it claim (task_pool_claims: the plates of the top-ranked
-- build go to it first) -- theirs is not this task's (review: an upkeep task's reserved coal
-- made a build's "ensure coal" pass, and its fuel step then never got ready until the
-- 6000-tick give-up); used by every check of start_ensure_item_action (the raw gather's
-- deficit, the smelt pull, the craft's ingredients -- a second review: the first fix
-- covered only this first check). An until_queued need counts its item in her crafting queue.
local function held_counter(c, inv, t, need)
  local queued = need.until_queued and queues.queued_of(c, need.item) or 0
  return function(item)
    -- raw (the step's option -- the upkeep's getting material): the item counts as all
    -- she holds of it (review: reservations made while she mined moved the target, and
    -- she mined far more than asked)
    if need.raw and item == need.item then
      return inv.get_item_count(item)
    end
    -- this task's own part of storage.reserved: its reservation less what its steps
    -- used up already (ledger.consume took that out of storage.reserved), and what its
    -- step gathered (task_pool_ensure_gathered)
    local others = R.get(t.cid, item) - R.own_unused(t, item) - Gathered.own(t, item)
    local free = inv.get_item_count(item)
      - math.max(0, others)
      - Hold.held_stock(t.cid, item, t.stock_owners, t.priority)
      - Claims.above(t, item, inv)
    if item == need.item then
      free = free + queued
    end
    -- (her own arms are no build's: arms_kept.givable -- an arms step list's own count them)
    return free > 0 and ArmsKept.givable(c, item, free, t.steps) or free
  end
end

-- The wood need: from the stores first, else a tree chopped -- the nearest first, as many
-- trees as the need asks for at the step's first chop (tree_wood) and WOOD_CHOP_SPARE_TREES
-- more at most; the step's own deadline (task_pool_ensure_step.timed_out) bounds it in time.
-- @return string|nil kind, string|nil err (start_ensure_item_action's)
local function ensure_wood(c, t, need, held)
  if not need.no_pull then
    -- (Zdendys 2026-11-09: wood first from the stores -- the supply chests --, only then
    -- chopping)
    local kind = from_places(c, t, need, held)
    if kind then
      return kind
    end
  end
  -- Wood has NO gather()-compatible resource-tile path (trees are type="tree",
  -- not type="resource" -- mirrors _chop_wood's own docstring in spatial_demo.py,
  -- factorio-ai repo, for the full "gather('wood',...) always returns 0" root
  -- cause this mirrors). Tracks its OWN small exclude set (t.ctx.wood_tried) so
  -- a tree that fails to reach isn't picked again -- same "no exclude" bug class
  -- already fixed once for _chop_wood itself (2026-07-17), applied here from the
  -- start rather than needing a second live-caught fix.
  t.ctx.wood_tried = t.ctx.wood_tried or {}
  t.ctx.wood_chop_count = t.ctx.wood_chop_count or 0
  if t.ctx.wood_chop_max and t.ctx.wood_chop_count >= t.ctx.wood_chop_max then
    return nil, "could not chop enough wood after " .. t.ctx.wood_chop_count .. " trees"
  end
  local best = wood_pick.nearest_tree(c, t)
  if not best then
    return nil, "no reachable tree found for wood"
  end
  if not t.ctx.wood_chop_max then
    local deficit = math.max(1, need.count - held(need.item))
    t.ctx.wood_chop_max = math.ceil(deficit / wood_pick.tree_wood(best)) + WOOD_CHOP_SPARE_TREES
  end
  t.ctx.wood_target = { x = best.position.x, y = best.position.y }
  return "chop"
end

-- A raw material no store gives now (see raw_from_stores; `barred`: the refusal when every
-- store holding it lies beyond a seen nest): what to return, or nil, nil when she is to mine it
-- by hand.
-- @return string|nil kind, string|nil err
local function raw_without_store(c, cid, t, need, deficit, barred)
  -- (stock: her own stock's top-up -- upkeep_carry -- takes a raw material from the stores
  -- alone: never mined, no drill awaited, no shortage reported; P3: by hand she mines only what
  -- a task needs, never to stock her inventory)
  if need.stock then
    return nil, barred or (M.STOCK_REASON .. need.item .. " (no store holds it)")
  end
  if Stores.can_be_had(cid, c, need.item) then
    -- (no_wait: a pick from what the stores hold now, never a wait for the drills -- the
    -- controller's coal rescue: its upkeep burns the coal the drills bring meanwhile, and
    -- the controller builds more drills instead)
    if need.no_wait then
      Stores.report(cid, need.item, deficit)
      return nil,
        Waits.DRILL_WAIT_REASON .. need.item .. " holds it now; no_wait: a pick only, the drills not awaited"
    end
    return Waits.raw_drill_wait(cid, t, need, deficit)
  end
  if barred then
    return nil, barred
  end
  -- (no_mine: the controller mines itself while no drill of it can be had -- its
  -- own patch choice, e.g. away from its drills' ore; the step only fetches; "never":
  -- the furnace feed's, nobody mines -- the shortage reported as not mined)
  if need.no_mine then
    -- (the controller's hand mining is a shortage too -- review: it was unseen)
    Stores.report(cid, need.item, deficit, need.no_mine ~= "never")
    return nil, NO_MINE_REASON .. need.item .. " (no store holds it, no drill of it " .. "with a chest)"
  end
  Stores.report(cid, need.item, deficit, true)
  return nil, nil
end

-- A raw material from the stores (see ensure_raw): what to return, or nil, nil when she
-- is to mine it by hand.
-- @return string|nil kind, string|nil err
local function raw_from_stores(c, cid, t, need, held, inv, deficit)
  -- (no room for it: no store search -- review: a full inventory was reported as a
  -- supply shortage and a coal pair built for it)
  if inv.get_insertable_count(need.item) <= 0 then
    return nil, "no room in her inventory for " .. need.item
  end
  t.ctx.raw_wait_deadline = t.ctx.raw_wait_deadline or {}
  -- (her walks to the stores missed, no path: given up now, not by trying store after store
  -- until the task's deadline -- task_pool_fetch.no_path)
  local no_path = fetch.no_path(t)
  if no_path then
    log("[ai-companion] ensure_item: " .. no_path .. " -- the fetch is given up")
    return nil, no_path
  end
  local fetched, got = fetch.start(c, t, need.item, deficit)
  -- (every store holding it beyond a seen nest: as no store -- the safe drills' wait goes on as
  -- without it; where the step would fail or mine by hand instead, the refusal is its failure: a
  -- step a fight held)
  local barred = fetched == "barred" and got or nil
  -- (only a take starts the wait anew -- here, or a fetch walk's, task_pool_fetch.poll:
  -- review, a walk to an unreachable chest that reset it kept the wait for ever)
  if fetched == "fetch" then
    return "fetch"
  end
  if fetched == "taken" and got > 0 then
    t.ctx.raw_wait_deadline[need.item] = nil
    if held(need.item) >= need.count then
      return "satisfied"
    end
    return "push" -- (the rest from the next place: judged again next tick)
  end
  return raw_without_store(c, cid, t, need, deficit, barred)
end

-- A raw/minable resource (ore/coal/stone, no recipe): from the stores, else gathered.
-- Raw/minable resource (ore/coal/stone) -- delegate to the existing gather
-- queue. from_task_pool=true bypasses start_gather's own active_step busy-
-- guard (see that function's own docstring, queues.lua): WE are the
-- active_step holder calling it here, not an external caller trying to
-- steal the companion mid-task.
--
-- Bounded attempts (2026-07-17, independent-review-caught HIGH finding):
-- a single start_gather call already retries internally within its own
-- lifetime (tick_gather_queues' own "find" state re-blacklists and retries
-- nearby patches before reporting "done"), but nothing previously bounded
-- the OUTER loop of re-issuing a FRESH start_gather call if one full cycle
-- still left a shortfall -- a genuinely scarce/partially-unreachable patch
-- (a real, previously-observed scenario for coal specifically) would retry
-- forever with no failure signal. Counts per item, per ensure step (cleared when the
-- step ends, 0.16.187), so a step needing several DIFFERENT raw resources tracks
-- each independently.
-- @return string|nil kind, string|nil err
local function ensure_raw(c, cid, t, need, held, inv)
  local deficit = need.count - held(need.item)
  -- Zdendys 2026-11-09 (factorio-ai docs/no_hand_mining.md): from the stores first --
  -- the nearest place holding it she may take from, a drill's chest too
  -- (task_pool_fetch: within her reach at once, farther by a walk; the old 5-tile pull
  -- watched her hand-mine stone beside a full 800-stone chest farther off); with none
  -- and a drill of it to be had (commands/supply_stores.lua) she mines nothing: the
  -- shortage is reported for the controller and she waits (task_pool_ensure_waits) for its
  -- drills, then the step fails. Only while no drill of it can be had she mines it by
  -- hand (that shortage is reported too). no_pull (the step's option -- the upkeep's
  -- getting material, which chose mining after its own store search) skips both.
  if not need.no_pull then
    local kind, err = raw_from_stores(c, cid, t, need, held, inv, deficit)
    if kind or err then
      return kind, err
    end
  end
  t.ctx.gather_attempts = t.ctx.gather_attempts or {}
  t.ctx.gather_attempts[need.item] = (t.ctx.gather_attempts[need.item] or 0) + 1
  if t.ctx.gather_attempts[need.item] > ENSURE_ITEM_GATHER_MAX_ATTEMPTS then
    -- (the last search's own reason when it found no usable tile -- every tile in a danger,
    -- near a spawner, built on --, else the tiles were reached but gave too little)
    return nil,
      "could not gather enough "
        .. need.item
        .. " after "
        .. ENSURE_ITEM_GATHER_MAX_ATTEMPTS
        .. " attempts ("
        .. (t.ctx.gather_none_why or "the tiles reached gave too little")
        .. ")"
  end
  -- (what is hand-mined, for which task: the log that tells a hand mining beside a working
  -- production what asked for it)
  log(
    "[ai-companion] [HANDMINE] "
      .. deficit
      .. " "
      .. need.item
      .. " for a "
      .. tostring(t.kind)
      .. " task (attempt "
      .. t.ctx.gather_attempts[need.item]
      .. "): no "
      .. "store holds it and no drill of it with a chest stands"
  )
  local r = queues.start_gather(cid, need.item, deficit, nil, true)
  if r.error then
    return nil, r.error
  end
  return "gather"
end

-- An item whose recipe is not hand-craftable (a smelted one): from places, else the
-- smelt wait, then the failure.
-- The companion itself NEVER attempts to smelt (2026-07-16 adversarial-review
-- finding, still correct) -- a smelting recipe (iron-plate/copper-plate/...)
-- has ingredients but the character can never craft it directly no matter how
-- many ingredients it holds; attempting start_craft would just fail with
-- "Missing ingredients" via get_craftable_count, a misleadingly generic error
-- for a call that could NEVER have succeeded.
--
-- WAIT first, though (2026-07-27, see SMELT_WAIT_TICKS's own docstring above):
-- an already-built, already-fueled furnace keeps smelting independently of
-- this task, so a short bounded wait gives it a real chance to top up the
-- stock before giving up outright. Tracks its own per-item deadline (t.ctx.
-- smelt_wait_deadline), set ONCE the first time this need is seen, so retries
-- share the SAME deadline instead of each resetting a fresh window.
--
-- FETCH from places first, at every pass of the wait (factorio-ai
-- docs/mod_upkeep_supply.md D, task_pool_fetch.lua): the nearest machine
-- output or chest holding it that no inserter picks from -- within her reach at
-- once, farther by a walk (a furnace stuck at "full_output" with a stack of the
-- product makes nothing more by itself -- 2026-07-27, live: a need failed so
-- with 100 plates two tiles away; the earlier 5-tile pull took from any output,
-- a plate row's too). The wait below only while no place holds it.
-- @return string|nil kind, string|nil err
local function ensure_smelted(c, t, need, held)
  -- (no_pull: the step takes nothing from places -- the upkeep's getting material)
  if not need.no_pull then
    local kind = from_places(c, t, need, held)
    if kind then
      return kind
    end
  end
  -- (stock: her own stock's top-up awaits no furnace -- the wait would hold her for a part made
  -- ahead, P8)
  if need.stock then
    return nil, M.STOCK_REASON .. need.item .. " (no place holds it; no furnace awaited)"
  end
  -- (arms: any wait of it fails at once with its shortfall named -- task_pool_ensure_step.act --,
  -- a message its controller reads)
  if not need.arms and not Makers.working(c.entity.force, c.entity.surface, need.item) then
    return nil, M.NO_MAKER_REASON .. need.item .. ": no place holds it and no machine of ours makes it now"
  end
  t.ctx.smelt_wait_deadline = t.ctx.smelt_wait_deadline or {}
  local deadline = t.ctx.smelt_wait_deadline[need.item]
  if not deadline then
    deadline = game.tick + SMELT_WAIT_TICKS
    t.ctx.smelt_wait_deadline[need.item] = deadline
  end
  if game.tick < deadline then
    return "wait"
  end
  return nil,
    need.item
      .. " recipe is not hand-craftable and no furnace produced "
      .. "enough within "
      .. SMELT_WAIT_TICKS
      .. " ticks (needs a real machine, e.g. smelting)"
end

-- Whether what she holds free makes the shortfall's crafts at once (its direct
-- ingredients less other tasks' reservations).
local function crafts_at_hand(need, held, recipe)
  local crafts = math.ceil((need.count - held(need.item)) / recipe.yield)
  for _, ing in ipairs(recipe.ingredients) do
    if held(ing.name) < ing.amount * crafts then
      return false
    end
  end
  return true
end

-- A hand-craftable item from the places holding it (see ensure_crafted): the kind to
-- return, or nil to craft it (need.far set when a far place's pieces are crafted on the
-- spot).
local function craft_from_places(c, t, need, held, recipe, why)
  local kind = from_places(c, t, need, held, why ~= "free")
  -- (far only when what she holds free makes it at once -- its direct ingredients less
  -- other tasks' reservations: no walk for them either)
  if kind == "far" and crafts_at_hand(need, held, recipe) then
    need.far = true
    return nil
  end
  if kind == "far" then
    return from_places(c, t, need, held, false)
  end
  return kind
end

-- Whether the craft of a stock need (the option `stock`) is refused: a top-up of her own stock is
-- no need -- only a product the rule leaves free is crafted for it, never one whose production
-- stands or is built first, nor a far piece (hand_craft_policy, P3). `why`: the policy's reason.
local function stock_refused(need, why)
  return need.stock and (why ~= "free" or need.far) or false
end

-- The first ingredient of `craft_count` crafts she holds too little of, as the need to push (the
-- need's `arms`, `no_mine` and `carried` -- nothing from places -- carried down: a step that may
-- not mine its item mines none of its ingredients either), or nil when she holds them all.
local function short_ingredient(held, recipe, craft_count, need)
  for _, ing in ipairs(recipe.ingredients) do
    local needed_amount = craft_count * ing.amount
    if held(ing.name) < needed_amount then
      return {
        item = ing.name,
        count = needed_amount,
        arms = need.arms,
        no_mine = need.no_mine,
        no_pull = need.carried,
        carried = need.carried,
      }
    end
  end
  return nil
end

-- The crafts to start and the deeper need to push first (a short ingredient); a stock need's by
-- her surplus (stock_surplus.plan): "satisfied" once it made some and its surplus makes no more,
-- the failure when it makes none. Returns crafts, push, kind, err.
local function plan_craft(c, cid, need, held, recipe, craft_count)
  if not need.stock then
    return craft_count, short_ingredient(held, recipe, craft_count, need)
  end
  local crafts, push = Surplus.plan(cid, c, need, held, recipe, craft_count)
  if crafts > 0 or push then
    return crafts, push
  end
  if need.crafted then
    return 0, nil, "satisfied"
  end
  return 0, nil, nil, M.STOCK_REASON .. need.item .. " (her surplus of its ingredients makes none)"
end

-- The booking of a craft's ingredients (need.quiet) from the craft's own booking `why`.
-- (a far piece's ingredients: crafted on the spot too, booked with no shelf)
local function quiet_of(why)
  return (why == "far" or why == "far-part") and "far-part" or nil
end

-- The crafts of `need` started -- for the shortfall only and no more than her room takes (a
-- craft whose result does not fit stands still in her queue) -- or a short ingredient pushed
-- first (plan_craft); the craft booked by the policy's `why` (hand_craft_policy.note).
local function start_crafts(c, cid, t, need, held, inv, recipe, why)
  local quiet = quiet_of(why)
  local craft_count = math.ceil((need.count - held(need.item)) / recipe.yield)
  if craft_count < 1 then
    return "satisfied" -- (what she holds covers the need now: no craft of none is started)
  end
  local fits = math.floor(inv.get_insertable_count(need.item) / recipe.yield)
  craft_count = math.min(craft_count, math.max(1, fits))
  local crafts, push, kind, err = plan_craft(c, cid, need, held, recipe, craft_count)
  if kind or err then
    return kind, err
  end
  if push then
    push.quiet = quiet
    t.ctx.ensure_stack[#t.ctx.ensure_stack + 1] = push
    return "push"
  end
  local r = queues.start_craft(cid, need.item, crafts)
  if r.error then
    return nil, r.error
  end
  need.crafted = true
  Policy.note(need.item, r.target * recipe.yield, why)
  return "craft"
end

-- A hand-craftable item: from the places holding it first, else crafted (a short
-- ingredient pushed as a deeper need first).
-- A hand-craftable item is taken from the places holding it first -- a production's
-- store chest (the mall row's pick points), any free chest or machine output
-- (task_pool_fetch) -- and only what they cannot give is crafted (factorio-ai game
-- rules 6, 69: from automation on hand crafting is cut down as far as it goes; docs/
-- production_for_every_item.md, phase 3). After automation a few pieces whose nearest
-- place lies far are crafted on the spot (need.far), and a craft that makes up a
-- production's shortfall is booked for Python (hand_craft_policy.note). need.quiet:
-- "far-part" -- the ingredients of a far piece (booked nowhere).
-- no_pull: the step takes nothing from places.
-- @return string|nil kind, string|nil err
local function ensure_crafted(c, cid, t, need, held, inv, recipe)
  if inv.get_insertable_count(need.item) <= 0 then
    return Waits.room_wait(t, need)
  end
  if t.ctx.room_wait_deadline then
    t.ctx.room_wait_deadline[need.item] = nil
  end
  -- (need.quiet holds only "far-part": the rule's verdicts are judged afresh -- Python may
  -- tell new ones during a long step)
  local why = need.quiet or Policy.reason(need.item)
  if not need.no_pull and not need.far then
    local kind = craft_from_places(c, t, need, held, recipe, why)
    if kind then
      return kind
    end
  end
  -- (from the places only: no hand craft of it now -- but her arms' own keep, bounded by it,
  -- need.keep: the carry upkeep's top-up, P28)
  if why == "waits" and not need.keep then
    return nil, Policy.refusal(need.item)
  end
  if stock_refused(need, why) then
    return nil, M.STOCK_REASON .. need.item .. " (no place holds it and hand crafting is limited)"
  end
  if need.far and why == nil then
    why = "far"
  end
  -- (a recipe her force has not unlocked cannot be crafted -- get_craftable_count counts
  -- only the ingredients, begin_crafting then makes nothing and the step would ask again
  -- for ever: in 2.1 even copper-cable starts locked)
  local unlocked = c.entity.force.recipes[need.item]
  if not (unlocked and unlocked.enabled) then
    return nil, "ensure_item: the " .. need.item .. " recipe is not unlocked yet and no " .. "place holds it"
  end
  return start_crafts(c, cid, t, need, held, inv, recipe, why)
end

-- Starts exactly ONE concrete action toward satisfying the need at the TOP of
-- t.ctx.ensure_stack (item=, count=) for companion c/cid. Returns a `kind`
-- string describing what was started ("gather"|"craft"|"chop"|"push"|"satisfied")
-- plus an error string on genuine failure (kind=nil). "push" means a NEW, deeper
-- need (a short ingredient) was pushed onto the stack -- no queue was started
-- this cycle, the caller should look at the stack again next "acting" pass.
-- "satisfied" means the top-of-stack need is ALREADY met (checked fresh here,
-- not assumed) -- pop it and reassess without starting anything. "fetch": a walk to
-- a place holding the item was set up (task_pool_fetch.begin_walk);
-- "wait": a furnace may still make it (the smelt wait), or a drill of a raw material
-- (no store holds it, no hand mining: the raw wait) -- reassess next pass.
function M.start_ensure_item_action(c, cid, t)
  local stack = t.ctx.ensure_stack
  local need = stack[#stack]
  if type(need.item) ~= "string" or type(need.count) ~= "number" then
    -- Input validation (2026-07-17, independent-review-caught LOW finding):
    -- mirrors run_set_position's own explicit guard -- a caller bug omitting
    -- item/count would otherwise crash on the get_item_count() call below,
    -- silently swallowed tick after tick by guard_tick's pcall (this file's own
    -- documented failure mode elsewhere) instead of failing this ONE task
    -- cleanly with a clear diagnostic.
    return nil, "ensure_item: step.item (string) and step.count (number) required"
  end
  local inv = c.entity.get_main_inventory()
  local held = held_counter(c, inv, t, need)
  if held(need.item) >= need.count then
    -- (a build shortage it reported is over -- review: it stayed listed KEEP_TICKS; its
    -- own wait first, so that it does not count as one still waiting)
    if t.ctx.raw_wait_deadline then
      t.ctx.raw_wait_deadline[need.item] = nil
    end
    if t.ctx.room_wait_deadline then
      t.ctx.room_wait_deadline[need.item] = nil
    end
    Stores.clear(cid, need.item)
    return "satisfied"
  end
  for i = 1, #stack - 1 do
    if stack[i].item == need.item then
      return nil, "ensure_item: a recipe loop through " .. need.item
    end
  end
  if need.item == "wood" then
    return ensure_wood(c, t, need, held)
  end
  local recipe = resolve_recipe(need.item)
  if not recipe then
    return ensure_raw(c, cid, t, need, held, inv)
  end
  if not recipe.hand_craftable then
    return ensure_smelted(c, t, need, held)
  end
  return ensure_crafted(c, cid, t, need, held, inv, recipe)
end

return M

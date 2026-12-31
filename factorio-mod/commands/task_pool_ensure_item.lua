-- AI Companion -- the task pool's ensure_item engine: recipe resolution, fetching from the stores
-- and the recursive gather / craft / chop resolution of one step's ctx.ensure_stack
-- (start_ensure_item_action, called by task_pool_ensure_step.lua).

local wood_pick = require("commands.task_pool_wood_pick")
local queues = require("commands.queues")
local fetch = require("commands.task_pool_fetch")
local Stores = require("commands.supply_stores")
local Policy = require("commands.hand_craft_policy")
local Waits = require("commands.task_pool_ensure_waits")
local Surplus = require("commands.stock_surplus")
local Makers = require("commands.smelt_makers")
local Fit = require("commands.recipe_fit")
local Gathered = require("commands.task_pool_ensure_gathered")
local LeftCraft = require("commands.task_pool_left_craft")
local step_cause = require("commands.step_cause")
local AtHand = require("commands.arms_at_hand")
local Held = require("commands.task_pool_ensure_held")

local M = {}

-- A stock's top-up of `item` ended for `why` (Gathered.top_up_over), told in the words of a stock or in
-- `other` of its own.
local function top_up_over(t, item, why, other, cause)
  return Gathered.top_up_over(t, item, other or (M.STOCK_REASON .. item .. " (" .. why .. ")"), cause)
end

-- Why: a task whose first steps get what its later ones place, feed or load needs nobody to gather for it.
-- What: the missing ingredients of an item first, down its recipe tree (ctx.ensure_stack: the needs still
-- open, the deepest on top; an item already below it is a recipe loop and fails): a raw resource taken or
-- gathered, a smelted item taken or awaited from a furnace, wood chopped, the rest crafted.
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
-- a step's failure where it would wait and may not (task_pool_ensure_step.act): an arms step's (option
-- `arms`), and that of the fuel of a dark base (option `at_once`: upkeep_dark_fuel then picks another)
M.ARMS_REASON = "arms: no wait for "
M.AT_ONCE_REASON = "wanted at once: no wait for "
-- the start of a step's failure where it would wait for a smelt no machine of ours makes now
-- (smelt_makers.working)
M.NO_MAKER_REASON = "no maker of "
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

-- Why: what ends a fight's hold of a store -- the turrets and magazines against that very camp -- may not
-- wait for that store. What: whether the shortfall of the need is made by hand, down its recipes, of what she
-- carries.
local function does_without(c, t, need, held)
  local short, opts = need.count - held(need.item), { carried = true, keep = need.keep, task = t }
  return AtHand.missing(t.cid, c, need.item, short, opts) == nil
end

-- The need's shortfall taken from the places holding it (task_pool_fetch): "fetch" (a
-- walk set up), "satisfied" or "push" (something taken: judged again next pass), "far"
-- (far_ok: so small and its place so far that she crafts it -- hand_craft_policy.is_far),
-- nil (no place gave any, or a fight bars the walk to the only one and what she carries makes the item:
-- does_without).
local function from_places(c, t, need, held, far_ok)
  local fetched, got = fetch.start(c, t, need.item, need.count - held(need.item), far_ok)
  if fetched == "fetch" and t.ctx.fetch.barred and does_without(c, t, need, held) then
    t.ctx.fetch = nil
    return nil
  end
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
  local best, no_tree = wood_pick.nearest_tree(c, t)
  if not best then
    return nil, no_tree
  end
  if not t.ctx.wood_chop_max then
    local deficit = math.max(1, need.count - held(need.item))
    t.ctx.wood_chop_max = math.ceil(deficit / wood_pick.tree_wood(best)) + WOOD_CHOP_SPARE_TREES
  end
  t.ctx.wood_target = { x = best.position.x, y = best.position.y }
  return "chop"
end

-- A raw material no store gives now (see raw_from_stores; `barred`, `cause`: the refusal when every
-- store holding it lies beyond a seen nest, step_cause.lua): what to return, or nil, nil when she is to
-- mine it by hand.
-- @return string|nil kind, string|nil err, table|nil cause
local function raw_without_store(c, cid, t, need, deficit, barred, cause)
  -- (stock: her own stock's top-up -- upkeep_carry -- takes a raw material from the stores
  -- alone: never mined, no drill awaited, no shortage reported; P3: by hand she mines only what
  -- a task needs, never to stock her inventory)
  if need.stock then
    return top_up_over(t, need.item, "no store holds it", barred, cause)
  end
  if Stores.can_be_had(cid, c, need.item) then
    return Waits.raw_drill_wait(cid, t, need, deficit)
  end
  if barred then
    return nil, barred, cause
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
-- @return string|nil kind, string|nil err, table|nil cause
local function raw_from_stores(c, cid, t, need, held, deficit)
  t.ctx.raw_wait_deadline = t.ctx.raw_wait_deadline or {}
  -- (her walks to the stores missed, no path: given up now, not by trying store after store
  -- until the task's deadline -- task_pool_fetch.no_path)
  local no_path = fetch.no_path(t)
  if no_path then
    log("[ai-companion] ensure_item: " .. no_path .. " -- the fetch is given up")
    return nil, no_path
  end
  local fetched, got, cause = fetch.start(c, t, need.item, deficit)
  -- (every store holding it beyond a seen nest: as no store -- the safe drills' wait goes on as
  -- without it; where the step would fail or mine by hand instead, the refusal is its failure: a
  -- step a fight held)
  local barred = fetched == "barred" and got or nil
  if not barred then
    barred, cause = fetch.refusal(t, need.item)
  end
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
  return raw_without_store(c, cid, t, need, deficit, barred, cause)
end

-- A raw/minable resource (ore/coal/stone, no recipe): from the stores, else gathered by the gather
-- queue (from_task_pool: the step that asks is her active one). Its gathers are bounded an item and a
-- step (ENSURE_ITEM_GATHER_MAX_ATTEMPTS): a scarce or partly unreachable patch would be tried for ever.
-- @return string|nil kind, string|nil err, table|nil cause
local function ensure_raw(c, cid, t, need, held)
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
    local kind, err, cause = raw_from_stores(c, cid, t, need, held, deficit)
    if kind or err then
      return kind, err, cause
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
        .. ")",
      t.ctx.gather_none_cause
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
      .. "): "
      .. (need.no_pull and "asked for by hand" or "no store holds it and no drill of it with a chest stands")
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
-- @return string|nil kind, string|nil err, table|nil cause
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
    return top_up_over(t, need.item, "no place holds it; no furnace awaited")
  end
  -- (arms: any wait of it fails at once with its shortfall named -- task_pool_ensure_step.act --,
  -- a message its controller reads)
  if not need.arms and not Makers.working(c.entity.force, c.entity.surface, need.item) then
    local refused, cause = fetch.refusal(t, need.item) -- (a place holds it, and a fight bars that place)
    if refused then
      return nil, refused, cause
    end
    return nil, M.NO_MAKER_REASON .. need.item .. ": no place holds it and no machine of ours makes it now",
      step_cause.no_maker(need.item, need.count - held(need.item))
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
      .. " ticks (needs a real machine, e.g. smelting)",
    step_cause.waited(need.item, need.count - held(need.item))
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
-- spot). While a plate of it is dead ("waits") a far place is walked to: the last plates are the restart's.
local function craft_from_places(c, t, need, held, recipe, why)
  local kind = from_places(c, t, need, held, why ~= "free" and why ~= "waits")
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
-- her surplus (stock_surplus.plan): "satisfied" once the step got some and its surplus makes no more,
-- the failure when it got none. Returns crafts, push, kind, err.
local function plan_craft(c, cid, t, need, held, recipe, craft_count)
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
  return 0, nil, top_up_over(t, need.item, "her surplus of its ingredients makes none")
end

-- The booking of a craft's ingredients (need.quiet) from the craft's own booking `why`.
-- (a far piece's ingredients: crafted on the spot too, booked with no shelf)
local function quiet_of(why)
  return (why == "far" or why == "far-part") and "far-part" or nil
end

-- Why: ammo of a plate with no living maker takes none of what the restart of one needs, and what the look
-- before the step found beyond that another may have taken since (factorio-ai P25, P28).
-- What: the refusal of a craft of such a need, whose places gave too little, and its cause -- a wait of its
-- item, told as one: the rule's reason passes, the step is at no fault --, or nil: `keep` (her gun's own
-- magazines and an empty turret's first load) while all its crafts take lies there beyond the restart.
local function waits_refusal(c, cid, t, need, held, recipe)
  local lack = need.count - held(need.item)
  if not need.keep then
    return Policy.refusal(need.item), step_cause.waited(need.item, lack)
  end
  local opts = { task = t, carried = need.carried }
  local item, short = AtHand.short_of_restart(cid, c, need.item, math.ceil(lack / recipe.yield), opts)
  if not item then
    return nil
  end
  local told = M.ARMS_REASON .. item .. " (its last plates restart their dead maker)"
  return told, step_cause.waited(item, short)
end

-- The crafts of `need` started -- for the shortfall only and no more than her room takes (a
-- craft whose result does not fit stands still in her queue) -- or a short ingredient pushed
-- first (plan_craft), or the wait for the crafts of others (Waits.craft_wait); the craft booked by
-- the policy's `why` (hand_craft_policy.note).
local function start_crafts(c, cid, t, need, held, inv, recipe, why)
  local quiet = quiet_of(why)
  local craft_count = math.ceil((need.count - held(need.item)) / recipe.yield)
  if craft_count < 1 then
    return "satisfied" -- (what she holds covers the need now: no craft of none is started)
  end
  local fits = math.floor(inv.get_insertable_count(need.item) / recipe.yield)
  craft_count = math.min(craft_count, math.max(1, fits))
  if t.steps[t.cursor].yields == false then
    queues.make_way(cid, need.item) -- (a turret's fill in an attack goes before the crafts of builds)
  end
  local crafts, push, kind, err = plan_craft(c, cid, t, need, held, recipe, craft_count)
  if kind or err then
    return kind, err
  end
  if push then
    push.quiet = quiet
    t.ctx.ensure_stack[#t.ctx.ensure_stack + 1] = push
    return "push"
  end
  local yields = t.steps[t.cursor].yields
  local labs, stays = t.steps[t.cursor].to_labs, need.arms or yields == false
  if not labs then -- (her own stock bars no build's crafts)
    queues.give_way(cid, t.id, need.item, need.stock and math.huge or crafts)
  end
  local waits = LeftCraft.making(cid, need.item) and "wait" or Waits.craft_wait(c, need, yields)
  if waits then
    return waits
  end
  local r = queues.start_craft(cid, need.item, crafts, { task = t.id, why = why, labs = labs, stays = stays })
  if r.error then
    return nil, r.error
  end
  need.crafted = true
  Gathered.spend(t, recipe.ingredients, r.target)
  Policy.note(need.item, r.target * recipe.yield, why)
  return "craft"
end

-- A hand-craftable item: from the places holding it first, else crafted (a short
-- ingredient pushed as a deeper need first).
-- A hand-craftable item is taken from the places holding it first -- a production's
-- store chest (the mall's store chests), any free chest or machine output
-- (task_pool_fetch) -- and only what they cannot give is crafted (factorio-ai game
-- rules 6, 69: from automation on hand crafting is cut down as far as it goes; docs/
-- production_for_every_item.md, phase 3). After automation a few pieces whose nearest
-- place lies far are crafted on the spot (need.far), and a craft that makes up a
-- production's shortfall is booked for Python (hand_craft_policy.note). need.quiet:
-- "far-part" -- the ingredients of a far piece (booked nowhere).
-- no_pull: the step takes nothing from places.
-- @return string|nil kind, string|nil err, table|nil cause
local function ensure_crafted(c, cid, t, need, held, inv, recipe)
  -- (need.quiet holds only "far-part": the rule's verdicts are judged afresh -- Python may
  -- tell new ones during a long step)
  local why = need.quiet or Policy.reason(need.item)
  if not need.no_pull and not need.far then
    local kind = craft_from_places(c, t, need, held, recipe, why)
    if kind then
      return kind
    end
  end
  if why == "waits" then
    local refused, cause = waits_refusal(c, cid, t, need, held, recipe)
    if refused then
      return nil, refused, cause
    end
  end
  if stock_refused(need, why) then
    return top_up_over(t, need.item, "no place holds it and hand crafting is limited")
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

-- Whether the need on top of `stack` is asked for by its own recipe tree: an open need below it has its item.
-- A raw item got ahead (task_pool_ensure_ahead) is no part of a tree.
local function loops(stack)
  local top = stack[#stack]
  for i = 1, top.ahead and 0 or #stack - 1 do
    if stack[i].item == top.item then
      return true
    end
  end
  return false
end

-- Starts exactly ONE concrete action toward satisfying the need at the TOP of
-- t.ctx.ensure_stack (item=, count=) for companion c/cid. Returns a `kind`
-- string describing what was started ("gather"|"craft"|"chop"|"push"|"satisfied")
-- plus, on genuine failure (kind=nil), an error string and its cause (step_cause.lua; nil: what the
-- step lacks, task_pool_ensure_step). "push" means a NEW, deeper
-- need (a short ingredient) was pushed onto the stack -- no queue was started
-- this cycle, the caller should look at the stack again next "acting" pass.
-- "satisfied" means the top-of-stack need is ALREADY met (checked fresh here,
-- not assumed) -- pop it and reassess without starting anything. "fetch": a walk to
-- a place holding the item was set up (task_pool_fetch.begin_walk);
-- "wait": her inventory has no room for it (the room wait), a furnace may still make it (the
-- smelt wait), her crafting queue holds the crafts of others (the craft wait) or
-- makes this very item for a step that left it there (task_pool_left_craft), or a drill of a raw
-- material may bring it (no store holds it, no hand mining: the raw wait)
-- -- reassess next pass.
function M.start_ensure_item_action(c, cid, t)
  local stack = t.ctx.ensure_stack
  local need = stack[#stack]
  if type(need.item) ~= "string" or type(need.count) ~= "number" then
    return nil, "ensure_item: step.item (string) and step.count (number) required"
  end
  local inv = c.entity.get_main_inventory()
  local held = Held.counter(c, inv, t, need)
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
  if loops(stack) then
    return nil, "ensure_item: a recipe loop through " .. need.item
  end
  -- (room first, whatever the way to the item: a full inventory is no supply shortage, no dead
  -- maker and no poor patch)
  local waits, no_room, cause = Waits.room_wait(t, need, inv)
  if waits or no_room then
    return waits, no_room, cause
  end
  if LeftCraft.of_task(t, need.item) then
    return "wait" -- (the craft this step left to her queue: its ingredients are spent already)
  end
  if need.item == "wood" then
    return ensure_wood(c, t, need, held)
  end
  local recipe = resolve_recipe(need.item)
  if not recipe then
    return ensure_raw(c, cid, t, need, held)
  end
  if not recipe.hand_craftable then
    return ensure_smelted(c, t, need, held)
  end
  return ensure_crafted(c, cid, t, need, held, inv, recipe)
end

-- Whether what the parked task `t` waits for is there (Waits.over): its step could go on now.
function M.wait_over(c, t)
  local stack = t.ctx.ensure_stack
  local need = stack and stack[#stack]
  if not need then
    return false
  end
  local held = Held.counter(c, c.entity.get_main_inventory(), t, need)
  if LeftCraft.making(t.cid, need.item) then
    return held(need.item) >= need.count
  end
  return Waits.over(c, t, need, held)
end

return M

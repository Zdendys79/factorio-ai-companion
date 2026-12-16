-- AI Companion -- task pool ensure_item procurement engine (2026-07-19 size-refactor
-- split out of task_pool.lua). This is the fully self-contained piece of that file:
-- recipe resolution, fetching from the stores, and the recursive gather/craft/chop
-- resolution loop for a single "ensure_item" step's ctx.ensure_stack. Zero calls to/from
-- the step-handler cluster or the scheduler tick, which both stay in task_pool.lua,
-- which requires this module and calls into it for start_ensure_item_action below.

local u = require("commands.init")
local R = require("commands.reservations")
local Hold = require("commands.controller_hold")
local seen_map = require("commands.seen_map")
local queues = require("commands.queues")
local fetch = require("commands.task_pool_fetch")
local Stores = require("commands.supply_stores")
local Policy = require("commands.hand_craft_policy")
local Waits = require("commands.task_pool_ensure_waits")

local M = {}

-- ensure_item (2026-07-17, Zdendys's own architecture correction: procurement was
-- kept OUT of this module by the ORIGINAL v1 task-pool design, back when neither
-- recipe resolution nor a hand-craftable check existed anywhere in this repo --
-- both now do (resolve_recipe/HAND_CRAFTABLE_CATEGORIES below, mirroring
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
local HAND_CRAFTABLE_CATEGORIES = { ["crafting"] = true, ["hand-crafting"] = true }
-- the trees a step's chop may fell beyond those its wood need asks for (tree_wood: a tree's
-- wood read from its prototype), a bound on a step that never gets enough
local WOOD_CHOP_SPARE_TREES = 10
-- ENSURE_ITEM_GATHER_MAX_ATTEMPTS (2026-07-17, independent-review-caught HIGH-
-- severity gap before this feature ever shipped): the raw-resource gather path
-- had NO bound at all -- a genuinely scarce/partially-unreachable patch (a real,
-- previously-observed scenario for coal specifically, see this project's own
-- memory) would re-issue start_gather forever with no failure signal, stranding
-- the task indefinitely. Mirrors the wood chop's own bound of trees (WOOD_CHOP_SPARE_TREES),
-- applied to the gather path too instead of leaving it as the one ensure_item sub-path with
-- no give-up condition.
local ENSURE_ITEM_GATHER_MAX_ATTEMPTS = 5
-- the start of a no_mine step's failure when it would have to mine (the controller's
-- cue to mine itself -- CompanionAPI.ensure_raw; with no_mine "never" nobody mines)
local NO_MINE_REASON = "would mine "
M.NO_MINE_REASON = NO_MINE_REASON
-- the start of a stock step's failure where it would have to mine or craft past the hand-craft
-- policy (the option `stock`: upkeep_carry's top-up of her own stock)
M.STOCK_REASON = "stock: none taken of "
-- the start of a step's failure where it found no store and a drill of it stands
-- (task_pool_ensure_waits)
M.DRILL_WAIT_REASON = Waits.DRILL_WAIT_REASON
-- SMELT_WAIT_TICKS (2026-07-27, Zdendys's own direct correction: "Companion neumi
-- tavit za pochodu -- od toho jsou pece! Z materialu umi companion vyrabet dily a
-- jednodussi budovy (vrtacky, pece, pasy, podavace atd.)" -- "The companion isn't
-- supposed to smelt on the fly, that's what furnaces are for! From materials the
-- companion CAN craft parts and simpler buildings (drills, furnaces, belts,
-- feeders etc.)"). The non-hand-craftable fail-fast below (2026-07-16) was and
-- remains CORRECT that the companion must never attempt to smelt -- but failing
-- the WHOLE task outright the very first time a smelted ingredient (iron-plate/
-- copper-plate) is short conflates "I can't produce this myself" with "nothing
-- else is producing it either". By the time these real failures were observed
-- live this session (coal_pair_upgrade, iron_drill_row, build_ore_drill_row_
-- unit_steps), the base drill+furnace pairs were already BUILT and running --
-- an already-fueled furnace keeps smelting on its own regardless of this task,
-- so a short-lived wait gives it a real chance to top up the stock before this
-- task gives up. 14400 ticks (30 real seconds at this project's game.speed=8) is
-- comfortably longer than a running furnace needs to produce far more than any
-- of these small crafts require (a stone-furnace smelts 1 plate per ~3.2 GAME
-- seconds = ~0.4 REAL seconds at speed=8) while still being a bounded, honest
-- wait -- not a silent infinite stall if genuinely no furnace exists yet.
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
  local yield = 1
  for _, p in ipairs(r.products) do
    if p.name == item then
      yield = p.amount
      break
    end
  end
  local hand_craftable = false
  for _, cat in ipairs(r.categories or { "crafting" }) do
    if HAND_CRAFTABLE_CATEGORIES[cat] then
      hand_craftable = true
      break
    end
  end
  return { ingredients = ingredients, yield = yield, hand_craftable = hand_craftable }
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
-- tasks have reserved and what another build's fetched stock holds (controller_hold.held_stock,
-- the task's own build's stock -- t.stock_owners, named by its submit -- left out: a build
-- short of its stock keeps what it gathered for its next try, factorio-ai build_stock_ops)
-- -- theirs is not this task's (review: an upkeep task's reserved coal
-- made a build's "ensure coal" pass, and its fuel step then never got ready until the
-- 6000-tick give-up); used by every check of start_ensure_item_action (the raw gather's
-- deficit, the smelt pull, the craft's ingredients -- a second review: the first fix
-- covered only this first check)
local function held_counter(inv, t, need)
  return function(item)
    -- raw (the step's option -- the upkeep's getting material): the item counts as all
    -- she holds of it (review: reservations made while she mined moved the target, and
    -- she mined far more than asked)
    if need.raw and item == need.item then
      return inv.get_item_count(item)
    end
    -- this task's own part of storage.reserved: its reservation less what its steps
    -- used up already (ledger.consume took that out of storage.reserved)
    local own = ((t.reserved or {})[item] or 0) - ((t.consumed or {})[item] or 0)
    local others = R.get(t.cid, item) - math.max(0, own)
    return inv.get_item_count(item) - math.max(0, others) - Hold.held_stock(t.cid, item, t.stock_owners)
  end
end

-- The nearest seen tree she has not tried yet, by an expanding-radius search.
-- Expanding-radius search (2026-07-17, Zdendys's own follow-up after a live
-- incident: coal_pair_upgrade's stage1 spent ~63,000 ticks chopping just 4
-- trees -- a single flat radius=200 scan always considers the FULL 200-tile
-- box, so on a map where the nearest patch of forest happens to sit right at
-- the edge of that box (coal-rich areas are often tree-sparse), the
-- "nearest" candidate found can still require a very long walk every single
-- time this resolves. Trying progressively LARGER radii first -- starting
-- close to the companion, only widening if genuinely nothing nearby -- means
-- the common case (a tree within a normal few dozen tiles) resolves via a
-- cheap, close search instead of always scanning (and potentially picking
-- a candidate from) the full 200-tile radius. Does not change WHICH tree
-- gets picked once a given radius has candidates (still nearest-first
-- within that radius); it only avoids needlessly extending the SEARCH
-- (and therefore the walk) beyond what the nearby area can already supply.
-- @return LuaEntity|nil
local function nearest_tree(c, t)
  local WOOD_SEARCH_RADII = { 20, 50, 100, 200 }
  local best, best_d = nil, math.huge
  for _, radius in ipairs(WOOD_SEARCH_RADII) do
    local trees = c.entity.surface.find_entities_filtered {
      type = "tree",
      position = c.entity.position,
      radius = radius,
    }
    for _, tr in ipairs(trees) do
      local key = math.floor(tr.position.x) .. "," .. math.floor(tr.position.y)
      -- (only what was seen: game rule 82, commands/seen_map.lua)
      if
        tr.valid
        and not t.ctx.wood_tried[key]
        and seen_map.is_seen(c.entity.surface.index, tr.position.x, tr.position.y)
      then
        local d = u.distance(c.entity.position, tr.position)
        if d < best_d then
          best, best_d = tr, d
        end
      end
    end
    if best then
      break
    end
  end
  return best
end

-- The wood one tree of `tree`'s kind gives (its prototype's mineable products; an amount
-- range by its mean), at least 1.
local function tree_wood(tree)
  local wood = 0
  for _, product in ipairs(tree.prototype.mineable_properties.products or {}) do
    if product.name == "wood" then
      wood = wood + (product.amount or (product.amount_min + product.amount_max) / 2)
    end
  end
  return math.max(1, wood)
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
  local best = nearest_tree(c, t)
  if not best then
    return nil, "no reachable tree found for wood"
  end
  if not t.ctx.wood_chop_max then
    local deficit = math.max(1, need.count - held(need.item))
    t.ctx.wood_chop_max = math.ceil(deficit / tree_wood(best)) + WOOD_CHOP_SPARE_TREES
  end
  t.ctx.wood_target = { x = best.position.x, y = best.position.y }
  return "chop"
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
  -- (stock: her own stock's top-up -- upkeep_carry -- takes a raw material from the stores
  -- alone: never mined, no drill awaited, no shortage reported; P3: by hand she mines only what
  -- a task needs, never to stock her inventory)
  if need.stock then
    return nil, M.STOCK_REASON .. need.item .. " (no store holds it)"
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
    return nil,
      "could not gather enough "
        .. need.item
        .. " after "
        .. ENSURE_ITEM_GATHER_MAX_ATTEMPTS
        .. " attempts (likely scarce/unreachable)"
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
  local kind = from_places(c, t, need, held, why ~= "before")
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
-- no need -- after "automation" only an exempt item is crafted for it, never a shortfall's or a
-- far piece's craft (hand_craft_policy, P3). `why`: the policy's reason for the craft.
local function stock_refused(need, why)
  return need.stock and (why == nil or need.far) or false
end

-- The booking of a craft's ingredients (need.quiet) from the craft's own booking `why`.
-- (a far piece's ingredients: crafted on the spot too, booked with no shelf)
local function quiet_of(why)
  return (why == "far" or why == "far-part") and "far-part" or (why == "exempt" and "exempt") or nil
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
-- why its root's craft was no shortfall (its ingredients' crafts are none either).
-- no_pull: the step takes nothing from places.
-- @return string|nil kind, string|nil err
local function ensure_crafted(c, cid, t, need, held, inv, recipe)
  if inv.get_insertable_count(need.item) <= 0 then
    return Waits.room_wait(t, need)
  end
  if t.ctx.room_wait_deadline then
    t.ctx.room_wait_deadline[need.item] = nil
  end
  local stack = t.ctx.ensure_stack
  -- (need.quiet holds only "exempt" / "far-part": "before" and "exempt_all"
  -- are judged afresh -- automation may finish, the mall row come up, during a long step)
  local why = need.quiet or Policy.reason(c.entity.force, need.item)
  if not need.no_pull and not need.far then
    local kind = craft_from_places(c, t, need, held, recipe, why)
    if kind then
      return kind
    end
  end
  if stock_refused(need, why) then
    return nil, M.STOCK_REASON .. need.item .. " (no place holds it and hand crafting is limited)"
  end
  if need.far and why == nil then
    why = "far"
  end
  local quiet = quiet_of(why)
  -- (a recipe her force has not unlocked cannot be crafted -- get_craftable_count counts
  -- only the ingredients, begin_crafting then makes nothing and the step would ask again
  -- for ever: in 2.1 even copper-cable starts locked)
  local unlocked = c.entity.force.recipes[need.item]
  if not (unlocked and unlocked.enabled) then
    return nil, "ensure_item: the " .. need.item .. " recipe is not unlocked yet and no " .. "place holds it"
  end
  -- (crafts for the shortfall only, not the whole count -- live: holding 4 of 5 gears
  -- she crafted 5 more, her plates fetched for them; and no more than her room takes: a
  -- craft whose result does not fit stands still in her queue)
  local craft_count = math.ceil((need.count - held(need.item)) / recipe.yield)
  local fits = math.floor(inv.get_insertable_count(need.item) / recipe.yield)
  craft_count = math.min(craft_count, math.max(1, fits))
  for _, ing in ipairs(recipe.ingredients) do
    local needed_amount = craft_count * ing.amount
    if held(ing.name) < needed_amount then
      stack[#stack + 1] = { item = ing.name, count = needed_amount, quiet = quiet, stock = need.stock }
      return "push"
    end
  end
  local r = queues.start_craft(cid, need.item, craft_count)
  if r.error then
    return nil, r.error
  end
  Policy.note(need.item, r.target * recipe.yield, why)
  return "craft"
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
  local held = held_counter(inv, t, need)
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

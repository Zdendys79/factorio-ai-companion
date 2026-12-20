-- What she carries beyond her plate stock, kept by the mod (factorio-ai P8: what she carries is
-- the mod's business, Python never sizes her inventory; Zdendys's answer 3b: her wood stock and
-- her stock of parts made ahead go to the mod). Called by the upkeep's scan (commands/upkeep.lua)
-- every SCAN_TICKS for a companion with upkeep on.
--
-- Why: a part a build needs is at hand when the build comes, never more than a part's stack or
-- a building's few (P8); her wood makes the small poles while no production makes them (his
-- answer B).
-- What:
-- - KEEP: the one table of these items and the count she keeps of each (a part one stack at
--   most, a building BUILDING_KEEP, wood upkeep_fuel_keep.WOOD_STOCK while no production makes
--   the small poles -- upkeep_fuel_keep.wood_keep -- else none; her magazines MAGAZINE_KEEP, for
--   the combat loop's shooting back -- factorio-ai docs/combat.md 3.7; fewer or none while she
--   met no threat, commands/arms_keep.lua; her pistol is her start kit's, its recipe hidden;
--   one light armour, worn, once her magazine keep is full -- arms_keep.armour; the grenades and
--   gun turrets a nest clearing's worm technique needs, while it waits for them -- arms_keep.item);
--   what she carries of an item counts her gun, ammo and armour slots too (carried), a top-up fills her
--   main inventory to the keep less them;
-- - ARMS: the keeps that are needs, not stock -- her ammo: its top-up is an ensure_item step
--   without `stock` (crafted from any plates she holds or fetches, its ingredients gathered as
--   any need's) at ARMS_PRIORITY, above every build, so she is armed before her next errand --
--   with `arms`: it never waits -- a furnace, the drills, room (above every build, a wait would
--   hold her builds; it fails at once, held off and logged);
--   it is asked whenever its recipe is unlocked;
-- - scan(cid, c, acting, log_once): not while a build of hers is ready (upkeep_stock.building)
--   but for her ARMS;
--   an item under LOW_SHARE of its keep -- or under what a nest clearing asks her to carry
--   (arms_keep.asked: the clearing waits for it whole) -- and not held off, the one furthest
--   below its keep first
--   (an item whose recipe her force has not unlocked skipped) and that a top-up gets any of now
--   (gets_any: wood, a place holding it, or a craft her surplus makes -- each ingredient her
--   surplus, a place or such a craft in turn gives; one that gets none is held off as a failed
--   one, with no task that could only fail), gets ONE task of the upkeep's
--   kind: an ensure_item step to its keep with the option `stock` (task_pool_ensure_item: taken
--   from the places holding it first; a raw ingredient only from the stores, never mined; a
--   smelted one never awaited from a furnace; a craft only where the hand-craft policy allows
--   one without a need -- before "automation" or an exempt item -- and only from the surplus of
--   an available ingredient, what she holds beyond a stack of it, and the craft only for what
--   the keep lacks (stock_surplus: the opening's plates are the builds'); wood is chopped when
--   no store holds it -- P3, P8); its
--   priority PRIORITY, below every need of the upkeep and her surplus put-away; its wait gives
--   way to any other ready step (task_pool_pick.wait_preempted); a task that failed holds its item
--   off FAIL_BACKOFF_TICKS, doubled while it repeats up to x16, then a fault reported once
--   (hold_off), logged; an open task no
--   longer wanted (the stock filled, a build ready) cancelled unless being acted on;
-- - status(cid): her open task and the items held off, for /fac_upkeep;
-- - stop(cid, acting), has_tasks(cid): the upkeep's switch-off of a part.
local ledger = require("commands.task_pool_ledger")
local Stock = require("commands.upkeep_stock")
local FuelKeep = require("commands.upkeep_fuel_keep")
local Surplus = require("commands.stock_surplus")
local Fetch = require("commands.task_pool_fetch")
local Policy = require("commands.hand_craft_policy")
local R = require("commands.reservations")
local Hold = require("commands.controller_hold")
local Supply = require("commands.supply_stores")
local priority = require("commands.priority")
local ArmsKeep = require("commands.arms_keep")

local M = {}

M.BUILDING_KEEP = 3
M.MAGAZINE_KEEP = 20 -- (docs/combat.md 3.7: Nyara keeps 20)
-- item -> the count she keeps (module header); stack sizes of the game: circuits 200, gears,
-- pipes and belts 100, burner inserters 50
M.KEEP = {
  wood = FuelKeep.WOOD_STOCK, -- (one owner of the number: upkeep_fuel_keep)
  ["electronic-circuit"] = 200,
  ["iron-gear-wheel"] = 100,
  pipe = 100,
  ["transport-belt"] = 100,
  ["burner-inserter"] = 50,
  ["stone-furnace"] = M.BUILDING_KEEP,
  ["wooden-chest"] = M.BUILDING_KEEP,
  ["firearm-magazine"] = M.MAGAZINE_KEEP,
  ["light-armor"] = 1, -- (worn: arms_keep.armour)
  grenade = 0, -- (a worm technique's: arms_keep.item while a clearing waits for them)
  ["gun-turret"] = 0, -- (the turret creep's, the same)
}

M.ARMS = { ["firearm-magazine"] = true, ["light-armor"] = true, grenade = true, ["gun-turret"] = true }
-- the arms a clearing's worm technique asks for, kept only while it waits for them
local TECHNIQUE_ITEMS = { grenade = true, ["gun-turret"] = true }
M.LOW_SHARE = 0.5 -- under this share of its keep: a top-up
M.PRIORITY = 0.4 -- below every upkeep need and the surplus put-away (upkeep_surplus.PRIORITY)
M.ARMS_PRIORITY = priority.BASE.dismantle -- (above every build kind: armed first)
local FAIL_BACKOFF_TICKS = 3600
local MAX_BACKOFF_DOUBLINGS = 4 -- x16
M.LOG_BOOKS = {}

function M.init()
  -- storage.upkeep.carry = {tasks = {[cid] = task_id}, item = {[cid] = item}, backoff =
  --   {[cid] = {[item] = {until_tick, n}}}}
  storage.upkeep = storage.upkeep or {}
  local s = storage.upkeep.carry or {}
  for _, k in ipairs({ "tasks", "item", "backoff" }) do
    s[k] = s[k] or {}
  end
  storage.upkeep.carry = s
  return s
end

-- The count of `item` she keeps now (wood: none once a production makes the small poles; her
-- ammo by the threat she has met, arms_keep).
function M.keep_of(c, item)
  if item == "wood" then
    return math.min(FuelKeep.WOOD_STOCK, FuelKeep.wood_keep(c))
  end
  if item == "light-armor" then
    return ArmsKeep.armour(c)
  end
  if TECHNIQUE_ITEMS[item] then
    return ArmsKeep.item(c, item)
  end
  if M.ARMS[item] then
    return ArmsKeep.magazines(c, M.KEEP[item])
  end
  return M.KEEP[item] or 0
end

-- What she has of `item` in her gun, ammo and armour slots (the combat loop arms her from her
-- inventory).
local function in_arms(c, item)
  local n = 0
  local slots =
    { defines.inventory.character_guns, defines.inventory.character_ammo, defines.inventory.character_armor }
  for _, kind in ipairs(slots) do
    local inv = c.entity.get_inventory(kind)
    n = n + (inv and inv.get_item_count(item) or 0)
  end
  return n
end

-- What she carries of `item`: her main inventory and her arms.
local function carried(c, item)
  return c.entity.get_main_inventory().get_item_count(item) + in_arms(c, item)
end

-- Whether her force can make or gather `item` at all (wood always; a recipe once unlocked).
local function obtainable(c, item)
  if item == "wood" then
    return true
  end
  local recipe = c.entity.force.recipes[item]
  return recipe ~= nil and recipe.enabled
end

-- `item` held off after a top-up that failed or could get none (`why`): FAIL_BACKOFF_TICKS,
-- doubled while it repeats, bounded at x16 (MAX_BACKOFF_DOUBLINGS); the first time it reaches
-- that bound it is a fault: logged as one with its reason and reported to the controller as a
-- shortage (supply_stores.report: /fac_upkeep's build_short -- its production is wanted, P25),
-- told again only once a top-up of it succeeded in between.
local function hold_off(s, cid, item, why)
  s.backoff[cid] = s.backoff[cid] or {}
  local off = s.backoff[cid][item] or { n = 0 }
  off.n = math.min(off.n + 1, MAX_BACKOFF_DOUBLINGS)
  off.until_tick = game.tick + FAIL_BACKOFF_TICKS * 2 ^ (off.n - 1)
  s.backoff[cid][item] = off
  if off.n == MAX_BACKOFF_DOUBLINGS and not off.fault then
    off.fault = true
    local c = storage.companions and storage.companions[cid]
    Supply.report(cid, item, c and M.keep_of(c, item) or 1, false)
    log(
      string.format(
        "[ai-companion] [FAULT] upkeep carry: the top-up of %s %s %d times in a row -- reported "
          .. "short, tried again every %d ticks",
        item,
        why,
        MAX_BACKOFF_DOUBLINGS,
        off.until_tick - game.tick
      )
    )
    return
  end
  log(
    string.format(
      "[ai-companion] [WHY] upkeep carry: the top-up of %s %s -- held off %d ticks",
      item,
      why,
      off.until_tick - game.tick
    )
  )
end

-- Her own task's end: a failure holds its item off, a success ends the back-off; the record
-- forgotten. Returns the open task or nil.
local function prune(s, cid)
  local task_id = s.tasks[cid]
  local t = task_id and storage.tasks[task_id]
  if t and t.status == "active" then
    return t
  end
  local item = s.item[cid]
  s.backoff[cid] = s.backoff[cid] or {}
  if t and item and t.status == "failed" then
    hold_off(s, cid, item, "failed (" .. tostring(t.error) .. ")")
  elseif t and item and t.status == "done" then
    s.backoff[cid][item] = nil
  end
  if task_id then
    storage.tasks[task_id] = nil
  end
  s.tasks[cid], s.item[cid] = nil, nil
  return nil
end

-- What she holds free of `item`: less other tasks' reservations and the builds' fetched stocks
-- (as a stock step counts it, task_pool_ensure_item).
local function free_counter(cid, c)
  local inv = c.entity.get_main_inventory()
  return function(item)
    return inv.get_item_count(item) - R.get(cid, item) - Hold.held_stock(cid, item)
  end
end

local makes

-- Whether the ingredient `ing` of a stock craft is had: her surplus of it covers the amount, or
-- it is an available hand-craftable item a place holds or her surplus makes in turn.
local function ingredient_had(cid, c, ing, held, seen)
  if Surplus.surplus_of(cid, c, ing.name, held) >= ing.amount then
    return true
  end
  local proto = prototypes.recipe[ing.name]
  if not (proto and Surplus.hand_craftable(proto) and Surplus.available(cid, c, ing.name)) then
    return false
  end
  return Fetch.held_by_place(c, ing.name, ing.amount) or makes(cid, c, ing.name, held, seen)
end

-- Whether her surplus makes one craft of `item` now: a hand-craftable recipe her force has
-- unlocked and the hand-craft rule leaves free (P3), every item ingredient had (`seen`: the
-- items on the way down, a recipe loop is none).
makes = function(cid, c, item, held, seen)
  local proto = prototypes.recipe[item]
  if seen[item] or not (proto and Surplus.hand_craftable(proto) and obtainable(c, item)) then
    return false
  end
  if Policy.reason(item) ~= "free" then
    return false
  end
  seen[item] = true
  local had = true
  for _, ing in ipairs(proto.ingredients) do
    if ing.type ~= "fluid" and not ingredient_had(cid, c, ing, held, seen) then
      had = false
      break
    end
  end
  seen[item] = nil
  return had
end

-- Whether a top-up of `want` more of `item` gets any now (module header): wood (she fells it),
-- a place holding it, or a craft her surplus makes.
function M.gets_any(cid, c, item, want)
  if item == "wood" or M.ARMS[item] or Fetch.held_by_place(c, item, want) then
    return true
  end
  return makes(cid, c, item, free_counter(cid, c), {})
end

-- The items under LOW_SHARE of their keep (`arms_only`: of ARMS), not held off and obtainable,
-- the furthest below its keep first: {item, keep, share} records.
local function wanted(s, cid, c, arms_only)
  local off = s.backoff[cid] or {}
  local out = {}
  for item in pairs(M.KEEP) do
    local keep = M.keep_of(c, item)
    local held = off[item]
    local asked = keep > 0 and not (arms_only and not M.ARMS[item])
    if asked and not (held and game.tick < held.until_tick) and obtainable(c, item) then
      local share = carried(c, item) / keep
      if share < M.LOW_SHARE or carried(c, item) < ArmsKeep.asked(c, item) then
        out[#out + 1] = { item = item, keep = keep, share = share }
      end
    end
  end
  table.sort(out, function(a, b)
    return a.share < b.share or (a.share == b.share and a.item < b.item)
  end)
  return out
end

-- The first wanted item a top-up gets any of (gets_any): item, the count her main inventory is
-- filled to (its keep less her arms) -- or nil; each wanted one
-- that gets none held off (a task for it could only fail).
local function most_wanted(s, cid, c, arms_only)
  for _, w in ipairs(wanted(s, cid, c, arms_only)) do
    if M.gets_any(cid, c, w.item, w.keep - carried(c, w.item)) then
      return w.item, w.keep - in_arms(c, w.item)
    end
    hold_off(s, cid, w.item, "gets none now (no place holds it, her surplus makes none)")
  end
  return nil
end

-- One top-up task of `item` to `keep` submitted (module header); a refused submit logged.
local function submit(s, cid, item, keep)
  local arms = M.ARMS[item] == true
  local r = ledger.submit_task(cid, {
    { type = "ensure_item", item = item, count = keep, stock = not arms or nil, arms = arms or nil },
  }, "upkeep", arms and M.ARMS_PRIORITY or M.PRIORITY)
  if not r.task_id then
    log("[ai-companion] upkeep carry: the top-up of " .. item .. " not submitted: " .. tostring(r.error))
    return
  end
  s.tasks[cid], s.item[cid] = r.task_id, item
end

-- The carry scan of one companion (module header).
function M.scan(cid, c, acting, _log_once)
  local s = M.init()
  -- (what is available is judged again once a pass: the base changes between them)
  Surplus.new_pass(cid)
  local open = prune(s, cid)
  local building = Stock.building(cid)
  if open then
    local item = s.item[cid]
    local filled = item and carried(c, item) >= M.keep_of(c, item)
    local gives_way = building and not M.ARMS[item] -- (her arms are no stock: a build waits)
    if (gives_way or filled) and not acting(s.tasks[cid]) then
      local why = building and "upkeep carry: a build is ready" or "upkeep carry: filled"
      ledger.cancel_task(s.tasks[cid], why)
      storage.tasks[s.tasks[cid]] = nil
      s.tasks[cid], s.item[cid] = nil, nil
    end
    return
  end
  -- (a build ready: only her arms are asked)
  local item, keep = most_wanted(s, cid, c, building)
  if item then
    submit(s, cid, item, keep)
  end
end

-- Her carry state for the upkeep status: {item, task_id} of her open top-up (or nil) and the
-- items held off after a failure ({[item] = until_tick}).
function M.status(cid)
  local s = storage.upkeep and storage.upkeep.carry
  if not s then
    return {}
  end
  local held = {}
  for item, off in pairs((s.backoff and s.backoff[cid]) or {}) do
    if game.tick < off.until_tick then
      held[item] = off.until_tick
    end
  end
  local task_id = s.tasks[cid]
  return { item = s.item[cid], task_id = task_id, held_off = held }
end

-- Whether the companion has a carry task record (upkeep.tick: cleaned up while off).
function M.has_tasks(cid)
  local s = storage.upkeep and storage.upkeep.carry
  return s ~= nil and s.tasks[cid] ~= nil
end

-- Upkeep switched off: her open task cancelled unless being acted on (its record then kept
-- until it ended); her back-offs dropped.
function M.stop(cid, acting)
  local s = M.init()
  local task_id = s.tasks[cid]
  local t = task_id and storage.tasks[task_id]
  if t and t.status == "active" and acting(task_id) then
    return
  end
  if t and t.status == "active" then
    ledger.cancel_task(task_id, "upkeep switched off")
  end
  if task_id then
    storage.tasks[task_id] = nil
  end
  s.tasks[cid], s.item[cid], s.backoff[cid] = nil, nil, nil
end

return M

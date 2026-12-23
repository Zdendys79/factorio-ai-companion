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
--   is armed, commands/arms_keep.lua; her pistol is her start kit's, its recipe hidden;
--   one of each of her arms once its recipe is unlocked -- the submachine gun, light armour, heavy
--   armour, the best worn and wielded by the combat loop, and her own gun turret with its load
--   of magazines (P28: she sets it down and fights beside it) -- arms_keep.gear; the grenades,
--   more gun turrets and the repair packs a nest clearing's worm technique and backline need: no
--   keep of their own, only a clearing's ask -- arms_keep.asked);
--   what she carries of an item counts her gun, ammo and armour slots too (arms_kept.carried), a
--   top-up fills her main inventory to the keep less them;
-- - ARMS: the keeps that are needs, not stock -- her ammo: its top-up is an ensure_item step
--   without `stock` (crafted from any plates she holds or fetches, its ingredients gathered as
--   any need's) at ARMS_PRIORITY, above every build, so she is armed before her next errand --
--   with `arms`: it never waits -- a furnace, the drills, room (above every build, a wait would
--   hold her builds; it fails at once, held off and logged);
--   it is asked whenever its recipe is unlocked; only her own keep is urgent -- what a clearing
--   asks beyond it (arms_keep.asked: hundreds of magazines, grenades, turrets) is topped up at
--   PRIORITY, below every build, giving way to a build ready (P23: arming never starves power,
--   the lab and research; the clearing's kit request carries its own rank);
-- - the iron for arms goes in one order while the base has no whole turret group (first_group.stands;
--   P28): her gun's magazines (arms_kept.first_load) at ARMS_PRIORITY; the group's turrets with their
--   first magazines (none of the rest is asked while a task of it is open: arms_keep's keep; an open
--   top-up of the rest is cancelled for it); the rest of her keep at REST_PRIORITY. A failed top-up of
--   the rest holds off no gun's magazines (arms_kept.held_off), whose own failures count from the first;
-- - scan(cid, c, acting, log_once, arms_only): not while a build of hers is ready
--   (upkeep_stock.building) or with `arms_only` (a companion whose upkeep keeps only her arms:
--   the scout, upkeep.set_arms_only) but for her urgent ARMS -- the scout's, away from the
--   base, from what she carries alone (the step's `carried`: no walk home for it; at the base
--   the stores' too);
--   an item under LOW_SHARE of its keep (her magazines at the base: under all of it,
--   arms_ready.top_up_share -- full before she leaves) -- or under what a nest clearing asks her to carry
--   (arms_keep.asked: topped up to that count) -- and not held off, the one furthest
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
--   off (upkeep_part.hold_off), logged, the FAULT_AFTER-th since one succeeded a fault reported
--   once (hold_off); an open task no longer wanted (the stock filled, a build ready) cancelled
--   unless being acted on;
-- - status(cid): her open task and the items held off, for /fac_upkeep;
-- - stop(cid, acting), has_tasks(cid): the upkeep's switch-off of a part.
local ledger = require("commands.task_pool_ledger")
local Part = require("commands.upkeep_part")
local BackOff = require("commands.back_off")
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
local ArmsKept = require("commands.arms_kept")
local ArmsReady = require("commands.arms_ready")
local FirstGroup = require("commands.first_group")

local M = {}

M.BUILDING_KEEP = 3
M.MAGAZINE_KEEP = ArmsKeep.MAGAZINE_KEEP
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
  ["submachine-gun"] = 1, -- (her arms: arms_keep.gear)
  ["light-armor"] = 1,
  ["heavy-armor"] = 1,
  grenade = 0, -- (a worm technique's: arms_keep.item while a clearing waits for them)
  ["gun-turret"] = 1, -- (her own: arms_keep.gear; more only on a clearing's ask)
  ["repair-pack"] = 0, -- (the backline's repair, the same)
}

M.ARMS = {
  ["firearm-magazine"] = true,
  ["submachine-gun"] = true,
  ["light-armor"] = true,
  ["heavy-armor"] = true,
  grenade = true,
  ["gun-turret"] = true,
  ["repair-pack"] = true,
}
-- the arms a clearing's worm technique and backline ask for, kept only while it waits for them
local TECHNIQUE_ITEMS = { grenade = true, ["gun-turret"] = true, ["repair-pack"] = true }
M.LOW_SHARE = 0.5 -- under this share of its keep: a top-up
M.PRIORITY = 0.4 -- below every upkeep need and the surplus put-away (upkeep_surplus.PRIORITY)
M.ARMS_PRIORITY = priority.BASE.dismantle -- (above every build kind: armed first)
-- the rest of her keep while the base has no whole turret group: below that group and an attack's plate
-- makers (factorio-ai src/rl/request_ranks.py "defence_first", "defence_plates"), above the growth
M.REST_PRIORITY = 2.69
-- the failures without a success that make a fault: in quick succession the last has the longest wait
local FAULT_AFTER = Part.RULE.doublings + 1

function M.init()
  -- storage.upkeep.carry = {tasks = {[cid] = task_id}, item = {[cid] = item}, target =
  --   {[cid] = {count, urgent, rest}}, backoff = {[cid] = {[item] = its hold (upkeep_part.hold_off;
  --   `rest`: of a top-up of the rest)}},
  --   failures = {[cid] = {[item] = count}}: its failed top-ups since the last that succeeded}
  return Part.record("carry", { "tasks", "item", "target", "backoff", "failures" })
end

-- The count of `item` she keeps now (wood: none once a production makes the small poles; her
-- ammo and her arms once she is armed, arms_keep).
function M.keep_of(c, item)
  if item == "wood" then
    return FuelKeep.wood_keep(c)
  end
  if ArmsKeep.is_gear(item) then
    return ArmsKeep.gear(c, item)
  end
  if TECHNIQUE_ITEMS[item] then
    return 0
  end
  if M.ARMS[item] then
    return ArmsKeep.magazines(c, M.KEEP[item])
  end
  return M.KEEP[item] or 0
end

-- Whether her force can make or gather `item` at all (wood always; a recipe once unlocked).
local function obtainable(c, item)
  if item == "wood" then
    return true
  end
  local recipe = c.entity.force.recipes[item]
  return recipe ~= nil and recipe.enabled
end

-- `item` held off after a top-up that failed (its error `err`) or could get none, told as `why`; the
-- FAULT_AFTER-th failure since one succeeded, however far apart they came, is a fault: logged as one
-- with its reason and reported to the controller as a shortage (supply_stores.report: /fac_upkeep's
-- shortages -- its production is wanted, P25), told again only once a top-up of it succeeded in
-- between.
local function hold_off(s, cid, c, item, why, err)
  local ticks = Part.hold_off(Part.per(s.backoff, cid), item, err, c.entity)
  local failures = Part.per(s.failures, cid)
  failures[item] = (failures[item] or 0) + 1
  if failures[item] == FAULT_AFTER then
    Supply.report(cid, item, M.keep_of(c, item), false)
    log(
      string.format(
        "[ai-companion] [FAULT] upkeep carry: the top-up of %s %s %d times in a row -- reported "
          .. "short, tried again in %d ticks",
        item,
        why,
        FAULT_AFTER,
        ticks
      )
    )
    return
  end
  log(
    string.format(
      "[ai-companion] [WHY] upkeep carry: the top-up of %s %s -- held off %d ticks",
      item,
      why,
      ticks
    )
  )
end

-- Her own task's end: a failure holds its item off, a success ends the back-off; the record
-- forgotten. Returns the open task or nil.
local function prune(s, cid, c)
  local item, target = s.item[cid], s.target[cid] or {}
  local open = Part.ended(s.tasks, cid, function(t)
    if item and t.status == "failed" then
      local off = Part.per(s.backoff, cid)
      if off[item] and off[item].rest and not target.rest then
        off[item] = nil
      end
      hold_off(s, cid, c, item, "failed (" .. tostring(t.error) .. ")", t.error)
      off[item].rest = target.rest
    elseif item and t.status == "done" then
      Part.per(s.backoff, cid)[item], Part.per(s.failures, cid)[item] = nil, nil
    end
  end)
  if not open then
    s.item[cid], s.target[cid] = nil, nil
  end
  return open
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

-- The want of her own arms `item` of which she has `have`, under the share `low` of its `keep`: the
-- whole keep once a whole turret group stands, before it her gun's magazines (`first`), then the
-- `rest` (module header).
local function arms_want(c, item, have, keep, low)
  local want = { item = item, keep = keep, share = have / keep, urgent = true }
  if FirstGroup.stands(c.entity) then
    return want
  end
  local first = ArmsKept.first_load(c, item)
  if first > 0 and have / first < low then
    want.keep, want.share, want.first = first, have / first, true
  else
    want.rest = true
  end
  return want
end

-- The top-up `item` wants now: {item, keep, share, urgent, first, rest} -- under LOW_SHARE of its keep
-- (her arms urgent: ARMS, arms_want -- at the base under all of it, arms_ready.top_up_share), else
-- under what a clearing asks (to that count, not urgent) -- or nil.
local function want_of(c, item)
  local keep = M.keep_of(c, item)
  local have = ArmsKept.carried(c.entity, item)
  local low = M.ARMS[item] and ArmsReady.top_up_share(c) or M.LOW_SHARE
  if keep > 0 and have / keep < low then
    if M.ARMS[item] then
      return arms_want(c, item, have, keep, low)
    end
    return { item = item, keep = keep, share = have / keep, urgent = false }
  end
  local ask = ArmsKeep.asked(c, item)
  if have < ask then
    return { item = item, keep = ask, share = have / ask, urgent = false }
  end
  return nil
end

-- Whether a failed top-up holds the want `w` off: one of the rest holds the rest alone
-- (arms_kept.held_off).
local function held_off(c, off, w)
  if w.rest then
    return BackOff.held(off, w.item) ~= nil
  end
  return ArmsKept.held_off(c, off, w.item)
end

-- The items a top-up is wanted for (want_of; `arms_only`: only her urgent arms), not held off
-- and obtainable: her gun's magazines before the first turret group, then the furthest below its keep.
local function wanted(s, cid, c, arms_only)
  local off = s.backoff[cid] or {}
  local out = {}
  for item in pairs(M.KEEP) do
    local w = obtainable(c, item) and want_of(c, item)
    if w and (w.urgent or not arms_only) and not held_off(c, off, w) then
      out[#out + 1] = w
    end
  end
  table.sort(out, function(a, b)
    if a.first ~= b.first then
      return a.first == true
    end
    return a.share < b.share or (a.share == b.share and a.item < b.item)
  end)
  return out
end

-- Whether an open top-up of the rest of her keep gives way: the base's first turret group is built, or
-- her gun's magazines are wanted.
local function rest_gives_way(s, cid, c)
  if FirstGroup.goes_first(c.entity) then
    return true
  end
  local w = want_of(c, ArmsKept.AMMO)
  return w ~= nil and w.first == true and not held_off(c, s.backoff[cid] or {}, w)
end

-- The first wanted item a top-up gets any of (gets_any): its want_of record -- or nil; each
-- wanted one that gets none held off (a task for it could only fail).
local function most_wanted(s, cid, c, arms_only)
  for _, w in ipairs(wanted(s, cid, c, arms_only)) do
    if M.gets_any(cid, c, w.item, w.keep - ArmsKept.carried(c.entity, w.item)) then
      return w
    end
    hold_off(s, cid, c, w.item, "gets none now (no place holds it, her surplus makes none)")
  end
  return nil
end

-- One top-up task of the want `w` submitted (module header): her main inventory filled to its
-- keep less her arms, at ARMS_PRIORITY when urgent (REST_PRIORITY: the rest of it before the first
-- turret group), else at PRIORITY (`only_carried`: from what she carries alone); a refused submit
-- logged.
local function submit(s, cid, c, w, only_carried)
  local arms = M.ARMS[w.item] == true
  local count = w.keep - ArmsKept.in_slots(c.entity, w.item)
  local rank = w.rest and M.REST_PRIORITY or w.urgent and M.ARMS_PRIORITY or M.PRIORITY
  local r = ledger.submit_task(cid, {
    {
      type = "ensure_item",
      item = w.item,
      count = count,
      stock = not arms or nil,
      arms = arms or nil,
      -- (her own magazine keep alone, bounded by it: crafted though its plates' production
      -- starves, task_pool_ensure_item's "waits" -- P28, magazines made steadily; her gun and
      -- armour wait like any craft)
      keep = (w.item == ArmsKept.AMMO and w.urgent) or nil,
      -- (the scout away from the base: from what she carries alone, no walk home for it)
      carried = only_carried or nil,
    },
  }, "upkeep", rank)
  if not r.task_id then
    log("[ai-companion] upkeep carry: the top-up of " .. w.item .. " not submitted: " .. tostring(r.error))
    return
  end
  s.tasks[cid], s.item[cid] = r.task_id, w.item
  s.target[cid] = { count = w.keep, urgent = w.urgent, rest = w.rest }
end

-- Why her open top-up is no longer wanted now, or nil (`building`: a build of hers is ready).
local function no_longer_wanted(s, cid, c, building)
  local item, target = s.item[cid], s.target[cid] or {}
  if item and ArmsKept.carried(c.entity, item) >= (target.count or M.keep_of(c, item)) then
    return "upkeep carry: filled"
  end
  if building and not target.urgent then -- (her own arms are no stock: a build waits)
    return "upkeep carry: a build is ready"
  end
  if target.rest and rest_gives_way(s, cid, c) then
    return "upkeep carry: her gun's magazines and the first turret group go first"
  end
  return nil
end

-- The carry scan of one companion (module header).
function M.scan(cid, c, acting, _log_once, arms_only)
  local s = M.init()
  -- (what is available is judged again once a pass: the base changes between them)
  Surplus.new_pass(cid)
  local open = prune(s, cid, c)
  local building = Stock.building(cid)
  if open then
    local why = no_longer_wanted(s, cid, c, building)
    if why and Part.cancel_or_forget(s.tasks, cid, acting, why) then
      s.item[cid], s.target[cid] = nil, nil
    end
    return
  end
  -- (a build ready, or her upkeep keeps only her arms: only her urgent arms are asked)
  local w = most_wanted(s, cid, c, building or arms_only == true)
  if w then
    submit(s, cid, c, w, arms_only == true and not ArmsReady.at_base(c.entity))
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
  for item in pairs((s.backoff and s.backoff[cid]) or {}) do
    held[item] = BackOff.held(s.backoff[cid], item)
  end
  local task_id = s.tasks[cid]
  return { item = s.item[cid], task_id = task_id, held_off = held }
end

-- Whether the companion has a carry task record (upkeep.tick: cleaned up while off).
function M.has_tasks(cid)
  return Part.has_tasks("carry", cid)
end

-- Upkeep switched off: her open task cancelled unless being acted on (its record then kept
-- until it ended); her back-offs dropped.
function M.stop(cid, acting)
  local s = M.init()
  if Part.cancel_or_forget(s.tasks, cid, acting, Part.SWITCHED_OFF) then
    s.item[cid], s.target[cid], s.backoff[cid], s.failures[cid] = nil, nil, nil, nil
  end
end

return M

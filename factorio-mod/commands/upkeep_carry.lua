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
--   of magazines (P28: she sets it down and fights beside it) -- arms_keep.gear); what a nest
--   clearing asks her to carry beyond it is no top-up of hers: the clearing's kit gets it through the
--   build queue (factorio-ai clearing_kit.py), her put-aways leave it with her (arms_keep.asked);
--   what she carries of an item counts her gun, ammo and armour slots too (arms_kept.carried), her
--   arms' step as well (arms_kept.for_step);
-- - ARMS: the keeps that are needs, not stock -- her ammo: its top-up is an ensure_item step
--   without `stock` (crafted from any plates she holds or fetches, its ingredients gathered as
--   any need's) at ARMS_PRIORITY, above every build, so she is armed before her next errand --
--   with `arms`: it never waits -- a furnace, the drills, room (above every build, a wait would
--   hold her builds; it fails at once, held off and logged);
--   it is asked whenever its recipe is unlocked and all it takes is at hand (arms_at_hand.missing),
--   magazines else for as many as can be had now (arms_at_hand.some): a shortage is no failure and
--   holds nothing off (one the step met holds it off for a few scans: upkeep_part.SHORT_RULE) -- told
--   ([WHY], what is missing), reported to the controller, booked for her
--   errands (arms_ready.waits; her gun's magazines anew at every scan) and, of what goes first, for the
--   claims, which leave her the plates it takes (task_pool_claims), and looked at again at the next
--   scan, so she has her arms as soon as their plates are there; what goes first (arms_kept.first_load:
--   her gun's magazines, then her light armour) before all others, of two others equally short the one
--   first in arms_kept.ORDER;
-- - the iron for arms goes in one order while the base has no whole turret group (first_group.stands;
--   P28): her gun's magazines and her light armour (arms_kept.first_load) at ARMS_PRIORITY; the turrets
--   with their first magazines (none of the rest is asked while a task of it is open: arms_keep's keep; an
--   open top-up of the rest is cancelled for it); the rest of her keep at REST_PRIORITY. A failed top-up of
--   the rest holds off no gun's magazines (arms_kept.held_off), whose own failures count from the first;
-- - scan(cid, c, acting, log_once, arms_only): not while a build of hers is ready
--   (task_pool_ready_builds.building) or with `arms_only` (a companion whose upkeep keeps only her arms:
--   the scout, upkeep.set_arms_only) but for her urgent ARMS -- the scout's, away from the
--   base, from what she carries alone (the step's `carried`: no walk home for it; at the base
--   the stores' too);
--   an item under LOW_SHARE of its keep (her magazines at the base: under all of it,
--   arms_ready.top_up_share -- full before she leaves) and not held off, the one furthest
--   below its keep first
--   (an item whose recipe her force has not unlocked skipped) and that a top-up gets any of now
--   (gets_any: wood, a place holding it, or a craft her surplus makes -- each ingredient her
--   surplus, a place or such a craft in turn gives; one that gets none is held off as a failed
--   one, with no task that could only fail; her arms: ARMS above), gets ONE task of the upkeep's
--   kind: an ensure_item step to its keep with the option `stock` (task_pool_ensure_item: taken
--   from the places holding it first; a raw ingredient only from the stores, never mined; a
--   smelted one never awaited from a furnace; a craft only where the hand-craft policy allows
--   one without a need -- before "automation" or an exempt item -- and only from the surplus of
--   an available ingredient, what she holds beyond a stack of it, and the craft only for what
--   the keep lacks (stock_surplus: the opening's plates are the builds'); wood is chopped when
--   no store holds it -- P3, P8); its
--   priority PRIORITY, below every need of the upkeep and her surplus put-away; its wait gives
--   way to any other ready step (task_pool_pick.wait_preempted); a task that failed, as one that would
--   get none, holds its item off (upkeep_part.hold_off), logged, the FAULT_AFTER-th since one succeeded
--   reported short once (hold_off); an open task no longer wanted (the stock filled, a build ready) or that
--   would get none any more (it waits behind every need: what gave it is taken by then; none
--   that has begun: begun) cancelled unless being acted on;
-- - status(cid): her open task and the items held off, for /fac_upkeep;
-- - stop(cid, acting), has_tasks(cid): the upkeep's switch-off of a part.
local faults = require("commands.faults")
local ledger = require("commands.task_pool_ledger")
local Part = require("commands.upkeep_part")
local BackOff = require("commands.back_off")
local ReadyBuilds = require("commands.task_pool_ready_builds")
local FuelKeep = require("commands.upkeep_fuel_keep")
local Surplus = require("commands.stock_surplus")
local Fetch = require("commands.task_pool_fetch")
local Policy = require("commands.hand_craft_policy")
local Free = require("commands.free_stock")
local Supply = require("commands.supply_stores")
local AtHand = require("commands.arms_at_hand")
local ArmsKeep = require("commands.arms_keep")
local ArmsKept = require("commands.arms_kept")
local ArmsReady = require("commands.arms_ready")
local FirstGroup = require("commands.first_group")
local step_cause = require("commands.step_cause")
local Gathered = require("commands.task_pool_ensure_gathered")
local LeftCraft = require("commands.task_pool_left_craft")
local PartStock = require("commands.part_stock")

local M = {}

M.BUILDING_KEEP = 3
M.MAGAZINE_KEEP = ArmsKeep.MAGAZINE_KEEP
-- item -> the count she keeps (module header), the parts of part_stock.PARTS among them
M.KEEP = {
  wood = FuelKeep.WOOD_STOCK, -- (one owner of the number: upkeep_fuel_keep)
  ["stone-furnace"] = M.BUILDING_KEEP,
  ["wooden-chest"] = M.BUILDING_KEEP,
  ["firearm-magazine"] = M.MAGAZINE_KEEP,
  ["submachine-gun"] = 1, -- (her arms: arms_keep.gear)
  ["light-armor"] = 1,
  ["heavy-armor"] = 1,
  ["piercing-rounds-magazine"] = M.MAGAZINE_KEEP,
  ["gun-turret"] = 1, -- (her own: arms_keep.gear)
}
for part, count in pairs(PartStock.PARTS) do
  M.KEEP[part] = count
end

M.ARMS = {
  ["firearm-magazine"] = true,
  ["piercing-rounds-magazine"] = true,
  ["submachine-gun"] = true,
  ["light-armor"] = true,
  ["heavy-armor"] = true,
  ["gun-turret"] = true,
}
M.LOW_SHARE = 0.5 -- under this share of its keep: a top-up
M.PRIORITY = 0.4 -- below every upkeep need and the surplus put-away (upkeep_surplus.PRIORITY)
M.ARMS_PRIORITY = AtHand.RANK -- (above every build kind: armed first)
-- the rest of her keep while the base has no whole turret group: below that group and an attack's plate
-- makers (factorio-ai src/rl/request_ranks.py "defence_first", "defence_plates"), above the growth
M.REST_PRIORITY = 2.69
-- the failures without a success that make a fault: in quick succession the last has the longest wait
local FAULT_AFTER = Part.RULE.doublings + 1
local SHORT_LOG_TICKS = 18000 -- a shortage of her arms told at most this often
M.LOG_BOOKS = { carry_short = SHORT_LOG_TICKS } -- (its log book, pruned by commands/upkeep.lua)

function M.init()
  -- storage.upkeep.carry = {tasks = {[cid] = task_id}, item = {[cid] = item}, target =
  --   {[cid] = {count, urgent, rest}}, backoff = {[cid] = {[item] = its hold (upkeep_part.hold_off;
  --   `rest`: of a top-up of the rest)}},
  --   failures = {[cid] = {[item] = count}}: its failed top-ups since the last that succeeded,
  --   short = {[cid] = {[item] = true}}: her arms of which the last look found too little at hand}
  return Part.record("carry", { "tasks", "item", "target", "backoff", "failures", "short" })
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

-- `item` held off after a top-up that could get none, or no more (`failed` nil), or a task of it that
-- failed (`failed` = {cause = step_cause.lua's or nil, short}), told as `why`. The FAULT_AFTER-th in a
-- row since one succeeded, however far apart they came, is reported to the controller as a shortage
-- (supply_stores.report: /fac_upkeep's shortages -- its production is wanted, P25), once until a top-up of it
-- succeeded in between: a fault when a task failed; that nothing gives any is how things stand before its
-- production does.
-- `short`: her arms' plates went to another between the look and the step -- it counts for neither.
local function hold_off(s, cid, c, item, why, failed)
  local cause, short = failed and failed.cause, failed and failed.short
  local rule = short and Part.SHORT_RULE or nil
  local ticks = Part.hold_off(Part.per(s.backoff, cid), item, cause, c.entity, rule)
  local failures = Part.per(s.failures, cid)
  failures[item] = (failures[item] or 0) + (short and 0 or 1)
  local text = string.format("the top-up of %s %s -- held off %d ticks", item, why, ticks)
  if not short and failures[item] == FAULT_AFTER then
    Supply.report(cid, item, M.keep_of(c, item), false)
    text = string.format("%s, %d times in a row: reported short", text, FAULT_AFTER)
    if failed then
      faults.play_fault(text, "upkeep carry")
      return
    end
  end
  log("[ai-companion] [WHY] upkeep carry: " .. text)
end

-- Her own task's end: a failure holds its item off, as does an end short of the keep (t.stock_short: the
-- places it emptied fill again meanwhile), a success ends the back-off; the record
-- forgotten. Returns the open task or nil.
local function prune(s, cid, c)
  local item, target = s.item[cid], s.target[cid] or {}
  local open = Part.ended(s.tasks, cid, function(t)
    if item and t.status == "failed" then
      local off = Part.per(s.backoff, cid)
      local short = M.ARMS[item] and step_cause.merely_short(t.cause)
      if off[item] and off[item].rest and not target.rest then
        off[item] = nil
      end
      hold_off(s, cid, c, item, "failed (" .. tostring(t.error) .. ")", { cause = t.cause, short = short })
      off[item].rest = target.rest
    elseif item and t.stock_short then
      hold_off(s, cid, c, item, "took what its places held, less than its keep")
    elseif item and t.status == "done" then
      Part.per(s.backoff, cid)[item], Part.per(s.failures, cid)[item] = nil, nil
    end
  end)
  if not open then
    s.item[cid], s.target[cid] = nil, nil
  end
  return open
end

-- What she holds free of an item beyond the builds' fetched stocks, as a stock step's ensure_item
-- counts it -- which leaves the claims of the short tasks ranked above it too
-- (task_pool_claims.above); `task`: her open top-up, what it reserved is its own.
local function free_counter(cid, c, task)
  return function(item)
    return Free.free(cid, c, item, { hold = "stock", task = task })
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
-- a place holding it, or a craft her surplus makes (`task`: her open top-up of it).
function M.gets_any(cid, c, item, want, task)
  if item == "wood" or Fetch.held_by_place(c, item, want) then
    return true
  end
  return makes(cid, c, item, free_counter(cid, c, task), {})
end

-- The want of her own arms `item` of which she has `have`, under the share `low` of its `keep`: the
-- whole keep once a whole turret group stands, before it what goes first alone, then the `rest`; `first`:
-- she lacks what of it goes before all her other arms (module header).
local function arms_want(c, item, have, keep, low)
  local want = { item = item, keep = keep, share = have / keep, urgent = true }
  local first = ArmsKept.first_load(c, item)
  want.first = first > 0 and have / first < low or nil
  if FirstGroup.stands(c.entity) then
    return want
  end
  if want.first then
    want.keep, want.share = first, have / first
  else
    want.rest = true
  end
  return want
end

-- The top-up `item` wants now: {item, keep, share, urgent, first, rest} -- under LOW_SHARE of its keep
-- (her arms urgent: ARMS, arms_want -- at the base under all of it, arms_ready.top_up_share) -- or
-- nil.
local function want_of(c, item)
  local keep = M.keep_of(c, item)
  local have = ArmsKept.carried(c.entity, item)
  if have >= keep then -- (full: where she stands, a count of the base round her, is not asked)
    return nil
  end
  local low = M.ARMS[item] and ArmsReady.top_up_share(c) or M.LOW_SHARE
  if have / keep >= low then
    return nil
  end
  if M.ARMS[item] then
    return arms_want(c, item, have, keep, low)
  end
  return { item = item, keep = keep, share = have / keep, urgent = false }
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
-- and obtainable: what goes first (arms_kept.first_load) in its order, then the furthest below its keep.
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
    if a.share ~= b.share and not a.first then
      return a.share < b.share
    end
    local first, second = ArmsKept.ORDER[a.item] or math.huge, ArmsKept.ORDER[b.item] or math.huge
    return first < second or (first == second and a.item < b.item)
  end)
  return out
end

-- Whether the want `w` of her arms is a scout's away from the base: from what she carries alone, no
-- walk home for it.
local function from_carried(c, arms_only)
  return arms_only == true and not ArmsReady.at_base(c.entity)
end

-- What the arms want `w` lacks to be had now (arms_at_hand.missing): the item and how many, or nil --
-- of magazines also when some can be had: its keep is then those.
local function lacks(cid, c, w, arms_only)
  local have, ammo = ArmsKept.carried(c.entity, w.item), ArmsKept.is_ammo(w.item)
  local rank = w.rest and M.REST_PRIORITY or M.ARMS_PRIORITY
  local opts = { rank = rank, keep = ammo, carried = from_carried(c, arms_only) }
  local item, count = AtHand.missing(cid, c, w.item, w.keep - have, opts)
  local some = item and ammo and AtHand.some(cid, c, w.item, w.keep - have, opts) or 0
  if some > 0 then
    w.keep = have + some
    return nil
  end
  return item, count
end

-- Whether an open top-up of the rest of her keep gives way: the base's first turret group is built, or
-- her gun's magazines are wanted and can be had -- but for piercing rounds: her gun's too, and crafted of
-- those magazines, whose want would end that craft each time.
local function rest_gives_way(s, cid, c)
  if FirstGroup.goes_first(c.entity) then
    return true
  end
  if s.item[cid] ~= ArmsKept.AMMO and ArmsKept.is_ammo(s.item[cid]) then
    return false
  end
  local w = want_of(c, ArmsKept.AMMO)
  return w ~= nil and w.first == true and not held_off(c, s.backoff[cid] or {}, w) and not lacks(cid, c, w)
end

-- The shortage of the arms want `w` -- `count` of `item` missing -- booked for the errands
-- (arms_ready.waits), its missing item reported to the controller and told.
local function note_short(s, cid, w, item, count, log_once)
  Part.per(s.short, cid)[w.item] = true
  Supply.report(cid, item, count, false)
  local text = "[WHY] upkeep carry: #%d lacks %s, %d %s short of it -- made as soon as they are there"
  log_once("carry_short", cid, w.item, SHORT_LOG_TICKS, string.format(text, cid, w.item, count, item))
end

-- The note of her gun's magazines renewed while her top-up of another item is open: what they take may
-- have come, or gone, since the look that opened it, and her errands go by the note (arms_ready.waits).
local function renew_magazines(s, cid, c, arms_only)
  if s.item[cid] == ArmsKept.AMMO then
    return
  end
  local w = want_of(c, ArmsKept.AMMO)
  Part.per(s.short, cid)[ArmsKept.AMMO] = w ~= nil and lacks(cid, c, w, arms_only) ~= nil or nil
end

-- The first wanted item a top-up gets any of (gets_any; her arms: lacks): its want_of
-- record -- or nil; each wanted part that gets none held off (a task for it could only fail), each of
-- her arms short told (note_short).
local function most_wanted(s, cid, c, arms_only, log_once)
  local building = ReadyBuilds.building(cid)
  s.short[cid] = nil
  for _, w in ipairs(wanted(s, cid, c, building or arms_only == true)) do
    if M.ARMS[w.item] then
      local item, count = lacks(cid, c, w, arms_only)
      if not item then
        return w
      end
      note_short(s, cid, w, item, count, log_once)
    elseif M.gets_any(cid, c, w.item, w.keep - ArmsKept.carried(c.entity, w.item)) then
      return w
    else
      hold_off(s, cid, c, w.item, "gets none now (no place holds it, her surplus makes none)")
    end
  end
  return nil
end

-- One top-up task of the want `w` submitted (module header): what she carries filled to its keep, at
-- ARMS_PRIORITY when urgent (REST_PRIORITY: the rest of it before the first
-- turret group), else at PRIORITY (`only_carried`: from what she carries alone); a refused submit
-- logged.
local function submit(s, cid, w, only_carried)
  local arms = M.ARMS[w.item] == true
  local rank = w.rest and M.REST_PRIORITY or w.urgent and M.ARMS_PRIORITY or M.PRIORITY
  local r = ledger.submit_task(cid, {
    {
      type = "ensure_item",
      item = w.item,
      count = w.keep,
      stock = not arms or nil,
      arms = arms or nil,
      -- (her own keep of ammo alone, bounded by it: crafted though every maker of its plate is dead,
      -- task_pool_ensure_item's "waits" -- P28, magazines made steadily)
      keep = (arms and ArmsKept.is_ammo(w.item)) or nil,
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

-- Whether her open top-up `task_id` holds what it got or its craft runs in her queue: what gave it is spent,
-- its end is near.
local function begun(task_id)
  return Gathered.holds_any(storage.tasks[task_id]) or LeftCraft.under_way(task_id)
end

-- Why her open top-up is no longer wanted now, or nil (`building`: a build of hers is ready).
local function no_longer_wanted(s, cid, c, building)
  local item, target = s.item[cid], s.target[cid] or {}
  local lack = item and (target.count or M.keep_of(c, item)) - ArmsKept.carried(c.entity, item)
  if lack and lack <= 0 then
    return "upkeep carry: filled"
  end
  if building and not target.urgent then -- (her own arms are no stock: a build waits)
    return "upkeep carry: a build is ready"
  end
  if target.rest and rest_gives_way(s, cid, c) then
    return "upkeep carry: her gun's magazines and the first turret group go first"
  end
  local task_id = s.tasks[cid]
  if not lack or M.ARMS[item] or begun(task_id) then
    return nil
  end
  if M.gets_any(cid, c, item, lack, storage.tasks[task_id]) then
    return nil
  end
  return "upkeep carry: what gave it is gone"
end

-- The carry scan of one companion (module header).
function M.scan(cid, c, acting, log_once, arms_only)
  local s = M.init()
  -- (what is available is judged again once a pass: the base changes between them)
  Surplus.new_pass(cid)
  local open = prune(s, cid, c)
  if open then
    local why = no_longer_wanted(s, cid, c, ReadyBuilds.building(cid))
    if why and Part.cancel_or_forget(s.tasks, cid, acting, why) then
      s.item[cid], s.target[cid] = nil, nil
    end
    renew_magazines(s, cid, c, arms_only)
    return
  end
  -- (a build ready, or her upkeep keeps only her arms: only her urgent arms are asked)
  local w = most_wanted(s, cid, c, arms_only, log_once)
  if w then
    submit(s, cid, w, from_carried(c, arms_only))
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
    s.short[cid] = nil
  end
end

return M

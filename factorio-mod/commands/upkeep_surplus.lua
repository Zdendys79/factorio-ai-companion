-- Her surplus (factorio-ai docs/stores_and_buffers.md; Zdendys: her stock of every
-- directly handled material is half to one stack, target 70 %; hand crafting needs no
-- huge stocks). Called by the upkeep's scan (commands/upkeep.lua) every SCAN_TICKS for a
-- companion with upkeep on.
--
-- Every item she holds (ore and modules: none kept; coal and wood above their keeps, upkeep_fuel_keep) -- her
-- stock items (upkeep_stock: plates, steel, bricks) only above STOCK_KEEP stacks, their own band lies
-- below -- : above KEEP_SHARE of a stack (a placeable item: PLACEABLE_KEEP stacks)
-- in her inventory, less what open tasks reserved, the surplus down to TARGET_SHARE of a
-- stack below that keep goes -- by chest role, Zdendys's two kinds (chest_roles.lua) --
-- into the item's store while it has room; only with every store of it full (or none)
-- into a surplus chest of it at a consumer or a belt's start, else a central one; the
-- nearest within RADIUS in each rank; never a chest without a role, nor one marked the
-- controller's own; with none of it with room within RADIUS, the best one anywhere on the
-- surface (P8: a far chest is a valid target -- the put-away's growing priority decides
-- when she walks there). With
-- none with room anywhere on the surface a job-end event {kind "surplus", id
-- "<cid>:<item>"} asks Python for a surplus chest (logged once per NOSTORE_LOG_TICKS; a
-- chest is full whether in her reach or not: P8, P9). One "insert"
-- task per item (MAX_TASKS in all). Its priority (P8, Zdendys: the put-away's time counts
-- from when the surplus first rose above her keep, is never reset while it stays above it
-- and raises the priority exponentially): PRIORITY doubled every DOUBLING_TICKS since the
-- item's surplus-since tick (put_away_priority), kept up to date on every scan -- a
-- re-submitted task keeps its age; only a surplus fallen to the keep clears the tick.
-- Smoke (factorio-ai data/reports/smoke_no_give_up6.log): a stone drill's relocation
-- picked its old chest up with ~480 stone and she carried 610-658 stone for the rest of
-- the run. While a build / relocate / dismantle task of hers is ready, not the items it still
-- places or crafts its parts from (upkeep_stock.build_parts), coal and wood among them -- every
-- other item, the fuels too, is put away (P14: her wood into the fuel chests), as the build queue
-- keeps a build of hers ready nearly all the time; what Python's queued builds claim is held by
-- the controller (controller_hold, owner "queue": factorio-ai queue_parts_hold.py); an open
-- task not being acted on is cancelled when no longer wanted. A failed task holds its chest
-- off FAIL_BACKOFF_TICKS for that item. What the controller holds for a build of its
-- own (controller_hold.lua, /fac_upkeep_hold: parts it made ahead for a build of several
-- steps, a build's stock fetched for it) is no surplus until the hold's deadline.
-- An ore (KEEP_NONE) with no store or surplus chest within RADIUS goes into the nearest
-- furnace smelting it (ore_furnace.lua; P16); with no such furnace, or every one full, it
-- waits for one, logged, and its surplus chest is asked of Python -- P9: the ore's surplus
-- chest with a furnace of its own at its plate's chain start (factorio-ai
-- src/rl/ore_station_ops.py). Any surplus no target takes while her
-- inventory is at its floor (inventory_watch.FLOOR) goes into an emergency surplus chest the mod
-- places itself (upkeep_emergency.lua), its role set for the item, so the next put-away finds
-- it; her inventory is reported tight too (inventory_watch.report: information only, nobody
-- needs to answer it). Nothing is discarded.
-- A room request (upkeep_room.lua: an ensure_item step, a walk or the controller waiting
-- for empty slots) puts away the item she holds most stacks of, also while a build of
-- hers is ready -- into a chest anywhere on the surface when none within RADIUS has room.
local u = require("commands.init")
local R = require("commands.reservations")
local ledger = require("commands.task_pool_ledger")
local Stock = require("commands.upkeep_stock")
local events = require("commands.events")
local Hold = require("commands.controller_hold")
local FuelKeep = require("commands.upkeep_fuel_keep")
local OreFurnace = require("commands.ore_furnace")
local Room = require("commands.upkeep_room")
local InvWatch = require("commands.inventory_watch")
local Emergency = require("commands.upkeep_emergency")
local Target = require("commands.surplus_target")
local priority = require("commands.priority")

local M = {}

M.ITEMS = { "stone", "iron-ore", "copper-ore" }
-- every other item she holds is a surplus above a stack too (factorio-ai
-- docs/stores_and_buffers.md stage 2; Zdendys: hand crafting needs no huge stocks) -- the
-- fuels above their own keeps (commands/upkeep_fuel_keep.lua: coal none while she feeds
-- burners by hand, two stacks after; wood none once a production makes the small poles)
local FUELS = { coal = true, wood = true }
-- items she keeps none of beyond what tasks reserved and the controller holds (game
-- rule 11: ore only for a feed she does by hand)
M.KEEP_NONE = { ["iron-ore"] = true, ["copper-ore"] = true }
-- the item types she keeps none of either: a module is made for a machine's slot, never
-- carried (factorio-ai P10, P8: one taken out of a drill for a higher level goes to a store
-- from the first one; Python holds those it fetched for the drills: /fac_upkeep_hold)
M.KEEP_NONE_TYPES = { module = true }
-- a placeable item (belts, poles, pipes...) Python crafts ahead for its builds: a
-- surplus only above this many stacks (its next routes take it from her hand)
M.PLACEABLE_KEEP = 1
-- her stock items (plates, steel, bricks: upkeep_stock keeps them between half a stack and
-- 70 %) are a surplus above this many stacks (P8: half a stack to one stack of each material
-- she works with) -- what she holds beyond goes into the store of the item
M.STOCK_KEEP = 1
M.KEEP_SHARE = 1.0 -- above this share of a stack: a surplus
M.TARGET_SHARE = 0.7 -- what she keeps after a deposit
M.RADIUS = Target.RADIUS -- (clearing.lua times her walk to a relief chest by it)
M.PRIORITY = 0.5 -- at the surplus's start: below every upkeep need (their MIN_P and up)
-- The put-away's priority doubles every DOUBLING_TICKS (30 s) of surplus, so it beats every
-- ordinary step within about 5 game minutes (P8): a step aged by priority.aged has
-- p * log2(age), at 18000 ticks a dismantling (p 4, the highest kind) 56.5, a starving
-- burner's fuel need (p ~8.2) 116; the put-away then has 0.5 * 2^10 = 512 -- still above
-- the near dismantling from a chest 300 tiles away (512^0.72 = 89, priority.effective_aged).
-- Near steps of its own age it overtakes at about 12200 ticks (3.4 min).
M.DOUBLING_TICKS = 1800
M.MAX_TASKS = 1
local NOSTORE_LOG_TICKS = 18000
-- a search that found no store is not repeated sooner than this
local NOSTORE_RESEARCH_TICKS = 1800
local FAIL_BACKOFF_TICKS = 3600
-- a room request tries this many of her most held items a scan (each a search)
local ROOM_TRIES = 3
-- its log books (pruned by the upkeep with its own: commands/upkeep.lua LOG_BOOKS)
M.LOG_BOOKS = {
  nostore = NOSTORE_LOG_TICKS,
  noroom = NOSTORE_LOG_TICKS,
  ore_wait = NOSTORE_LOG_TICKS,
}

function M.init()
  -- storage.upkeep.surplus = {tasks = {[cid] = {[item] = task_id}}, into = {[cid] =
  --   {[item] = "x,y"}}, backoff = {[cid] = {["x,y|item"] = until_tick}}, search =
  --   {[cid] = {[item] = the tick the next store search may run}}, hold = {[cid] =
  --   {[item] = {count, until}}} (controller_hold.lua), emergency = {[cid] = the tick of the
  --   next emergency chest's try} (upkeep_emergency.lua), since = {[cid] = {[item] = the
  --   tick her surplus of it rose above its keep}}} (a save from before "since" gets it here)
  storage.upkeep = storage.upkeep or {}
  local s = storage.upkeep.surplus or {}
  for _, k in ipairs({ "tasks", "into", "backoff", "search", "asked", "hold", "emergency", "since" }) do
    s[k] = s[k] or {}
  end
  storage.upkeep.surplus = s
  return s
end

local function per(t, cid)
  t[cid] = t[cid] or {}
  return t[cid]
end

-- A surplus chest of `item` asked of Python (the "surplus" job-end event, one id an item: a
-- reader keeps the last event of a kind and id) -- at most one an item every
-- NOSTORE_LOG_TICKS, so the asks do not crowd the events ring the job ends share. Python
-- plans one at the item's chain start, or in the central store for an item with no consumer.
local function ask_planner(cid, item, count)
  local asked = per(M.init().asked, cid)
  if asked[item] and game.tick - asked[item] < NOSTORE_LOG_TICKS then
    return
  end
  asked[item] = game.tick
  events.emit({
    kind = "surplus",
    id = cid .. ":" .. item,
    cid = cid,
    status = "nostore",
    item = item,
    count = count,
  })
end

-- The chest that relieves her of `item` now (no back-offs): the nearest role chest of it
-- within RADIUS of `near` (default her), else the nearest anywhere on the surface -- she
-- walks there --, else for an ore the nearest furnace smelting it (ore_furnace); with none
-- that has room Python is asked for a surplus chest (ask_planner; for an ore its chest with
-- its own furnace -- module header), her inventory reported when at its floor, and nil
-- returned. For commands/clearing.lua (her
-- inventory full mid-clearing) and commands/upkeep_relief.lua (a full furnace's output or a
-- unit's full output chest, `near` it) -- the chests ranked by surplus_target.relief_rank (where
-- the builds fetch from first; a better rank anywhere before a worse one near: relief_for).
function M.relief_chest(cid, c, item, count, near)
  local chest = Target.relief_for(c, item, near)
    or (M.KEEP_NONE[item] and Target.ore_furnace(c, item, near))
  if chest then
    return chest
  end
  ask_planner(cid, item, count)
  -- (a character with no main inventory has none to report)
  local inv = c.entity.get_main_inventory()
  if inv then
    InvWatch.report(cid, inv)
  end
  return nil
end

-- The items she may put away: M.ITEMS and every other kind she holds (a fuel judged by its
-- own keep: keep_of).
local function surplus_items(inv)
  local out, seen = {}, {}
  for _, item in ipairs(M.ITEMS) do
    out[#out + 1] = item
    seen[item] = true
  end
  for _, it in pairs(inv.get_contents()) do
    -- (not her stock items either -- plates, steel, bricks: the stock upkeep keeps their
    -- band, and Python holds them for its next craft or build -- review: a craft's plates
    -- fetched, then put away before it ran)
    if
      not seen[it.name]
      and prototypes.item[it.name]
      and (not Stock.is_stock_item(it.name) or it.count > M.STOCK_KEEP * prototypes.item[it.name].stack_size)
    then
      out[#out + 1] = it.name
      seen[it.name] = true
    end
  end
  return out
end

-- Ended tasks forgotten; a failed one holds its chest off for its item (logged).
local function prune(cid, s, mine)
  local into, off = per(s.into, cid), per(s.backoff, cid)
  for item, task_id in pairs(mine) do
    local t = storage.tasks[task_id]
    if not t or t.status ~= "active" then
      if t and t.status == "failed" and into[item] then
        off[into[item] .. "|" .. item] = game.tick + FAIL_BACKOFF_TICKS
        log(
          string.format(
            "[ai-companion] upkeep surplus: the deposit of %s at %s failed " .. "(%s) -- held off %d ticks",
            item,
            into[item],
            tostring(t.error),
            FAIL_BACKOFF_TICKS
          )
        )
      end
      storage.tasks[task_id] = nil
      mine[item] = nil
      into[item] = nil
    end
  end
  for key, until_tick in pairs(off) do
    if game.tick >= until_tick then
      off[key] = nil
    end
  end
end

-- The surplus scan of one companion (module header). `acting(task_id)`: whether that
-- task is her current step; `log_once(book, cid, key, every, msg)`: the upkeep's books.
-- What she holds of `item` above what tasks reserved (this part's own open task's unused
-- reservation counted back) and what the controller holds.
local function free_of(k, item)
  -- (what OTHER open tasks reserved is theirs, not a surplus -- the ledger's
  -- storage.reserved less this part's own open task's unused reservation (review:
  -- counting its own, the next scan read no surplus and cancelled it);
  -- docs/mod_upkeep_supply.md C)
  local own = 0
  local t = k.mine[item] and storage.tasks[k.mine[item]]
  if t and t.reserved then
    own = (t.reserved[item] or 0) - ((t.consumed and t.consumed[item]) or 0)
  end
  local cid = k.cid
  return k.inv.get_item_count(item) - R.get(cid, item) + own - Hold.held(cid, item)
end

-- A fuel's keep (in stacks; nil: none of it put away now) and its target (in items).
local function fuel_keep_of(k, item, stack)
  local keep = FuelKeep.keep(k.cid, k.c, item)
  local below = (M.KEEP_SHARE - M.TARGET_SHARE) * stack
  return keep and keep / stack, keep and math.max(0, math.floor(keep - below))
end

-- The item's keep (in stacks; nil: not put away now) and its target after a deposit (in
-- items).
local function keep_of(k, item, stack)
  if FUELS[item] then
    return fuel_keep_of(k, item, stack)
  end
  local keep = prototypes.item[item].place_result and M.PLACEABLE_KEEP or M.KEEP_SHARE
  if Stock.is_stock_item(item) then
    keep = M.STOCK_KEEP
  end
  -- (down to TARGET_SHARE of a stack below its keep: 0.7 a stack; a KEEP_NONE item all
  -- of it)
  local target = math.floor((keep - M.KEEP_SHARE + M.TARGET_SHARE) * stack)
  if M.KEEP_NONE[item] or M.KEEP_NONE_TYPES[prototypes.item[item].type] then
    keep, target = 0, 0
  end
  return keep, target
end

-- No chest anywhere takes her surplus of `item`: the search held off, a chest asked of
-- Python (ask_planner) and logged.
local function ask_for_store(k, item, surplus, have)
  k.s.search[k.cid][item] = game.tick + NOSTORE_RESEARCH_TICKS
  ask_planner(k.cid, item, surplus)
  k.log_once(
    "nostore",
    k.cid,
    item,
    NOSTORE_LOG_TICKS,
    string.format(
      "upkeep surplus: %d %s on hand (above its keep) and no store or surplus chest of it "
        .. "with room anywhere -- a surplus chest asked of the planner",
      have,
      item
    )
  )
end

-- An ore with no chest and no furnace smelting it with room (module header): it waits for
-- one -- the search held off, logged once -- and its surplus chest is asked of Python.
local function wait_for_furnace(k, item, surplus, have)
  k.s.search[k.cid][item] = game.tick + NOSTORE_RESEARCH_TICKS
  ask_planner(k.cid, item, surplus)
  k.log_once(
    "ore_wait",
    k.cid,
    item,
    NOSTORE_LOG_TICKS,
    string.format(
      "upkeep surplus: %d %s on hand and no furnace within %d tiles smelting it has room -- "
        .. "it waits for one, its surplus chest asked of the planner (at her inventory's "
        .. "floor the emergency surplus chest takes it)",
      have,
      item,
      M.RADIUS
    )
  )
end

-- The put-away's priority for a surplus that rose above its keep at tick `since` (module
-- header: P8, doubled every DOUBLING_TICKS).
local function put_away_priority(since)
  return priority.doubled(M.PRIORITY, since, M.DOUBLING_TICKS)
end

-- The surplus-since tick of `item` (module header) noted: set when her surplus first rises
-- above its keep (`above`), cleared only when it has fallen to the keep; `k.judged` records
-- the item as looked at (scan clears the ticks of the items it did not look at).
local function note_since(k, item, above)
  local book = per(k.s.since, k.cid)
  k.judged[item] = true
  if above then
    book[item] = book[item] or game.tick
  else
    book[item] = nil
  end
end

-- The tick a put-away of `item` ages from: its surplus-since tick, or now (a room put-away
-- of an item not above its keep).
local function aged_from(k, item)
  return per(k.s.since, k.cid)[item] or game.tick
end

-- Task `task_id` booked as this part's put-away of `item` into `at` ("x,y"), aged from the
-- item's surplus-since tick (priority.task_aged: this task's one aging rule).
local function book_task(k, item, task_id, at)
  k.mine[item] = task_id
  k.into[item] = at
  k.open = k.open + 1
  local t = storage.tasks[task_id]
  t.aged_from = aged_from(k, item)
  t.priority = put_away_priority(t.aged_from)
end

-- Where her surplus of `item` goes: its store or surplus chest (store_for), else, for an
-- ore she keeps none of, the nearest furnace smelting it (ore_furnace.lua, P16) -- not
-- held off; nil when none.
local function target_for(k, item)
  local box = Target.store_for(k.c, item, k.off)
  if box or not M.KEEP_NONE[item] then
    return box
  end
  return OreFurnace.nearest(k.c, item, k.c.entity.position, Target.RADIUS, function(e)
    local until_tick = k.off[Target.pos_key(e) .. "|" .. item]
    return until_tick ~= nil and game.tick < until_tick
  end)
end

-- How many of `item` the target `box` takes now (a chest, or a furnace's input).
local function room_in(box, item)
  if box.type == "furnace" then
    return OreFurnace.room(box, item)
  end
  return box.get_inventory(defines.inventory.chest).get_insertable_count(item)
end

-- A task putting her surplus of `item` into the chest (or furnace) `box`.
local function submit_deposit(k, item, surplus, box)
  local count = math.min(surplus, room_in(box, item))
  local r = ledger.submit_task(k.cid, {
    {
      type = "insert",
      x = box.position.x,
      y = box.position.y,
      entity = box.name,
      item = item,
      count = count,
    },
  }, "upkeep", put_away_priority(aged_from(k, item)))
  if r.task_id then
    book_task(k, item, r.task_id, Target.pos_key(box))
  else
    u.log_error("upkeep surplus: submit for " .. item .. " failed: " .. tostring(r.error), "upkeep")
  end
end

-- `count` of `item` no target takes while her inventory is tight: into an emergency surplus
-- chest of the mod's (upkeep_emergency.lua), its task booked as this part's own.
local function to_emergency_chest(k, item, count)
  local p = put_away_priority(aged_from(k, item))
  local task_id, at = Emergency.submit(k.cid, k.c, item, count, k.s.emergency, p)
  if task_id then
    book_task(k, item, task_id, at)
    k.wanted[item] = count
  end
end

-- Her surplus of `item` (above its keep) is wanted out -- not while it is a part of a ready
-- build of hers (`part`: its surplus-since tick is still noted); a deposit task submitted when
-- none is open, a task slot is free and its chest search is not held off.
local function judge_item(k, item, part)
  local stack = prototypes.item[item].stack_size
  local have = free_of(k, item)
  local keep, target = keep_of(k, item, stack)
  -- (no keep now -- a fuel none of which is put away now: no surplus, its time cleared)
  note_since(k, item, keep ~= nil and have > keep * stack)
  if not keep then
    return
  end
  if part or have <= keep * stack then
    return
  end
  local surplus = have - target
  k.wanted[item] = surplus
  -- (her inventory tight -- inventory_watch.FLOOR empty slots or fewer: the surplus is a
  -- need now, its search not held off)
  local tight = k.inv.count_empty_stacks() <= InvWatch.FLOOR
  local next_search = per(k.s.search, k.cid)[item]
  local held = next_search and game.tick < next_search and not tight
  if k.mine[item] or k.open >= M.MAX_TASKS or held then
    return
  end
  local box = target_for(k, item) or Target.store_anywhere(k.c, item, k.off)
  if box then
    submit_deposit(k, item, surplus, box)
    return
  end
  if M.KEEP_NONE[item] then
    wait_for_furnace(k, item, surplus, have)
  else
    ask_for_store(k, item, surplus, have)
  end
  if InvWatch.report(k.cid, k.inv) then
    to_emergency_chest(k, item, surplus)
  end
end

-- What a room put-away leaves of `item`: a stock item its keep (STOCK_KEEP stacks -- below
-- it the stock band fetches it back), any other none.
local function room_floor(item)
  if Stock.is_stock_item(item) then
    return M.STOCK_KEEP * prototypes.item[item].stack_size
  end
  return 0
end

-- An open room request (upkeep_room.lua): one deposit at a time -- a deposit under way
-- frees room too, else the item she holds most stacks of that a target takes (at most
-- ROOM_TRIES items a scan; none taking any: not tried again for NOSTORE_RESEARCH_TICKS,
-- logged; at her inventory's floor the item she holds most of goes into an emergency chest).
local function judge_room(k)
  local r = Room.open(k.cid, k.inv)
  if not r or game.tick < (r.next_try or 0) then
    return
  end
  local under_way = next(k.mine)
  if under_way then
    k.wanted[under_way] = k.wanted[under_way] or 0
    return
  end
  local cands = Room.candidates(k.inv, Room.protected(k.cid), function(item)
    return free_of(k, item)
  end, room_floor)
  if #cands == 0 then
    Room.drop(k.cid, "nothing she holds may go (fuels, a waiting task's items, stock at its keep)")
    return
  end
  for i = 1, math.min(#cands, ROOM_TRIES) do
    local cand = cands[i]
    local box = target_for(k, cand.item) or Target.store_anywhere(k.c, cand.item, k.off)
    if box then
      local n = Room.amount(cand, r, k.inv)
      k.wanted[cand.item] = n
      submit_deposit(k, cand.item, n, box)
      return
    end
  end
  r.next_try = game.tick + NOSTORE_RESEARCH_TICKS
  if InvWatch.report(k.cid, k.inv) then
    to_emergency_chest(k, cands[1].item, Room.amount(cands[1], r, k.inv))
  end
  k.log_once(
    "noroom",
    k.cid,
    "room",
    NOSTORE_LOG_TICKS,
    string.format(
      "upkeep surplus: room asked (%s), but no store or surplus chest anywhere, nor a furnace "
        .. "within %d tiles, takes any of her %d most held item(s) -- tried again in %d ticks",
      tostring(r.why),
      M.RADIUS,
      math.min(#cands, ROOM_TRIES),
      NOSTORE_RESEARCH_TICKS
    )
  )
end

-- The surplus-since ticks of the items the scan did not look at cleared: she holds none of
-- them above their keep (a stock item at its keep, or none at all).
local function forget_unjudged(k)
  local book = per(k.s.since, k.cid)
  for item in pairs(book) do
    if not k.judged[item] then
      book[item] = nil
    end
  end
end

-- The open tasks: those still wanted get their priority kept up to date (aged from the
-- item's surplus-since tick; a task of an older save gets its tick here); those no longer
-- wanted (the surplus gone, or a build became ready) cancelled unless being acted on.
local function refresh_open(k, acting, building)
  for item, task_id in pairs(k.mine) do
    local t = storage.tasks[task_id]
    if k.wanted[item] and t then
      t.aged_from = per(k.s.since, k.cid)[item] or t.aged_from or game.tick
      t.priority = put_away_priority(t.aged_from)
    elseif not k.wanted[item] and not acting(task_id) then
      ledger.cancel_task(
        task_id,
        building and "upkeep surplus: a build is ready" or "upkeep surplus: no longer needed"
      )
      storage.tasks[task_id] = nil
      k.mine[item] = nil
      k.into[item] = nil
    end
  end
end

-- The surplus scan of one companion (module header): each item above its keep put into a
-- store -- while a build of hers is ready, only those it neither places nor crafts its parts
-- from (upkeep_stock.build_parts; a fuel it names too) --, a room
-- request served, the open tasks kept up to date or cancelled.
function M.scan(cid, c, acting, log_once)
  local s = M.init()
  local mine = per(s.tasks, cid)
  prune(cid, s, mine)
  local parts = Stock.build_parts(cid)
  local open = 0
  for _ in pairs(mine) do
    open = open + 1
  end
  local k = {
    s = s,
    cid = cid,
    c = c,
    inv = c.entity.get_main_inventory(),
    mine = mine,
    into = per(s.into, cid),
    off = per(s.backoff, cid),
    open = open,
    wanted = {},
    judged = {},
    log_once = log_once,
  }
  for _, item in ipairs(surplus_items(k.inv)) do
    judge_item(k, item, parts[item])
  end
  forget_unjudged(k)
  judge_room(k)
  refresh_open(k, acting, next(parts) ~= nil)
end

-- Whether the companion has surplus task records left (upkeep.tick: cleaned up while
-- off).
function M.has_tasks(cid)
  local s = storage.upkeep and storage.upkeep.surplus
  return s ~= nil and s.tasks[cid] ~= nil and next(s.tasks[cid]) ~= nil
end

-- Upkeep switched off: its open surplus tasks not being acted on cancelled; the record
-- of one being acted on is cleared by a later call once it ended; its back-offs and its
-- surplus-since ticks dropped (the put-away's time does not count the time it was off).
function M.stop(cid, acting)
  local s = M.init()
  for item, task_id in pairs(s.tasks[cid] or {}) do
    local t = storage.tasks[task_id]
    if t and t.status == "active" and not acting(task_id) then
      ledger.cancel_task(task_id, "upkeep switched off")
    end
    if not (t and t.status == "active" and acting(task_id)) then
      storage.tasks[task_id] = nil
      s.tasks[cid][item] = nil
      if s.into[cid] then
        s.into[cid][item] = nil
      end
    end
  end
  s.backoff[cid] = nil
  s.search[cid] = nil
  s.since[cid] = nil
end

return M

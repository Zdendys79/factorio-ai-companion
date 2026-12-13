-- Her surplus (factorio-ai docs/stores_and_buffers.md; Zdendys: her stock of every
-- directly handled material is half to one stack, target 70 %; hand crafting needs no
-- huge stocks). Called by the upkeep's scan (commands/upkeep.lua) every SCAN_TICKS for a
-- companion with upkeep on.
--
-- Every item she holds but coal and wood (the upkeep's own fuels; ore: none kept) -- her
-- stock items (upkeep_stock: plates, steel, bricks) only above STOCK_KEEP stacks, their own band lies
-- below -- : above KEEP_SHARE of a stack (a placeable item: PLACEABLE_KEEP stacks)
-- in her inventory, less what open tasks reserved, the surplus down to TARGET_SHARE of a
-- stack below that keep goes -- by chest role, Zdendys's two kinds (chest_roles.lua) --
-- into the item's store while it has room; only with every store of it full (or none)
-- into a surplus chest of it at a consumer or a belt's start, else a central one; the
-- nearest within RADIUS in each rank; never a chest without a role, nor one marked the
-- controller's own. A chest of it with room only beyond RADIUS: no trip for a surplus (it
-- waits until she is near, her inventory is tight -- inventory_watch.FLOOR empty slots or
-- fewer -- or room is asked of her; then she walks there). With
-- none with room anywhere on the surface a job-end event {kind "surplus", id
-- "<cid>:<item>"} asks Python for a surplus chest (logged once per NOSTORE_LOG_TICKS; a
-- chest is full whether in her reach or not: P8, P9). One "insert"
-- task per item (MAX_TASKS in all), priority PRIORITY (below every need of the upkeep).
-- Smoke (factorio-ai data/reports/smoke_no_give_up6.log): a stone drill's relocation
-- picked its old chest up with ~480 stone and she carried 610-658 stone for the rest of
-- the run. Not while a build / relocate / dismantle task of hers is ready
-- (upkeep_stock.building: its parts may be what she holds); an open task not being
-- acted on is cancelled then, or when no longer wanted. A failed task holds its chest
-- off FAIL_BACKOFF_TICKS for that item. What the controller holds for a build of its
-- own (controller_hold.lua, /fac_upkeep_hold: parts it made ahead for a build of several
-- steps, a build's stock fetched for it) is no surplus until the hold's deadline.
-- An ore (KEEP_NONE) with no store or surplus chest within RADIUS goes into the nearest
-- furnace smelting it (ore_furnace.lua; P16); with no such furnace, or every one full, it
-- waits for one -- a plain wait, logged, no chest asked of Python (no chain of an ore
-- stands: factorio-ai src/rl/surplus_further_ops.py). Any surplus no target takes while her
-- inventory is at its floor (inventory_watch.FLOOR) is reported tight (inventory_watch.report):
-- Python's emergency surplus chest takes it, its role set for the item, so the next put-away
-- finds it. Nothing is discarded.
-- A room request (upkeep_room.lua: an ensure_item step, a walk or the controller waiting
-- for empty slots) puts away the item she holds most stacks of, also while a build of
-- hers is ready -- into a chest anywhere on the surface when none within RADIUS has room.
local u = require("commands.init")
local R = require("commands.reservations")
local ledger = require("commands.task_pool_ledger")
local Regs = require("commands.upkeep_feed_regs")
local Stock = require("commands.upkeep_stock")
local roles = require("commands.chest_roles")
local events = require("commands.events")
local Hold = require("commands.controller_hold")
local OreFurnace = require("commands.ore_furnace")
local Room = require("commands.upkeep_room")
local InvWatch = require("commands.inventory_watch")

local M = {}

M.ITEMS = { "stone", "iron-ore", "copper-ore" }
-- every other item she holds is a surplus above a stack too (factorio-ai
-- docs/stores_and_buffers.md stage 2; Zdendys: hand crafting needs no huge stocks) --
-- but not the fuels the upkeep itself keeps and feeds (coal, wood: their own rules; the
-- controller deposits her wood surplus)
M.NOT_SURPLUS = { coal = true, wood = true }
-- items she keeps none of beyond what tasks reserved and the controller holds (game
-- rule 11: ore only for a feed she does by hand)
M.KEEP_NONE = { ["iron-ore"] = true, ["copper-ore"] = true }
-- a placeable item (belts, poles, pipes...) Python crafts ahead for its builds: a
-- surplus only above this many stacks (its next routes take it from her hand)
M.PLACEABLE_KEEP = 2
-- her stock items (plates, steel, bricks: upkeep_stock keeps them between half a stack and
-- 70 %) are a surplus too only above this many stacks -- what Python collected beyond (smoke:
-- 596 iron plates while the mod's stock band wants 50-70) goes into the store of the item
M.STOCK_KEEP = 2
M.KEEP_SHARE = 1.0 -- above this share of a stack: a surplus
M.TARGET_SHARE = 0.7 -- what she keeps after a deposit
M.RADIUS = 300 -- the stores looked for first within this many tiles of her (then anywhere)
M.PRIORITY = 0.5 -- below every upkeep need (their MIN_P and up)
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
  far_chest = NOSTORE_LOG_TICKS,
  ore_wait = NOSTORE_LOG_TICKS,
}

function M.init()
  -- storage.upkeep.surplus = {tasks = {[cid] = {[item] = task_id}}, into = {[cid] =
  --   {[item] = "x,y"}}, backoff = {[cid] = {["x,y|item"] = until_tick}}, search =
  --   {[cid] = {[item] = the tick the next store search may run}}, hold = {[cid] =
  --   {[item] = {count, until}}} (controller_hold.lua)}
  storage.upkeep = storage.upkeep or {}
  local s = storage.upkeep.surplus or {}
  for _, k in ipairs({ "tasks", "into", "backoff", "search", "asked", "hold" }) do
    s[k] = s[k] or {}
  end
  storage.upkeep.surplus = s
  return s
end

local function per(t, cid)
  t[cid] = t[cid] or {}
  return t[cid]
end

local function pos_key(e)
  return string.format("%.1f,%.1f", e.position.x, e.position.y)
end

-- The chests with a role for `item` (chest_roles.chests_of: the role book, cheap enough for
-- every call) on her surface, within `radius` tiles of `pos` or anywhere (radius nil).
local function role_chests(c, item, pos, radius)
  local out = {}
  for _, e in ipairs(roles.chests_of(c.entity.surface, c.entity.force, item)) do
    if not radius or u.distance(pos, e.position) <= radius then
      out[#out + 1] = e
    end
  end
  return out
end

-- The best of `chests` for her surplus of `item`: a store or a surplus chest of it by role
-- (chest_roles.target_rank) with room for some, not the controller's own and not held off
-- (`off`); the best rank, the nearest to `pos` within it -- or nil.
local function best_chest(chests, item, off, pos)
  -- (by role, docs/stores_and_buffers.md stage 2: the item's store, else a surplus chest
  -- of it at a consumer or a belt's start, else a central one -- a chest without a role is
  -- none of Zdendys's two kinds: no target)
  local best, best_d, best_rank = nil, math.huge, math.huge
  for _, e in pairs(chests) do
    local inv = e.get_inventory(defines.inventory.chest)
    local held_off = off[pos_key(e) .. "|" .. item]
    if
      inv
      and inv.get_insertable_count(item) > 0
      and not (held_off and game.tick < held_off)
      and not Regs.own(e)
    then
      local rank = roles.target_rank(e, item)
      if rank then
        local d = u.distance(pos, e.position)
        if rank < best_rank or (rank == best_rank and d < best_d) then
          best, best_d, best_rank = e, d, rank
        end
      end
    end
  end
  return best
end

-- The chest for her surplus of `item` within RADIUS (best_chest) -- or nil. `near`: the
-- point the radius and the distances are taken from (the furnace being emptied), default her.
local function store_for(c, item, off, near)
  local pos = near or c.entity.position
  return best_chest(role_chests(c, item, pos, M.RADIUS), item, off, pos)
end

-- The same on the whole surface: whether a chest has room does not depend on where she
-- stands (factorio-ai docs/game_principles.md P8, P9) -- Python is asked for a further
-- chest only when none anywhere has room.
local function store_anywhere(c, item, off, near)
  local pos = near or c.entity.position
  return best_chest(role_chests(c, item, pos, nil), item, off, pos)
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

-- The nearest furnace within RADIUS of `near` (default her) smelting the ore `item` with
-- room in its input (ore_furnace.lua, P16) -- nil for an item that is no ore, or none.
local function ore_furnace(c, item, near)
  if not M.KEEP_NONE[item] then
    return nil
  end
  return OreFurnace.nearest(c, item, near or c.entity.position, M.RADIUS, function()
    return false
  end)
end

-- The chest that relieves her of `item` now (no back-offs): the nearest role chest of it
-- within RADIUS of `near` (default her), else the nearest anywhere on the surface -- she
-- walks there --, else for an ore the nearest furnace smelting it (ore_furnace); with none
-- that has room Python is asked for a surplus chest (ask_planner; an ore waits for a
-- furnace instead -- module header), her inventory reported when at its floor, and nil
-- returned. For commands/clearing.lua (her
-- inventory full mid-clearing) and commands/upkeep_relief.lua (a full furnace's output,
-- `near` the furnace).
function M.relief_chest(cid, c, item, count, near)
  local chest = store_for(c, item, {}, near)
    or store_anywhere(c, item, {}, near)
    or ore_furnace(c, item, near)
  if chest then
    return chest
  end
  if not M.KEEP_NONE[item] then
    ask_planner(cid, item, count)
  end
  -- (a character with no main inventory has none to report)
  local inv = c.entity.get_main_inventory()
  if inv then
    InvWatch.report(cid, inv)
  end
  return nil
end

-- The items above a stack she may put away: M.ITEMS and every other kind she holds but
-- the upkeep's own fuels.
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
      and not M.NOT_SURPLUS[it.name]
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

-- The item's keep (in stacks) and its target after a deposit (in items).
local function keep_of(item, stack)
  local keep = prototypes.item[item].place_result and M.PLACEABLE_KEEP or M.KEEP_SHARE
  if Stock.is_stock_item(item) then
    keep = M.STOCK_KEEP
  end
  -- (down to TARGET_SHARE of a stack below its keep: 0.7 a stack, 1.7 for a
  -- placeable item; a KEEP_NONE item all of it)
  local target = math.floor((keep - M.KEEP_SHARE + M.TARGET_SHARE) * stack)
  if M.KEEP_NONE[item] then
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
-- one -- the search held off, logged once; no chest asked of Python.
local function wait_for_furnace(k, item, have)
  k.s.search[k.cid][item] = game.tick + NOSTORE_RESEARCH_TICKS
  k.log_once(
    "ore_wait",
    k.cid,
    item,
    NOSTORE_LOG_TICKS,
    string.format(
      "upkeep surplus: %d %s on hand and no furnace within %d tiles smelting it has room -- "
        .. "it waits for one (at her inventory's floor the emergency surplus chest takes it)",
      have,
      item,
      M.RADIUS
    )
  )
end

-- Her surplus of `item` has a chest with room only beyond RADIUS (`far`): no trip for a
-- surplus that is no need -- she puts it away once she comes within RADIUS of a chest, when
-- her inventory turns tight (judge_item) or when room is asked of her (judge_room makes
-- the trip); the search held off, logged.
local function wait_until_near(k, item, far, have)
  k.s.search[k.cid][item] = game.tick + NOSTORE_RESEARCH_TICKS
  k.log_once(
    "far_chest",
    k.cid,
    item,
    NOSTORE_LOG_TICKS,
    string.format(
      "upkeep surplus: %d %s on hand (above its keep); its chest with room at (%.1f,%.1f) "
        .. "lies %d tiles away -- put away when she is near or room is asked",
      have,
      item,
      far.position.x,
      far.position.y,
      math.floor(u.distance(k.c.entity.position, far.position))
    )
  )
end

-- Where her surplus of `item` goes: its store or surplus chest (store_for), else, for an
-- ore she keeps none of, the nearest furnace smelting it (ore_furnace.lua, P16) -- not
-- held off; nil when none.
local function target_for(k, item)
  local box = store_for(k.c, item, k.off)
  if box or not M.KEEP_NONE[item] then
    return box
  end
  return OreFurnace.nearest(k.c, item, k.c.entity.position, M.RADIUS, function(e)
    local until_tick = k.off[pos_key(e) .. "|" .. item]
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
  }, "upkeep", M.PRIORITY)
  if r.task_id then
    k.mine[item] = r.task_id
    k.into[item] = pos_key(box)
    k.open = k.open + 1
  else
    u.log_error("upkeep surplus: submit for " .. item .. " failed: " .. tostring(r.error), "upkeep")
  end
end

-- Her surplus of `item` (above its keep) is wanted out; a deposit task submitted when none
-- is open, a task slot is free and its chest search is not held off.
local function judge_item(k, item)
  local stack = prototypes.item[item].stack_size
  local have = free_of(k, item)
  local keep, target = keep_of(item, stack)
  if have <= keep * stack then
    return
  end
  local surplus = have - target
  k.wanted[item] = surplus
  -- (her inventory tight -- inventory_watch.FLOOR empty slots or fewer: the surplus is a
  -- need now, a far chest is walked to and its search not held off)
  local tight = k.inv.count_empty_stacks() <= InvWatch.FLOOR
  local next_search = per(k.s.search, k.cid)[item]
  local held = next_search and game.tick < next_search and not tight
  if k.mine[item] or k.open >= M.MAX_TASKS or held then
    return
  end
  -- (the surface searched once: a far chest is walked to only while she is tight)
  local box = target_for(k, item)
  local far = not box and store_anywhere(k.c, item, k.off)
  if tight and far then
    box, far = far, nil
  end
  if box then
    submit_deposit(k, item, surplus, box)
    return
  end
  if far then
    wait_until_near(k, item, far, have)
    return
  end
  if M.KEEP_NONE[item] then
    wait_for_furnace(k, item, have)
  else
    ask_for_store(k, item, surplus, have)
  end
  InvWatch.report(k.cid, k.inv)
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
-- logged, her inventory reported when at its floor).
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
    local box = target_for(k, cand.item) or store_anywhere(k.c, cand.item, k.off)
    if box then
      local n = Room.amount(cand, r, k.inv)
      k.wanted[cand.item] = n
      submit_deposit(k, cand.item, n, box)
      return
    end
  end
  r.next_try = game.tick + NOSTORE_RESEARCH_TICKS
  InvWatch.report(k.cid, k.inv)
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

-- The surplus scan of one companion (module header): each item above its keep put into a
-- store (not while a build of hers is ready), a room request served, the open tasks no
-- longer wanted cancelled.
function M.scan(cid, c, acting, log_once)
  local s = M.init()
  local mine, into, off = per(s.tasks, cid), per(s.into, cid), per(s.backoff, cid)
  prune(cid, s, mine)
  local building = Stock.building(cid)
  local wanted = {}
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
    into = into,
    off = off,
    open = open,
    wanted = wanted,
    log_once = log_once,
  }
  if not building then
    for _, item in ipairs(surplus_items(k.inv)) do
      judge_item(k, item)
    end
  end
  judge_room(k)
  -- open tasks no longer wanted (the surplus gone, or a build became ready) cancelled
  -- unless being acted on
  for item, task_id in pairs(mine) do
    if not wanted[item] and not acting(task_id) then
      ledger.cancel_task(
        task_id,
        building and "upkeep surplus: a build is ready" or "upkeep surplus: no longer needed"
      )
      storage.tasks[task_id] = nil
      mine[item] = nil
      into[item] = nil
    end
  end
end

-- Whether the companion has surplus task records left (upkeep.tick: cleaned up while
-- off).
function M.has_tasks(cid)
  local s = storage.upkeep and storage.upkeep.surplus
  return s ~= nil and s.tasks[cid] ~= nil and next(s.tasks[cid]) ~= nil
end

-- Upkeep switched off: its open surplus tasks not being acted on cancelled; the record
-- of one being acted on is cleared by a later call once it ended; its back-offs dropped.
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
end

return M

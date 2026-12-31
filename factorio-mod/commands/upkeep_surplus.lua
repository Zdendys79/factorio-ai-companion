-- Her surplus put away (factorio-ai docs/stores_and_buffers.md; docs/game_principles.md P8). Called by
-- the upkeep's scan (commands/upkeep.lua) every SCAN_TICKS for a companion with upkeep on.
--
-- What is surplus: of every item she holds, less what open tasks reserved, what lies above its keep --
-- what she holds at most while she supplies nothing (upkeep_need.idle_stacks: two stacks of every
-- material and intermediate; ore ORE_STACKS; modules none; coal and wood upkeep_fuel_keep's) -- raised by
-- what stays with her beyond it (upkeep_kept_back.lua): what a ready build / relocate / dismantle task
-- of hers still places or crafts its parts from, coal and wood among them, and what a clearing asks her
-- to carry. The rest goes, down to MARGIN of a stack below that keep -- also while a build is
-- ready, as the build queue keeps one ready nearly all the time. What the controller holds
-- (controller_hold.lua, /fac_upkeep_hold: parts made ahead for a build of several steps, a build's
-- fetched stock, owner "queue" the queued builds' claims) is none until its deadline.
-- Where it goes, by chest role (chest_roles.lua): into the item's store while it has room; only with
-- every store of it full (or none) into a surplus chest of it at a consumer or a belt's start, else --
-- a material without a site of its own (P9: surplus_target.lua) -- a central one; the nearest within
-- RADIUS in each rank; never a chest without a role, nor one marked the
-- controller's own; with none of it with room within RADIUS, the best one anywhere on the
-- surface (P8: a far chest is a valid target -- the put-away's growing priority decides
-- when she walks there). With
-- none with room anywhere on the surface the item is named to Python in the status until a search
-- finds one or the surplus is gone (upkeep_surplus_ask; logged once per NOSTORE_LOG_TICKS; a
-- chest is full whether in her reach or not: P8, P9); while one with room is only closed to her
-- (item_sources.open_place: a danger, no walk reached it) the surplus waits for it, logged with
-- why, and nothing is asked. One "insert"
-- task per item (MAX_TASKS in all). Its priority (P8, Zdendys: the put-away's time counts
-- from when the surplus first rose above her keep, is never reset while it stays above it
-- and raises the priority exponentially): PRIORITY doubled every DOUBLING_TICKS since the
-- item's surplus-since tick (put_away_priority), kept up to date on every scan -- a
-- re-submitted task keeps its age; only a surplus fallen to the keep clears the tick. An open
-- deposit, walked to or not, is capped every scan at what may go now, cancelled with none
-- (upkeep_surplus_open.lua: a hold that came after it was planned). A failed task holds its chest
-- off for that item (upkeep_part.hold_off).
-- An ore (ORES) with no store or surplus chest within RADIUS goes into the nearest
-- furnace smelting it (ore_furnace.lua; P16); with no such furnace, or every one full, it
-- waits for one, logged, and its surplus chest is asked of Python -- P9: the ore's surplus
-- chest with a furnace of its own at its plate's chain start (factorio-ai
-- src/rl/ore_station_ops.py). Any surplus no target takes while her
-- inventory is at its floor (inventory_watch.FLOOR) goes into a central chest of it that stands
-- (surplus_target.central_for), else into an emergency surplus chest the mod
-- places itself (upkeep_emergency.lua), its role set for the item, so the next put-away finds
-- it. Nothing is discarded.
-- A room request (upkeep_room.lua: an ensure_item step, a walk or the controller waiting
-- for empty slots) puts away the item she holds most stacks of beyond those same needs, also while a
-- build of hers is ready; a clearing whose inventory is full takes the same answer to its chest itself
-- (room_offer).
local u = require("commands.init")
local ledger = require("commands.task_pool_ledger")
local Part = require("commands.upkeep_part")
local BackOff = require("commands.back_off")
local Stock = require("commands.upkeep_stock")
local KeptBack = require("commands.upkeep_kept_back")
local Ask = require("commands.upkeep_surplus_ask")
local Hold = require("commands.controller_hold")
local FuelKeep = require("commands.upkeep_fuel_keep")
local Need = require("commands.upkeep_need")
local OreFurnace = require("commands.ore_furnace")
local Room = require("commands.upkeep_room")
local InvWatch = require("commands.inventory_watch")
local Emergency = require("commands.upkeep_emergency")
local Target = require("commands.surplus_target")
local pos_key = require("commands.map_keys").pos_key
local priority = require("commands.priority")
local Open = require("commands.upkeep_surplus_open")
local free_of, kept_back = KeptBack.free_of, KeptBack.kept_back

local M = {}

M.ITEMS = { "stone", "iron-ore", "copper-ore" }
-- the fuels have keeps of their own (commands/upkeep_fuel_keep.lua: no coal is put away while she
-- feeds burners by hand)
local FUELS = { coal = true, wood = true }
-- the ores, for a feed she does by hand: beyond what tasks reserved and the controller holds she
-- carries ORE_STACKS of each before a walk to put them away (P8)
M.ORE_STACKS = 1
M.ORES = { ["iron-ore"] = true, ["copper-ore"] = true }
-- the item types she keeps none of: a module is made for a machine's slot, never
-- carried (factorio-ai P10, P8: one taken out of a drill for a higher level goes to a store
-- from the first one; Python holds those it fetched for the drills: /fac_upkeep_hold)
M.KEEP_NONE_TYPES = { module = true }
-- a deposit ends this share of a stack below the keep: a few items more ask for no further walk
M.MARGIN = 0.3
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
local NOSTORE_LOG_TICKS = Ask.LOG_TICKS
local NOSTORE_RESEARCH_TICKS = Ask.RESEARCH_TICKS
-- a room request tries this many of her most held items a scan (each a search)
local ROOM_TRIES = 3
-- its log books (pruned by the upkeep with its own: commands/upkeep.lua LOG_BOOKS)
M.LOG_BOOKS = {
  nostore = NOSTORE_LOG_TICKS,
  noroom = NOSTORE_LOG_TICKS,
  ore_wait = NOSTORE_LOG_TICKS,
  closed = NOSTORE_LOG_TICKS,
}

function M.init()
  -- storage.upkeep.surplus = {tasks = {[cid] = {[item] = task_id}}, into = {[cid] =
  --   {[item] = "x,y"}}, backoff = {[cid] = {["x,y|item"] = its hold (upkeep_part.hold_off)}},
  --   search = {[cid] = {[item] = the wait of its next store search (back_off)}}, hold = {[cid] =
  --   {[item] = {count, until}}} (controller_hold.lua), emergency = {[cid] = the wait of the
  --   next emergency chest's try} (upkeep_emergency.lua), since = {[cid] = {[item] = the
  --   tick her surplus of it rose above its keep}}}
  return Part.record(
    "surplus",
    { "tasks", "into", "backoff", "search", "asked", "hold", "emergency", "since" }
  )
end

-- The chest that relieves a full output of `item` at `near` (default: where she is) now (no
-- back-offs): the nearest role chest of it within RADIUS, else the nearest anywhere on the surface --
-- she walks there --, else for an ore the nearest furnace smelting it (ore_furnace); nil with none that
-- has room for `least` (upkeep_surplus_ask.nowhere). For commands/upkeep_relief.lua (a full furnace's output
-- or a
-- unit's full output chest) -- the chests ranked by surplus_target.relief_rank (where the builds fetch
-- from first; a better rank anywhere before a worse one near: relief_for).
function M.relief_chest(cid, c, item, count, near, least)
  local chest, closed = Target.relief_for(c, item, near, least)
  chest = chest or (M.ORES[item] and Target.ore_furnace(c, item, near, nil, least))
  if chest then
    Ask.found(cid, item)
    return chest
  end
  Ask.nowhere(cid, item, count, closed)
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
    if not seen[it.name] and prototypes.item[it.name] then
      out[#out + 1] = it.name
      seen[it.name] = true
    end
  end
  return out
end

-- A fuel's keep (in stacks; nil: none of it put away now) and its target (in items).
local function fuel_keep_of(k, item, stack)
  local keep = FuelKeep.keep(k.c, item)
  return keep and keep / stack, keep and math.max(0, math.floor(keep - M.MARGIN * stack))
end

-- The item's keep (in stacks; nil: not put away now) and its target after a deposit (in
-- items).
local function keep_of(k, item, stack)
  if FUELS[item] then
    return fuel_keep_of(k, item, stack)
  end
  if M.KEEP_NONE_TYPES[prototypes.item[item].type] then
    return 0, 0
  end
  local keep = M.ORES[item] and M.ORE_STACKS or Need.idle_stacks(item)
  return keep, math.floor((keep - M.MARGIN) * stack)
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
  local book = Part.per(k.s.since, k.cid)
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
  return Part.per(k.s.since, k.cid)[item] or game.tick
end

-- Task `task_id` booked as this part's put-away of `item` into `at` ("x,y") of its `kind`
-- ("surplus" or "room": what it is kept to -- upkeep_surplus_open), aged from the item's
-- surplus-since tick (priority.task_aged: this task's one aging rule).
local function book_task(k, item, task_id, at, kind)
  k.mine[item] = task_id
  k.into[item] = at
  k.open = k.open + 1
  local t = storage.tasks[task_id]
  t.put_away = kind
  t.aged_from = aged_from(k, item)
  t.priority = put_away_priority(t.aged_from)
end

-- Where her surplus of `item` goes: its store or surplus chest (store_for), else, for an
-- ore, the nearest furnace smelting it (ore_furnace.lua, P16), else a chest
-- anywhere on the surface, at her inventory's floor a central one too -- not held off; or nil, and why
-- one with room is closed to her.
local function target_for(k, item)
  local box = Target.store_for(k.c, item, k.off)
    or (M.ORES[item] and Target.ore_furnace(k.c, item, nil, k.off))
  if box then
    return box
  end
  local far, closed = Target.store_anywhere(k.c, item, k.off)
  far = far or (InvWatch.tight(k.inv) and Target.central_for(k.c, item, k.off)) or nil
  return far, closed
end

-- How many of `item` the target `box` takes now (a chest, or a furnace's input).
function M.room_in(box, item)
  if box.type == "furnace" then
    return OreFurnace.room(box, item)
  end
  return box.get_inventory(defines.inventory.chest).get_insertable_count(item)
end

-- A task putting her surplus of `item` into the chest (or furnace) `box` (`kind`: book_task).
local function submit_deposit(k, item, surplus, box, kind)
  local count = math.min(surplus, M.room_in(box, item))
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
  Ask.found(k.cid, item)
  if r.task_id then
    book_task(k, item, r.task_id, pos_key(box.position), kind)
  else
    u.log_error("upkeep surplus: submit for " .. item .. " failed: " .. tostring(r.error), "upkeep")
  end
end

-- `count` of `item` no target takes while her inventory is tight: into an emergency surplus
-- chest of the mod's (upkeep_emergency.lua), its task booked as this part's own (`kind`: the
-- put-away it serves, book_task).
local function to_emergency_chest(k, item, count, kind)
  local p = put_away_priority(aged_from(k, item))
  local task_id, at = Emergency.submit(k.cid, k.c, item, count, k.s.emergency, p)
  if task_id then
    book_task(k, item, task_id, at, kind)
  end
end

-- No target takes her `surplus` of `item` (she has `have` free): it waits for the chest closed to
-- her (`closed`: why), or a further chest is asked of Python; at her inventory's floor the mod's
-- own emergency chest takes it either way.
local function no_target(k, item, surplus, have, closed)
  if closed then
    Ask.hold_search(k, item)
    Ask.closed(k.cid, item, closed)
  elseif M.ORES[item] then
    Ask.ore_wait(k, item, surplus, have, M.RADIUS)
  else
    Ask.no_store(k, item, surplus, have)
  end
  if InvWatch.tight(k.inv) then
    to_emergency_chest(k, item, surplus, "surplus")
  end
end

-- Her surplus of `item` -- above its keep and what stays with her beyond it (kept_back; its
-- surplus-since tick is noted above the keep alone) -- is wanted out; a deposit task submitted when
-- none is open, a task slot is free and its chest search is not held off.
local function judge_item(k, item)
  local stack = prototypes.item[item].stack_size
  local have = free_of(k, item)
  local keep, target = keep_of(k, item, stack)
  -- (no keep now -- a fuel none of which is put away now: no surplus, its time cleared)
  note_since(k, item, keep ~= nil and have > keep * stack)
  if not keep then
    return
  end
  local kept = kept_back(k, item)
  if have <= keep * stack + kept then
    return
  end
  local surplus = have - target - kept
  k.wanted[item] = surplus
  -- (her inventory tight: the surplus is a need now, its search not held off)
  local tight = InvWatch.tight(k.inv)
  local search = Part.per(k.s.search, k.cid)
  local held = BackOff.held(search, item) and not tight
  if k.mine[item] or k.open >= M.MAX_TASKS or held then
    return
  end
  local box, closed = target_for(k, item)
  if box then
    submit_deposit(k, item, surplus, box, "surplus")
    return
  end
  no_target(k, item, surplus, have, closed)
end

-- What a room put-away leaves of `item`, or nil when none of it may go: a stock item her working stock
-- (upkeep_need.WORKING_STACKS); coal what upkeep_fuel_keep.room_keep leaves her, wood too for a clearing
-- (`k.clearing`), which fells her full of it, while a request leaves it to her surplus; any other none.
local function room_floor(k, item)
  if FUELS[item] then
    return (item == "coal" or k.clearing) and FuelKeep.room_keep(k.c, item) or nil
  end
  return Stock.is_stock_item(item) and Need.WORKING_STACKS * prototypes.item[item].stack_size or 0
end

-- What of `item` may go to make room (0: none): beyond its floor and what stays with her (kept_back),
-- nothing a waiting ensure_item step still needs (upkeep_room.protected) -- the one answer for a room
-- request, its open deposit and a clearing.
local function spare_for_room(k, item)
  local floor = room_floor(k, item)
  if not floor or k.protected[item] then
    return 0
  end
  return math.max(0, free_of(k, item) - floor - kept_back(k, item))
end

-- What may go to make room, most stacks first (upkeep_room.candidates) -- the coal she feeds the burners
-- with last: it is carried for a use, the rest is not.
local function room_candidates(k)
  local last = FuelKeep.feeds_with(k.c) and "coal" or nil
  return Room.candidates(k.inv, function(item)
    return spare_for_room(k, item)
  end, last)
end

-- How much of the candidate `cand` goes for the request `r` ({slots}: the empty slots asked for): of the
-- coal she feeds the burners with enough for the share of her slots kept free for building, so that she
-- does not go to a chest with each stack of it.
local function room_amount(k, cand, r)
  local kept_free = cand.last and math.ceil(#k.inv * Need.FREE_SHARE) or 0
  return Room.amount(cand, { slots = math.max(r.slots, kept_free) }, k.inv)
end

-- The candidate of `cands` that frees the most slots: the first, or the coal at their end.
local function most_held(cands)
  local first, last = cands[1], cands[#cands]
  return last.last and last.stacks > first.stacks and last or first
end

-- The first candidate of `cands` a target takes -- of the ROOM_TRIES most held, then the coal she feeds
-- with --, and that target -- or nil, nil and why a chest with room for the most held one is closed to her
-- (each one's told).
local function first_taken(k, cands)
  local first_closed
  for i, cand in ipairs(cands) do
    local tried = i <= ROOM_TRIES or cand.last
    local box, closed
    if tried then
      box, closed = target_for(k, cand.item)
    end
    if box then
      return cand, box
    end
    if closed then
      Ask.closed(k.cid, cand.item, closed)
      first_closed = first_closed or (i == 1 and closed or nil)
    end
  end
  return nil, nil, first_closed
end

-- (why nothing may go to make room)
M.ALL_STAYS = "fuels, a build's or a clearing's needs, stock at its floor"

-- An open room request (upkeep_room.lua; `k.room_open`: a room deposit stays wanted while one
-- is open): one deposit at a time -- a deposit under way frees room too, else the item she
-- holds most stacks of that a target takes (at most ROOM_TRIES items a scan; none taking any:
-- not tried again for NOSTORE_RESEARCH_TICKS, logged; at her inventory's floor the item she
-- holds most of goes into an emergency chest).
local function judge_room(k)
  local r = Room.open(k.cid, k.inv)
  k.room_open = r ~= nil
  if not r or game.tick < (r.next_try or 0) or next(k.mine) then
    return
  end
  local cands = room_candidates(k)
  if #cands == 0 then
    local why = Room.drop(k.cid, "nothing she holds may go (" .. M.ALL_STAYS .. ")")
    k.log_once("noroom", k.cid, "nothing may go", NOSTORE_LOG_TICKS, why)
    return
  end
  local cand, box = first_taken(k, cands)
  if box then
    submit_deposit(k, cand.item, room_amount(k, cand, r), box, "room")
    return
  end
  r.next_try = game.tick + NOSTORE_RESEARCH_TICKS
  local most = most_held(cands)
  if InvWatch.tight(k.inv) then
    to_emergency_chest(k, most.item, room_amount(k, most, r), "room")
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
-- them.
local function forget_unjudged(k)
  local book = Part.per(k.s.since, k.cid)
  for item in pairs(book) do
    if not k.judged[item] then
      book[item] = nil
    end
  end
end

-- An open deposit of `item` (task `t`) as upkeep_surplus_open.refresh keeps it: whether it is
-- still wanted -- a room one while a room request is open, a surplus one while this scan found
-- the item above its keep --, what of the item may go now by its current keep -- her free count
-- as a room request gives it (spare_for_room), or above the keep's target and what stays with her
-- (kept_back; none of a fuel with no keep now) -- and why none may (the cancel's reason).
local function deposit_of(k)
  return function(item, t)
    if t.put_away == "room" then
      return k.room_open, spare_for_room(k, item), "the room floor or a build's need"
    end
    local _, target = keep_of(k, item, prototypes.item[item].stack_size)
    if not target then
      return false, 0, "no fuel keep of it now"
    end
    local kept = kept_back(k, item)
    local why = Hold.held(k.cid, item) > 0 and "a build's hold" or "its keep"
    why = kept > 0 and "a ready build's part or a clearing's need" or why
    return k.wanted[item] ~= nil, free_of(k, item) - target - kept, why
  end
end

-- An open task's priority kept up to date (aged from the item's surplus-since tick).
local function aged_of(k)
  return function(item, t)
    t.aged_from = Part.per(k.s.since, k.cid)[item] or t.aged_from
    t.priority = put_away_priority(t.aged_from)
  end
end

-- The record of one look at companion `cid`'s inventory: this part's books of her, what her ready
-- builds need of it (parts) and what no room put-away takes (protected).
local function look_at(cid, c)
  local s = M.init()
  local k = {
    s = s,
    cid = cid,
    c = c,
    inv = c.entity.get_main_inventory(),
    mine = Part.per(s.tasks, cid),
    into = Part.per(s.into, cid),
    off = Part.per(s.backoff, cid),
    protected = Room.protected(cid),
  }
  k.parts = KeptBack.parts_of(k)
  return k
end

-- The surplus scan of one companion (module header): each item above its keep put into a
-- store -- of what a ready build of hers places or crafts its parts from only the rest --, a room
-- request served, the open tasks kept to what may go now (upkeep_surplus_open.refresh).
-- `acting(task_id)`: whether that task is her current step; `log_once(book, cid, key, every,
-- msg)`: the upkeep's log books.
function M.scan(cid, c, acting, log_once)
  local k = look_at(cid, c)
  k.wanted, k.judged, k.log_once = {}, {}, log_once
  Part.prune(k, k.into, "surplus: the deposit")
  k.open = Part.open_count(k.mine)
  for _, item in ipairs(surplus_items(k.inv)) do
    judge_item(k, item)
  end
  forget_unjudged(k)
  judge_room(k)
  Open.refresh(k, acting, next(k.parts) ~= nil, deposit_of(k), aged_of(k))
end

-- The offer `before` a clearing walked for as one of room_candidates, and its chest, while some of its
-- item may still go and that chest takes it: a better chest seen from there does not turn her round.
local function still_taken(k, before)
  local box = before and before.box
  local free = box and box.valid and spare_for_room(k, before.item) or 0
  if free > 0 and M.room_in(box, before.item) > 0 then
    return { item = before.item, free = free, last = before.last }, box
  end
  return nil
end

-- The offer of the candidate `cand` into `box`: all that may go beyond what her stock is filled up to
-- (upkeep_need.STOCK_TARGET_SHARE; an ore, a module: beyond none), at least a slot's worth -- she is in
-- the middle of a job, so one trip frees what it can --, and enough for `slots` empty ones in all; of the
-- coal she feeds the burners with what room_amount gives.
local function offer_into(k, cand, box, slots)
  local asked = room_amount(k, cand, { slots = slots or 1 })
  if cand.last then
    return { item = cand.item, count = asked, box = box, last = true }
  end
  local stack = prototypes.item[cand.item].stack_size
  local _, target = keep_of(k, cand.item, stack)
  local left = math.min(target or 0, math.floor(Need.STOCK_TARGET_SHARE * stack))
  local above = free_of(k, cand.item) - kept_back(k, cand.item) - left
  local count = math.min(cand.free, math.max(above, asked))
  return { item = cand.item, count = count, box = box }
end

-- What a clearing whose inventory is full puts away itself (commands/clearing.lua: its own task or build
-- runs on, no put-away task could start before it): {item, count, box} -- what may go as a room request
-- gives it, the fuels above their keeps too, into the chest it would go to, one held off after a failed
-- deposit too (P9: no further chest is wanted while it has room), or on into the chest of the offer
-- `before` (still_taken); `slots`: the empty slots its obstacle takes (nil: one). No `box`: none takes it
-- now (upkeep_surplus_ask.nowhere: a chest asked of Python). nil: nothing she holds may go (ALL_STAYS), or
-- only the coal she feeds the burners with and no chest takes it: her upkeep sets one up for a request
-- (judge_room), she does not wait for the planner's.
function M.room_offer(cid, c, before, slots)
  local k = look_at(cid, c)
  k.clearing, k.off = true, {}
  local walked_for, chest = still_taken(k, before)
  if chest then
    return offer_into(k, walked_for, chest, slots)
  end
  local cands = room_candidates(k)
  if #cands == 0 then
    return nil
  end
  local cand, box, closed = first_taken(k, cands)
  if box then
    Ask.found(cid, cand.item)
    return offer_into(k, cand, box, slots)
  end
  if cands[1].last then
    return nil
  end
  Ask.nowhere(cid, cands[1].item, cands[1].free, closed)
  return { item = cands[1].item, count = cands[1].free }
end

-- Whether the companion has surplus task records left (upkeep.tick: cleaned up while
-- off).
function M.has_tasks(cid)
  return Part.has_tasks("surplus", cid)
end

-- Upkeep switched off: its open surplus tasks not being acted on cancelled; the record
-- of one being acted on is cleared by a later call once it ended; its back-offs dropped. Its
-- surplus-since ticks stand: only a surplus fallen to the keep starts the time anew (P8).
function M.stop(cid, acting)
  local s = M.init()
  local into = Part.per(s.into, cid)
  Part.stop(Part.per(s.tasks, cid), acting, function(item)
    into[item] = nil
  end)
  s.backoff[cid] = nil
  s.search[cid] = nil
end

return M

-- Getting material for the fuel upkeep (Zdendys: when she lacks the material to supply
-- a production or a chest no belt with it reaches yet, getting it is an action of its
-- own; its priority grows with the shortage in her inventory and in the production and
-- falls with the distance to the source that covers it). Called by commands/upkeep.lua's
-- scan with the needs she had no free coal for.
--
-- - p = log2(S) + log2(T / max(1, t)): S = the coal those needs want beyond her free
--   coal (at least 1 -- "missing" is never zero), t and T = the time left and the own
--   target (min(TARGET_S, what its full slot / chest lasts)) of the most urgent of
--   them (the least t / T); the task pool's scheduler then raises it by nearness to
--   the source (p ^ (1 / (distance + 1))).
-- - S counts her coal under her floor too. The source: a coal store within
--   SOURCE_RADIUS of her -- a plain chest by its store share (item_sources.share_of:
--   a coal drill's output chest, less what its partner's inserter keeps -- a coal
--   pair's, a coal-row unit's; any other chest no inserter picks from), never a fuel
--   chest the upkeep fills: the nearest whose share covers max(S, the least), else the
--   largest of at least the least -- min(S, MIN_TAKE) while a need is urgent (under
--   T / 2: a starving burner takes what a drill's chest has), min(the amount,
--   CALM_TAKE) else -- taken by a "take" step. Zdendys 2026-11-09: no material is
--   mined by hand once a drill of it can be had -- with a coal drill of her force
--   within SOURCE_RADIUS mining now (working, at low power, its output full) into a
--   plain chest that is a store of it (commands/supply_stores.lua can_be_had), and no
--   store, she mines nothing: the shortage is logged
--   ([SUPPLY_SHORT], once per SUPPLY_LOG_TICKS) and reported (supply_stores.report, until
--   the next search SHORT_HOLD_TICKS later -- Python plans more coal drills with
--   chests). Only while no such drill can be had (before the first, every one dry or
--   without power, none with a chest) she mines it by hand -- that shortage reported
--   too (mining, kept supply_stores.KEEP_TICKS) (an
--   ensure_item step, the nearest patch: no_pull -- no chest near her is emptied
--   first -- and raw -- the target counts all the coal she holds, so reservations made
--   while she mines do not move it). A walk of 150 tiles takes ~20 s, mining 100 coal
--   by hand ~200 s. Belts are left alone: they carry coal to the production.
-- - She fetches, from the stores, as much coal as she can carry (Zdendys 2026-12-10: "dokud
--   je pomocnice v rezimu rucni doplneni ma nosit tolik, co unese ... treba 3/4 inventare";
--   "teprve kdyz ji uhli v inventari dojde mela by jit znovu vycistit truhly"): her coal up
--   to CARRY_SHARE of her inventory's slots, not into the last FREE_SHARE of her slots
--   (room for the builds) -- yet always the need's S, a starving burner first; a fetch is
--   made only for burners and fuel chests she serves by hand, so its load is that mode's;
--   from the stores nearest her in one trip (geometry.route), each emptied of its store share,
--   until that load is reached or no store holds more -- a burner about to go dry, or a plant
--   about to go dark, that she can fuel comes in between two stores (yields_to_dry); mining (P3:
--   by hand only what a task needs, never her stock), what the needs burn up to their targets less
--   her free coal, at most MINE_CHUNK at a time (the burners' tasks wait while she mines).
--   No new fetch while one of her open upkeep tasks holds coal reserved and the scheduler
--   would pick it before the fetch (its effective priority from where she stands at least
--   the fetch's p): that delivery comes first.
-- - One fetch task per companion (kind "upkeep"); what the other companions' open fetches
--   bring counts against her shortage (the base's burners are everyone's: no two walk for
--   one shortage); its priority kept up to date while she is short; withdrawn (unless being
--   acted on) once she is not. A failed take leaves its store out BAD_STORE_TICKS (the next
--   fetch goes to another store); a failed mining holds fetching off FAIL_BACKOFF_TICKS.
local u = require("commands.init")
local base_map = require("commands.base_map")
local ledger = require("commands.task_pool_ledger")
local R = require("commands.reservations")
local priority = require("commands.priority")
local geometry = require("commands.geometry")
local Sources = require("commands.item_sources")
local Stores = require("commands.supply_stores")
local Need = require("commands.upkeep_need")
local Fetched = require("commands.upkeep_fetched")
local pos_key = require("commands.map_keys").pos_key

local M = {}

-- what her coal may fill of her inventory's slots while she serves burners by hand, and the
-- share of her slots a fetch always leaves free (her builds' room)
M.CARRY_SHARE = 0.75
M.FREE_SHARE = 0.25
-- coal she mines by hand in one fetch at most: ~50 s, the burners' tasks wait while she
-- mines; a next fetch follows while she is still short
M.MINE_CHUNK = 25
-- a store whose share is less than min(S, this) is passed over while a need is urgent
-- (under half the target: a starving burner takes what a drill's chest has); else less
-- than min(the amount fetched, CALM_TAKE): no trip for a few coal with time left
M.MIN_TAKE = 5
M.CALM_TAKE = 25
-- (the drills' chests are her only source once a drill stands: a far one too -- a walk
-- of 300 tiles ~40 s; whether a drill can be had: commands/supply_stores.lua)
M.SOURCE_RADIUS = Stores.RADIUS
-- the [SUPPLY_SHORT] log at most this often (its book pruned by commands/upkeep.lua)
local SUPPLY_LOG_TICKS = 18000
M.LOG_BOOKS = { supply = SUPPLY_LOG_TICKS }
-- after a search found no store, the next search this many ticks later
M.SHORT_HOLD_TICKS = 600
local FAIL_BACKOFF_TICKS = 3600
local BAD_STORE_TICKS = 18000
-- a round under way that gives way to a dry burner is held this long: past the next scan
-- (upkeep.SCAN_TICKS), which holds it again while the burner still waits
local HOLD_TICKS = 180
local STORE_TYPES = { "container" } -- plain chests (logistic chests are the robots')

-- storage.upkeep.fetch = {[cid] = {task_id = id or nil, off_until = tick or nil,
--   bad = {[store key] = tick until it is left out}, reported = true or nil: a search
--   found no store, mined nothing and told so (supply_stores.report), not ended yet; short_until =
--   the tick of the next search after it}
local function book(cid)
  storage.upkeep.fetch = storage.upkeep.fetch or {}
  storage.upkeep.fetch[cid] = storage.upkeep.fetch[cid] or {}
  local b = storage.upkeep.fetch[cid]
  b.bad = b.bad or {}
  b.drill = nil
  return b
end

-- Why the store `chest` (its key `key`) is no source now, nil when it is one, and whether it is only
-- left out for a time: a take failed there (`bad`), or no walk reached it (item_sources).
local function closed_why(chest, key, bad)
  local open, why, for_a_time = Sources.open_place(chest)
  if open and bad[key] and game.tick < bad[key] then
    return "a take from the store at " .. key .. " failed lately", true
  end
  return why, for_a_time
end

-- The stores within SOURCE_RADIUS of her holding `least` of `item`, nearest first ({chest, count: the
-- item in it, d}), without the fuel chests the upkeep fills (`fills`: their keys) and those closed_why
-- names; and of these one that would give `least`: {why, for_a_time}, one left out for a time first,
-- or nil.
local function stores_near(c, item, least, fills, bad)
  local pos = c.entity.position
  local cands, closed = {}, nil
  for _, chest in
    pairs(base_map.find {
      surface = c.entity.surface,
      position = pos,
      radius = M.SOURCE_RADIUS,
      type = STORE_TYPES,
      force = c.entity.force,
    })
  do
    local key = chest.valid and pos_key(chest.position)
    local count = key and chest.get_item_count(item) or 0
    if key and count >= least and not fills[key] then
      local why, for_a_time = closed_why(chest, key, bad)
      if not why then
        cands[#cands + 1] = { chest = chest, count = count, d = u.distance(pos, chest.position) }
      elseif not closed or (for_a_time and not closed.for_a_time) then
        -- (by its store share: a drill's chest at its keep is no store either)
        local gives = Sources.share_of(chest, item) >= least
        closed = gives and { why = why, for_a_time = for_a_time } or closed
      end
    end
  end
  table.sort(cands, function(a, b2)
    return a.d < b2.d
  end)
  return cands, closed
end

-- The store to fetch from: the nearest whose store share covers `full`, else the one with the
-- largest share of at least `least` (a few coal its drill has just refilled are no trip). Returns
-- the chest, its share and stores_near's two answers.
local function nearest_store(c, item, least, full, fills, bad)
  local cands, closed = stores_near(c, item, least, fills, bad)
  local best, best_share = nil, least - 1
  -- (the store share -- area searches -- read only until one covers it)
  for _, cand in ipairs(cands) do
    local share = Sources.share_of(cand.chest, item)
    if share >= full then
      return cand.chest, share, cands, closed
    end
    if share > best_share then
      best, best_share = cand.chest, share
    end
  end
  return best, best_share, cands, closed
end

-- More take steps after the first store's (`first`, whose share `got` is): the other
-- candidates `cands`, nearest first, each with at least CALM_TAKE (no stop for a few
-- coal), until `amount` is reached; optional steps (a store emptied meanwhile does not fail the
-- coal already taken). Returns the steps added and the amount they take.
local function more_takes(first, cands, item, amount, got)
  local steps = {}
  for _, cand in ipairs(cands) do
    if got >= amount then
      break
    end
    -- (the store share is area searches: read only where the chest holds enough at all)
    local holds = cand.chest ~= first and cand.count >= M.CALM_TAKE
    local share = holds and Sources.share_of(cand.chest, item) or 0
    if share >= M.CALM_TAKE then
      local n = math.min(amount - got, share)
      steps[#steps + 1] = {
        type = "take",
        x = cand.chest.position.x,
        y = cand.chest.position.y,
        store = true,
        entity = cand.chest.name,
        item = item,
        count = n,
        optional = true,
      }
      got = got + n
    end
  end
  return steps, got
end

-- The fetch task's steps for `amount` of `item` (she holds `have`): a take at the
-- store nearest_store picks (`need`: the shortage a store should cover; at most its
-- share), else -- only while no drill of it stands
-- (`mine_ok`) -- mining to hold `have + mined`, `mined` = min(amount, to_mine); and how
-- ("take at x,y" / "mine"), and the amount
-- fetched; nil when there is no store and no mining, and stores_near's closed store.
local function fetch_steps(c, item, amount, to_mine, least, need, have, fills, bad, mine_ok)
  local store, share, cands, closed = nearest_store(c, item, least, need, fills, bad)
  if store then
    local n = math.min(amount, share)
    local steps = {
      {
        type = "take",
        x = store.position.x,
        y = store.position.y,
        store = true,
        entity = store.name,
        item = item,
        count = n,
      },
    }
    local more, got = more_takes(store, cands, item, amount, n)
    for _, s in ipairs(more) do
      steps[#steps + 1] = s
    end
    local how = "take at " .. pos_key(store.position) .. (#more > 0 and (" +" .. #more) or "")
    return geometry.route(steps, c.entity.position), how, got
  end
  if not mine_ok then
    return nil, closed
  end
  local mined = math.min(amount, to_mine)
  return { { type = "ensure_item", item = item, count = have + mined, no_pull = true, raw = true } },
    "mine",
    mined
end

-- The coal a fetch may still bring (the module header): her coal up to CARRY_SHARE of her
-- slots, never into the last FREE_SHARE of them -- what a partly filled stack of it takes
-- counted; 0 when she holds that much already.
local function carry_room(inv, item, have)
  local stack = prototypes.item[item].stack_size
  local slots = #inv
  local cap = math.floor(slots * M.CARRY_SHARE) * stack - have
  local partial = (stack - have % stack) % stack
  local free = (inv.count_empty_stacks() - math.ceil(slots * M.FREE_SHARE)) * stack + partial
  return math.max(0, math.min(cap, free))
end

-- The scheduler's effective priority of task `t` (step `s`) from `pos`.
local function effective_from(t, s, pos)
  local p, age = priority.task_aged(t)
  return priority.effective_aged(p, u.distance(pos, { x = s.x, y = s.y }), age)
end

-- Whether one of her open upkeep tasks passes `test`.
local function any_open(cid, test)
  for _, task_id in pairs(storage.upkeep.tasks and storage.upkeep.tasks[cid] or {}) do
    local t = storage.tasks[task_id]
    if t and t.status == "active" and test(t) then
      return true
    end
  end
  return false
end

-- Whether one of her open upkeep tasks still holds `item` reserved (she carries it for that task)
-- AND would be picked before a fetch of priority p (the scheduler's effective priority from where
-- she stands; a fetch's step has no position: its full p) -- that delivery comes first. A far one,
-- outranked by every near build step, does not hold the fetch off while near burners die.
local function delivers_first(cid, c, item, p)
  local pos = c.entity.position
  return any_open(cid, function(t)
    local s = t.steps and t.steps[1]
    if not (t.reserved and s and s.x and s.y) or R.own_unused(t, item) <= 0 then
      return false
    end
    return effective_from(t, s, pos) >= p
  end)
end

-- Why: a round of many stores, each near the last, would outrank a far burner by nearness until its
-- end, though she has coal for that burner since the first store. What: the fetch `t` under way (past
-- its first step) is left out of the picks (task_pool_pick) while one of her open tasks cannot wait
-- for its next store (upkeep_need.cannot_wait), judged at every scan.
local function yields_to_dry(cid, t)
  if not t or (t.cursor or 1) <= 1 then
    return
  end
  local dry = any_open(cid, Need.cannot_wait)
  t.wait_held_until = dry and game.tick + HOLD_TICKS or nil
end

-- A take step `s` that failed with `err` leaves its store out; true when it did. A take
-- that failed for want of room in her inventory says nothing of the store (held off like
-- a failed mining); one holding only its keep now -- its partner's inserter or another task
-- came first -- is left out SHORT_HOLD_TICKS only: its drill refills it.
local function leave_out(b, item, s, err)
  local why = tostring(err)
  if not (s and s.type == "take") or why:find("no room", 1, true) then
    return false
  end
  -- (a fight that held the step says nothing of the store either: tried again once it ends)
  local short = why:find("is no store", 1, true) or why:find("a fight holds the step", 1, true)
  local ticks = short and M.SHORT_HOLD_TICKS or BAD_STORE_TICKS
  b.bad[pos_key(s)] = game.tick + ticks
  local text = "[ai-companion] upkeep: taking %s at %.1f,%.1f failed (%s) -- that store is left out %d ticks"
  log(text:format(item, s.x, s.y, why, ticks))
  return true
end

-- What went wrong in the ended fetch task `t`: a failed take leaves its store out, a failed mining
-- (its gather attempts ran out) or a take that found no room in her inventory holds fetching off.
local function judge_failures(b, item, t)
  for _, err in ipairs(t.step_errors or {}) do
    leave_out(b, item, t.steps[err.step], err.error)
  end
  local s = t.steps and t.steps[t.cursor or 1]
  if t.status == "failed" and not leave_out(b, item, s, t.error) then
    b.off_until = game.tick + FAIL_BACKOFF_TICKS
    local text = "[ai-companion] upkeep: fetching %s failed (%s) -- held off %d ticks"
    log(text:format(item, tostring(t.error), FAIL_BACKOFF_TICKS))
  end
end

-- The expired left-out stores dropped; the ended fetch task forgotten, what it brought booked as the
-- burners' (before the scan places their needs).
function M.settle(cid, c, item)
  local b = book(cid)
  for key, until_tick in pairs(b.bad) do
    if game.tick >= until_tick then
      b.bad[key] = nil
    end
  end
  local t = b.task_id and storage.tasks[b.task_id]
  if not b.task_id or (t and t.status == "active") then
    return
  end
  if t then
    Fetched.book_ended(cid, c.entity.get_main_inventory(), item, t, b.got or 0)
    judge_failures(b, item, t)
  end
  storage.tasks[b.task_id] = nil
  b.task_id = nil
end

-- The place of the fetch task `t` in the one order of her chores (priority.chore_below), by the needs
-- it serves: its priority, their comes_first and the seconds the most urgent lasts.
local function rank_by_needs(t, p, first, t_min)
  t.priority, t.comes_first, t.dry_tick = p, first, Need.dry_tick({ t = t_min })
end

-- No need short any more: the open fetch task is withdrawn, unless it is being acted on or under way
-- (past its first step: the trip's further stores are its load -- P4).
local function withdraw(b, t, item, acting)
  if not t then
    return
  end
  if not acting(b.task_id) and (t.cursor or 1) <= 1 then
    ledger.cancel_task(b.task_id, "upkeep: no longer short of " .. item)
    storage.tasks[b.task_id] = nil
    b.task_id = nil
  end
end

-- The needs summed and the most urgent one (the least time left against its own
-- target): want, t_min, target.
local function most_urgent(short, target_s)
  local want, t_min, target, worst = 0, math.huge, target_s, math.huge
  for _, n in ipairs(short) do
    want = want + n.want
    local nt = n.target or target_s
    local rel = n.t / math.max(1, nt)
    if rel < worst then
      worst, t_min, target = rel, n.t, nt
    end
  end
  return want, t_min, target
end

-- The shortage her last search left is over -- a new search judges it, or no need asks: cleared for
-- the controller when that search reported it, else Python would order drills from an old report. One
-- a waiting task keeps stays the fetch's to end: that task may end without the item.
local function end_shortage(b, cid, item)
  if b.reported and Stores.clear(cid, item) then
    b.reported = nil
  end
  b.short_until = nil
end

-- Whether the fetch is held off this scan (a search that found no store, a failure).
local function held_off(b, cid, item)
  -- (after a search found no store: none again before SHORT_HOLD_TICKS -- a search of
  -- the containers within 300 tiles; the shortage stands meanwhile)
  if b.short_until and game.tick < b.short_until then
    return true
  end
  -- (the shortage is set by this scan's search alone)
  end_shortage(b, cid, item)
  if b.off_until and game.tick < b.off_until then
    return true
  end
  return false
end

-- No source found: the next search held off; a shortage reported and logged unless a store holding
-- enough is only left out for a time (`closed`: stores_near's): coal stands there, so Python is
-- asked for no more drills, and the log says why she waits.
local function no_source(b, cid, item, closed, S, t_min, least, log_once)
  b.short_until = game.tick + M.SHORT_HOLD_TICKS
  if closed and closed.for_a_time then
    local text = "[WHY] upkeep: short of %d %s (%.0f s left), a store holds enough but is left out now: %s"
    text = text:format(S, item, t_min, closed.why)
    log_once("supply", cid, item .. " left out", SUPPLY_LOG_TICKS, text)
    return
  end
  -- (a drill of it stands, no store holds enough: no hand mining -- Zdendys
  -- 2026-11-09; more drills with chests are Python's to plan)
  Stores.report(cid, item, S)
  b.reported = true
  log_once(
    "supply",
    cid,
    item,
    SUPPLY_LOG_TICKS,
    string.format(
      "[SUPPLY_SHORT] upkeep: short of %d %s (%.0f s left) and no "
        .. "store within %d gives %d%s -- a drill of it stands, so no "
        .. "hand mining: more drills with supply chests are needed",
      S,
      item,
      t_min,
      M.SOURCE_RADIUS,
      least,
      closed and " (one is closed to her: " .. closed.why .. ")" or ""
    )
  )
end

-- The fetch task submitted and booked (`how` and `got`: fetch_steps; S, t_min, p: M.update;
-- `first`: the comes_first of the needs it serves, upkeep_need.fetch_first).
local function submit_fetch(b, cid, item, steps, how, got, S, t_min, p, first)
  local r = ledger.submit_task(cid, steps, "upkeep", p)
  if r.task_id then
    b.task_id, b.got = r.task_id, got
    -- (the fuel that comes first, first in the one order: priority.chore_below)
    rank_by_needs(storage.tasks[r.task_id], p, first, t_min)
    -- (mining by hand -- no drill of it to be had: a shortage Python is told of too)
    if how == "mine" then
      Stores.report(cid, item, S, true)
    end
    -- (every one logged: one at a time, a failed one held off -- rare)
    log(
      string.format(
        "[ai-companion] upkeep: fetching %d %s (task %d, %s; short %d, " .. "%.0f s left, p %.2f)",
        got,
        item,
        r.task_id,
        how,
        S,
        t_min,
        p
      )
    )
  else
    u.log_error("upkeep: the fetch submit failed: " .. tostring(r.error), "upkeep")
  end
end

-- What the other companions' open fetches of `item` bring (their books' `got`, each once): the
-- base's shortage they are under way for is covered for companion cid.
local function on_way(cid, item)
  local n = 0
  for other, b in pairs(storage.upkeep.fetch or {}) do
    local t = other ~= cid and b.task_id and storage.tasks[b.task_id]
    local step = t and t.status == "active" and t.steps and t.steps[1]
    if step and step.item == item then
      n = n + (b.got or 0)
    end
  end
  return n
end

-- One scan's getting material for companion cid.
-- short: the needs she had no free coal for ({want = coal wanted, t = seconds left,
-- target = its own target in seconds -- min(T, what its full slot / chest lasts)}); free:
-- her free coal above the floor (never below 0 for what the builds still want: that is not the
-- burners' shortage); fills: the keys of the fuel chests among the needs;
-- acting(task_id): whether that task's step is being acted on;
-- log_once: the upkeep's logger; target_s: the upkeep's target stock in seconds (T,
-- for a need without its own). Returns nothing.
function M.update(cid, c, item, short, free, fills, acting, log_once, target_s)
  local b = book(cid)
  M.settle(cid, c, item)
  local t = b.task_id and storage.tasks[b.task_id]
  yields_to_dry(cid, t)
  if #short == 0 then
    Fetched.clear(cid)
    M.not_due(cid, item)
    withdraw(b, t, item, acting)
    return
  end
  -- (the most urgent need: the least time left against its own target)
  local want, t_min, target = most_urgent(short, target_s)
  -- (her coal under the floor counts too: else a small take leaves her short again at once)
  local S = math.max(1, want - free)
  local p = math.log(S, 2) + math.log(target / math.max(1, t_min), 2)
  local first = Need.fetch_first(short)
  if t then
    rank_by_needs(t, p, first, t_min)
    return
  end
  if held_off(b, cid, item) then
    return
  end
  -- (the shortage less what the other companions' fetches bring: none walks for coal on its way)
  local coming = on_way(cid, item)
  local lacks = want - math.max(0, free) - coming
  if lacks < 1 then
    return
  end
  S = math.max(1, S - coming)
  -- what she carries for an open upkeep task the scheduler would pick first is delivered first
  if delivers_first(cid, c, item, p) then
    return
  end
  local inv = c.entity.get_main_inventory()
  local have = inv.get_item_count(item)
  local amount = math.min(math.max(S, carry_room(inv, item, have)), inv.get_insertable_count(item))
  if amount < 1 then
    log_once(
      "noroom",
      cid,
      "fetch",
      18000,
      "upkeep: short of " .. item .. " but no room in her inventory to fetch it"
    )
    return
  end
  -- mining: what the needs burn up to their targets less her free coal, a chunk at most
  local to_mine = math.min(M.MINE_CHUNK, lacks)
  local least = (t_min < target / 2) and math.min(S, M.MIN_TAKE) or math.min(amount, M.CALM_TAKE)
  local mine_ok = not Stores.can_be_had(cid, c, item)
  local need = math.max(S, least)
  local steps, how, got = fetch_steps(c, item, amount, to_mine, least, need, have, fills, b.bad, mine_ok)
  if not steps then
    no_source(b, cid, item, how, S, t_min, least, log_once) -- (how: the closed store)
    return
  end
  submit_fetch(b, cid, item, steps, how, got, S, t_min, p, first)
end

-- No need is short, or the scan skipped cid's fetch (another task waits for coal and no need comes
-- first): its shortage over, and its open task comes first no more -- a task marked over the chores
-- (priority.chore_below) goes before the rest of the round.
function M.not_due(cid, item)
  local b = storage.upkeep and storage.upkeep.fetch and storage.upkeep.fetch[cid]
  if not b then
    return
  end
  end_shortage(b, cid, item)
  local t = b.task_id and storage.tasks[b.task_id]
  if t then
    t.comes_first, t.dry_tick = nil, nil
  end
end

-- The fetch task of cid for the status: {task_id, priority, how, count = the amount
-- fetched} or nil.
function M.status(cid)
  local b = storage.upkeep and storage.upkeep.fetch and storage.upkeep.fetch[cid]
  local t = b and b.task_id and storage.tasks[b.task_id]
  if not t or t.status ~= "active" then
    return nil
  end
  local s = t.steps[1]
  return { task_id = b.task_id, priority = t.priority, how = s and s.type, count = b.got }
end

-- Withdraw cid's fetch task (upkeep switched off), unless it is being acted on; an ended one
-- forgotten (also called for a companion whose upkeep is off).
function M.cancel(cid, acting)
  Fetched.clear(cid)
  local b = storage.upkeep and storage.upkeep.fetch and storage.upkeep.fetch[cid]
  if not b or not b.task_id then
    return
  end
  local t = storage.tasks[b.task_id]
  if t and t.status == "active" and not acting(b.task_id) then
    ledger.cancel_task(b.task_id, "upkeep switched off")
    storage.tasks[b.task_id] = nil
    b.task_id = nil
  elseif not t or t.status ~= "active" then
    storage.tasks[b.task_id] = nil
    b.task_id = nil
  end
end

return M

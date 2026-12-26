-- Getting material for the fuel upkeep (Zdendys: when she lacks the material to supply
-- a production or a chest no belt with it reaches yet, getting it is an action of its
-- own; its priority grows with the shortage in the production). Called by commands/upkeep.lua's
-- scan with the needs she had no free coal for.
--
-- - p = log2(S) + log2(T / max(1, t)), t and T the time left and the own target (min(TARGET_S, what its
--   full slot / chest lasts)) of the most urgent of them (the least t / T): one round is the fuel of all of
--   them, and its stores lie far, so by the time left of one alone a build's gather beside her always won.
-- - S = the coal those needs want beyond her free coal, her coal under her floor counted too (at least 1).
--   The source: the coal stores near her, chests and full belts' ends (commands/upkeep_fetch_trip.lua),
--   each giving item_sources.MIN_TAKE at least, as for a build; the whole trip may bring as few while a
--   need presses (upkeep_need.presses), with time left only CALM_TAKE or more; further stops: leaves_small.
--   Zdendys 2026-11-09: no material is mined by hand once a drill of it can be had -- with a coal drill
--   of her force that gives her its coal now (commands/supply_stores.lua can_be_had: from its chest or
--   its full belt), and no store, she gets nothing by hand: the shortage is logged
--   ([SUPPLY_SHORT], once per SUPPLY_LOG_TICKS) and reported (supply_stores.report, until
--   the next search SHORT_HOLD_TICKS later -- Python plans more coal drills with
--   chests). Only while no such drill can be had (before the first, every one dry or
--   without power, none with a chest, its belt's consumers taking all) she gets it by hand, wood or the
--   coal itself (commands/upkeep_by_hand.lua; a felling that failed is left out as a store is) --
--   that shortage reported too (mining, kept supply_stores.KEEP_TICKS). A walk of 150 tiles takes ~20 s,
--   mining 100 coal by hand ~200 s. A belt that still moves is left alone: it carries coal to the
--   production.
-- - She fetches, from the stores, as much coal as she can carry (Zdendys 2026-12-10: "dokud
--   je pomocnice v rezimu rucni doplneni ma nosit tolik, co unese ... treba 3/4 inventare";
--   "teprve kdyz ji uhli v inventari dojde mela by jit znovu vycistit truhly"): her coal up
--   to CARRY_SHARE of her inventory's slots, not into the last FREE_SHARE of her slots
--   (room for the builds) -- yet always the need's S, a starving burner first; a fetch is
--   made only for burners and fuel chests she serves by hand, so its load is that mode's;
--   from the stores nearest her in one trip (geometry.route), each chest emptied of its store share,
--   a belt's end what is spare of it (upkeep_fetch_trip), until that load is reached
--   or no store holds more -- a burner about to go dry, or a plant about to go dark, that she can fuel
--   comes in between two stores (yields_to_dry); mining (P3:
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
-- - A unit whose first piece she has put down is ended first (between_pieces): no fetch begins and the
--   fuel tasks out of her reach rest meanwhile, however many pieces it has -- the first lab gives nothing
--   before the last pole of its row --, for the pick's patience on end at most (PATIENCE_TICKS). One she
--   can do no step of now (task_book.waits: its items, a wave, a camp, a call home) keeps her from none.
local u = require("commands.init")
local step_cause = require("commands.step_cause")
local ledger = require("commands.task_pool_ledger")
local R = require("commands.reservations")
local priority = require("commands.priority")
local Stores = require("commands.supply_stores")
local Need = require("commands.upkeep_need")
local Sources = require("commands.item_sources")
local ByHand = require("commands.upkeep_by_hand")
local Fetched = require("commands.upkeep_fetched")
local Logs = require("commands.upkeep_logs")
local Trip = require("commands.upkeep_fetch_trip")
local task_book = require("commands.task_book")
local targeting = require("commands.task_pool_targeting")
local pos_key = require("commands.map_keys").pos_key

local M = {}

local WOOD = "wood"

-- what her coal may fill of her inventory's slots while she serves burners by hand, and the
-- share of her slots a fetch always leaves free (her builds' room)
M.CARRY_SHARE = 0.75
M.FREE_SHARE = 0.25
-- coal she mines by hand in one fetch at most: ~50 s, the burners' tasks wait while she
-- mines; a next fetch follows while she is still short
M.MINE_CHUNK = 25
-- the [SUPPLY_SHORT] log at most this often (its book pruned by commands/upkeep.lua)
local SUPPLY_LOG_TICKS = 18000
M.LOG_BOOKS = { supply = SUPPLY_LOG_TICKS, unit = SUPPLY_LOG_TICKS }
-- after a search found no store, the next search this many ticks later
M.SHORT_HOLD_TICKS = 600
local FAIL_BACKOFF_TICKS = 3600
local BAD_STORE_TICKS = 18000
-- a round under way that gives way to a dry burner is held this long: past the next scan
-- (upkeep.SCAN_TICKS), which holds it again while the burner still waits
local HOLD_TICKS = 180
-- the steps that put one piece down (no lay: a belt line is no unit)
local PUTS_PIECE = { place = true, replace = true, swap_belt = true }

-- storage.upkeep.fetch = {[cid] = {task_id = id or nil, off_until = tick or nil,
--   bad = {[store key] = tick until it is left out}, reported = true or nil: a search
--   found no store, mined nothing and told so (supply_stores.report), not ended yet; short_until =
--   the tick of the next search after it; unit_since: since when units under her hands keep her from
--   the trips (between_pieces)}
local function book(cid)
  storage.upkeep.fetch = storage.upkeep.fetch or {}
  storage.upkeep.fetch[cid] = storage.upkeep.fetch[cid] or {}
  local b = storage.upkeep.fetch[cid]
  b.bad = b.bad or {}
  return b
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
-- outranked by every near build step, does not hold the fetch off while near burners die, nor does one that
-- ranks below the fetch, however old: its turn comes between the builds alone.
local function delivers_first(cid, c, item, p)
  local pos = c.entity.position
  return any_open(cid, function(t)
    local s = t.steps and t.steps[1]
    local waits = priority.task_rank(t) < p
    if waits or not (t.reserved and s and s.x and s.y) or R.own_unused(t, item) <= 0 then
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

-- Whether task `t` is a unit begun: a piece of it put down, another still to put down and all of it in her
-- hands -- one that waits for its items, or whose step a wave, a camp or a call home holds, keeps her from
-- nothing.
local function unit_begun(t)
  if task_book.waits(t) or next(t.needs or {}) ~= nil then
    return false
  end
  local down, ahead = 0, 0
  for i, step in ipairs(t.steps or {}) do
    if step.type == "lay" and i >= t.cursor then
      return false
    elseif PUTS_PIECE[step.type] then
      down = down + (i < t.cursor and 1 or 0)
      ahead = ahead + (i >= t.cursor and 1 or 0)
    end
  end
  return down > 0 and ahead > 0
end

-- Why: a unit gives nothing until its last piece stands, and its first piece, bare, asks for fuel at once: a
-- trip then costs the walk away and back. What: whether companion `cid` is between two pieces of a unit
-- (unit_begun) -- for the pick's PATIENCE_TICKS on end at most: past it the trips go and the hold is logged.
local function between_pieces(cid)
  local b, begun = book(cid), nil
  for task_id, t in task_book.open_of(cid) do
    begun = begun or (unit_begun(t) and task_id) or nil
  end
  b.unit_since = begun and (b.unit_since or game.tick) or nil
  if not begun or game.tick - b.unit_since < priority.PATIENCE_TICKS then
    return begun ~= nil
  end
  local text = "[WHY] upkeep: task %d is between its pieces for over %d ticks -- the fuel trips go on"
  Logs.log_once("unit", cid, begun, SUPPLY_LOG_TICKS, text:format(begun, priority.PATIENCE_TICKS))
  return false
end

-- Her open fuel tasks out of her reach rest until the next scan while she is between two pieces of a unit;
-- one she acts on or can end from her place goes on.
local function rest_for_unit(cid)
  local c, active = (storage.companions or {})[cid], (storage.active_step or {})[cid]
  if not c or not between_pieces(cid) then
    return
  end
  any_open(cid, function(t)
    local step = t.steps and t.steps[t.cursor or 1]
    local acted = active and active.task_id and storage.tasks[active.task_id] == t
    if step and step.x and not acted and not targeting.in_reach(c.entity, step, step, c.entity.position) then
      t.wait_held_until = game.tick + HOLD_TICKS
    end
    return false
  end)
end

-- The key a fetch of `item` leaves the source of its step `s` out by: a store's place, the trees as one;
-- nil for the coal ground.
local function source_key(s, item)
  if not s then
    return nil
  end
  return Fetched.TAKES[s.type] and pos_key(s) or (s.item ~= item and s.item or nil)
end

-- A step `s` that failed with `err`, its `cause` (step_cause.lua), leaves its source out (source_key);
-- true when it did. A take that failed for want of room in her inventory says nothing of the store (held
-- off like a failed mining); one holding only its keep now, a belt's end no longer full -- its partner's
-- inserter or another task came first -- is left out SHORT_HOLD_TICKS only: its drill refills it.
local function leave_out(b, item, s, err, cause)
  local key = source_key(s, item)
  if not key or (cause and cause.room) then
    return false
  end
  -- (a fight that held the step says nothing of the store either: tried again once it ends)
  local short = step_cause.fight_held(cause) or (cause and cause.kind == "short")
  local ticks = short and M.SHORT_HOLD_TICKS or BAD_STORE_TICKS
  b.bad[key] = game.tick + ticks
  local text = "[ai-companion] upkeep: getting %s at %s failed (%s) -- that source is left out %d ticks"
  log(text:format(s.item, key, tostring(err), ticks))
  return true
end

-- What went wrong in the ended fetch task `t`: a failed take or felling leaves its source out, a failed
-- mining (its gather attempts ran out) or a take that found no room in her inventory holds fetching off.
local function judge_failures(b, item, t)
  for _, err in ipairs(t.step_errors or {}) do
    leave_out(b, item, t.steps[err.step], err.error, err.cause)
  end
  local s = t.steps and t.steps[t.cursor or 1]
  if t.status == "failed" and not leave_out(b, item, s, t.error, t.cause) then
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

-- Why: each burner is filled to the full, so while burners stand dry the coal of all the small stores in one
-- hand fills one of them, and who serves the others finds none. A boiler burns what a dozen of them do
-- and needs every store. What: whether a round for the needs `short`, one of them `pressing`, leaves the
-- small stores on its way to her partners.
local function leaves_small(short, pressing)
  for _, need in ipairs(short) do
    if need.plant then
      return false
    end
  end
  return pressing
end

-- The open fetch task `t` (nil: none) withdrawn for `why`, unless it is being acted on or under way (past its
-- first step: the trip's further stores are its load -- P4).
local function withdraw(b, t, why, acting)
  if not t then
    return
  end
  if not acting(b.task_id) and (t.cursor or 1) <= 1 then
    ledger.cancel_task(b.task_id, "upkeep: " .. why)
    storage.tasks[b.task_id] = nil
    b.task_id = nil
  end
end

-- The needs summed, the most urgent one (the least time left against its own target) and whether any of
-- them presses (upkeep_need.presses): want, t_min, target, pressing.
local function most_urgent(short, target_s)
  local want, t_min, target, worst, pressing = 0, math.huge, target_s, math.huge, false
  for _, n in ipairs(short) do
    want = want + n.want
    local nt = n.target or target_s
    pressing = pressing or Need.presses(n.t, nt)
    local rel = n.t / math.max(1, nt)
    if rel < worst then
      worst, t_min, target = rel, n.t, nt
    end
  end
  return want, t_min, target, pressing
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

-- No source for a round of `least` found: the next search held off; a shortage reported and logged unless a
-- store holding enough is only left out for a time (`closed`: upkeep_fetch_trip's): coal stands there, so
-- Python is asked for no more drills, and the log says why she waits.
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
        .. "stores within %d give %d together%s -- a drill of it stands, so no "
        .. "hand mining: more drills with supply chests are needed",
      S,
      item,
      t_min,
      Stores.RADIUS,
      least,
      closed and " (one is closed to her: " .. closed.why .. ")" or ""
    )
  )
end

-- The fetch task submitted and booked (`how`, `got`: upkeep_fetch_trip.takes, mining; S, t_min, p: M.update;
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
        "[ai-companion] upkeep: fetching %s worth %d %s (task %d, %s; short %d, %.0f s left, p %.2f)",
        steps[1].item,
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

-- The coal the other companions' open fetches are worth (their books' `got`, each once): the
-- base's shortage they are under way for is covered for companion cid.
local function on_way(cid)
  local n = 0
  for other, b in pairs(storage.upkeep.fetch or {}) do
    local t = other ~= cid and b.task_id and storage.tasks[b.task_id]
    if t and t.status == "active" then
      n = n + (b.got or 0)
    end
  end
  return n
end

-- No need is short, or none is fetched for now: its shortage over, and its open task comes first no more -- a
-- task marked over the chores (priority.chore_below) goes before the rest of the round.
local function no_need(cid, item)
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

-- One scan's getting material for companion cid.
-- short: the needs she had no free coal for ({want = coal wanted, t = seconds left,
-- target = its own target in seconds -- min(T, what its full slot / chest lasts) --, takes_wood}); free:
-- her free coal above the floor (never below 0 for what the builds still want: that is not the
-- burners' shortage); fills: the keys of the fuel chests among the needs;
-- acting(task_id): whether that task's step is being acted on;
-- log_once: the upkeep's logger; target_s: the upkeep's target stock in seconds (T,
-- for a need without its own). Returns nothing.
function M.update(cid, c, item, short, free, fills, acting, log_once, target_s)
  local b = book(cid)
  M.settle(cid, c, item)
  rest_for_unit(cid)
  local t = b.task_id and storage.tasks[b.task_id]
  yields_to_dry(cid, t)
  if #short == 0 then
    Fetched.clear(cid)
    no_need(cid, item)
    withdraw(b, t, "no longer short of " .. item, acting)
    return
  end
  -- (the most urgent need: the least time left against its own target)
  local want, t_min, target, pressing = most_urgent(short, target_s)
  -- (her coal under the floor counts too: else a small take leaves her short again at once)
  local S = math.max(1, want - free)
  local first = Need.fetch_first(short)
  local p = math.log(S, 2) + math.log(target / math.max(1, t_min), 2)
  if t then
    rank_by_needs(t, p, first, t_min)
    -- (kept while she ends the unit, it would keep the coal and the shortage from her partners)
    if between_pieces(cid) then
      withdraw(b, t, "she ends her unit first", acting)
    end
    return
  end
  if held_off(b, cid, item) or between_pieces(cid) then
    return
  end
  -- (the shortage less what the other companions' fetches bring: none walks for coal on its way)
  local coming = on_way(cid)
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
  local least = math.min(S, Sources.MIN_TAKE)
  local round = pressing and least or math.min(amount, Trip.CALM_TAKE)
  local mine_ok = not Stores.can_be_had(cid, c, item)
  local wants = { item = item, amount = amount, need = S, least = least, round = round }
  wants.leaves_small = leaves_small(short, pressing)
  local steps, how, got = Trip.takes(c, wants, fills, b.bad)
  if not steps and mine_ok then
    steps, got = ByHand.step(c, item, math.min(amount, to_mine), short, b.bad[WOOD])
    how = "mine"
  end
  if not steps then
    no_source(b, cid, item, how, S, t_min, round, log_once) -- (how: the closed store)
    return
  end
  submit_fetch(b, cid, item, steps, how, got, S, t_min, p, first)
end

-- The scan skipped cid's fetch: another task waits for coal and no need comes first (no_need); her open fuel
-- tasks wait for the unit she is at the same (rest_for_unit).
function M.not_due(cid, item)
  rest_for_unit(cid)
  no_need(cid, item)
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

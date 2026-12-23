-- A hand craft's material fetched from places (factorio-ai docs/mod_upkeep_supply.md D;
-- game rule 34 -- Zdendys: finding the material is the mod's, queued by what she holds:
-- no walk while her inventory has enough). An ensure_item step short of an item -- a
-- smelted plate, a raw item, wood, or a hand-craftable one before it is crafted
-- (factorio-ai game rule 6: a production's store, the mall row's pick points) -- takes
-- the missing amount from the nearest place holding it: a furnace's or an assembler's
-- output, a chest -- never one an inserter picks from (it feeds a line or a machine: a
-- fuel chest, a plate row's output; a coal drill's output chest excepted, less its
-- partner's keep -- upkeep_feeds.store_share)
-- nor a furnace the controller loads itself (upkeep_feed_regs "own" / "loading"). The
-- raw materials of a build come so too (task_pool_ensure_item.lua). Within
-- FETCH_REACH of her it is taken at once; farther she walks there (a bounded walk, planned off
-- the seen nests and camps: walk_nest_way -- a place no way so reaches is given up like one
-- that gave nothing and the next taken; with none left a raw material's step is refused as one
-- a fight held) and the place is judged again on arrival. A place she could not reach or take from is
-- not tried again by that step for that item for TRIED_TICKS (t.ctx.fetch_tried,
-- cleared with the other
-- fetch books when the step ends -- task_pool_ledger.clear_ensure_ctx, done or a failed
-- optional step); a place whose walks ran past their deadline STORE_MISSES times is left out
-- of every step's fetch for UNREACHABLE_TICKS (storage.fetch_unreachable; a walk stopped from
-- outside counts nothing), a place in a seen nest's or a camp's danger is no source, and
-- GIVE_UP_WALKS such walks in a row -- or fewer once every place holding the item is left out --
-- tell the step it has no path (no_path: a raw material's
-- fetch gives up). Never more than fits her inventory (a full one fetches nothing -- review: she
-- walked to every holder taking 0), never from a furnace output a stock task of the
-- upkeep is about to take from (upkeep_stock.claimed). While no place holds it, the
-- places are searched again every RESCAN_TICKS only (the step's smelt wait calls this
-- every tick).
local u = require("commands.init")
local base_map = require("commands.base_map")
local F = require("commands.upkeep_feeds")
local Regs = require("commands.upkeep_feed_regs")
local Stock = require("commands.upkeep_stock")
local inv_watch = require("commands.inventory_watch")
local Policy = require("commands.hand_craft_policy")
local stand_spot = require("commands.stand_spot")
local hold_refusal = require("commands.task_pool_hold_refusal")
local nest_way = require("commands.walk_nest_way")
local walks = require("commands.walk")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.FETCH_REACH = 8 -- tiles: within her reach (10) without a walk
M.MIN_TAKE = 10 -- a place holding less (unless the whole shortfall) is no source
M.RESCAN_TICKS = 60 -- no place held it: searched again after this
M.TRIED_TICKS = 3600 -- a place the step gave up on is tried again after this
M.GIVE_UP_WALKS = 3 -- walks in a row past their deadline: the step has no path (no_path)
M.STORE_MISSES = 2 -- a place's walks past their deadline before it is left out (UNREACHABLE_TICKS)
M.UNREACHABLE_TICKS = 18000 -- a place left out of every step's fetch this long
local SOURCE_TYPES = { "furnace", "assembling-machine", "container", "logistic-container" }
local MACHINE_TYPES = { furnace = true, ["assembling-machine"] = true }

-- The inventory a place gives from: a machine's output, a chest's chest.
local function source_inv(e)
  return e.get_inventory(
    MACHINE_TYPES[e.type] and defines.inventory.crafter_output or defines.inventory.chest
  )
end

-- How much of `item` she may take from the place `e` (it holds `n`): a chest its store
-- share (upkeep_feeds.store_share -- a coal drill's output chest less its partner's
-- keep too, Zdendys 2026-11-09: material from the drills' chests); a machine all its
-- output unless the controller loads it itself, a stock task is about to take it from
-- it, or an inserter picks from it.
local function share_of(e, item, n)
  if not MACHINE_TYPES[e.type] then
    -- (a store chest the stock upkeep is about to take from is not a source for a fetch)
    if Stock.claimed(pos_key(e.position), item) then
      return 0
    end
    return F.store_share(e, item)
  end
  if e.type == "furnace" and (Regs.own(e) or Stock.claimed(pos_key(e.position), item)) then
    return 0
  end
  return F.picked_from(e) and 0 or n
end

-- The tried-book key of a place for an item.
local function tried_key(e, item)
  return pos_key(e.position) .. "|" .. item
end

-- Whether the step gave up on that place for now: an entry is the tick it may be
-- tried again (review: a drill's chest given up on for the whole step made the raw
-- wait wait for a chest she never took from again; an older `true` entry counts as
-- expired).
local function given_up(tried, key)
  local v = tried[key]
  return type(v) == "number" and game.tick < v
end

-- The places no walk reached lately (storage.fetch_unreachable: place -> the tick it may be
-- walked to again, kept across steps -- the next step does not walk there first again), every
-- entry past its time dropped; made on first use.
local function unreachable_book()
  storage.fetch_unreachable = storage.fetch_unreachable or {}
  local book = storage.fetch_unreachable
  for place, until_tick in pairs(book) do
    if game.tick >= until_tick then
      book[place] = nil
    end
  end
  return book
end

-- Whether the place `e` may be picked for `item`: valid, not given up by this step, not in
-- the book of places no walk reached (`out`), not in a seen nest's or a camp's danger (P4: no
-- step walks her into it -- task_pool_hold_refusal.place_danger; her mining goes elsewhere).
local function open_place(e, item, tried, out)
  return e.valid
    and not given_up(tried, tried_key(e, item))
    and not out[pos_key(e.position)]
    and not hold_refusal.place_danger(e.surface.index, e.position)
end

-- Whether a place holding at least `least` of `item` stands in the book of places no walk
-- reached (`out`): the step's walks are then walled in short of GIVE_UP_WALKS (no_path).
local function holder_left_out(c, item, least, out)
  for _, e in
    pairs(c.entity.surface.find_entities_filtered {
      type = SOURCE_TYPES,
      force = c.entity.force,
    })
  do
    local inv = e.valid and out[pos_key(e.position)] and source_inv(e)
    if inv and inv.get_item_count(item) >= least then
      return true
    end
  end
  return false
end

-- The place to take `want` of `item` from: the nearest holding the whole of it, else
-- the nearest holding MIN_TAKE (or the whole shortfall, when less); `tried`: the places
-- this step gave up on. Returns the entity or nil, and the nearest place holding
-- MIN_TAKE (or the whole shortfall) with its distance.
local function pick(c, item, want, tried)
  local out = unreachable_book()
  local pos = c.entity.position
  local least = math.min(M.MIN_TAKE, want)
  local whole, whole_d, some, some_d = nil, math.huge, nil, math.huge
  for _, e in
    pairs(c.entity.surface.find_entities_filtered {
      type = SOURCE_TYPES,
      force = c.entity.force,
    })
  do
    local inv = open_place(e, item, tried, out) and source_inv(e)
    local n = inv and inv.get_item_count(item) or 0
    if n >= least then
      local d = u.distance(pos, e.position)
      if (d < whole_d and n >= want) or d < some_d then
        -- (what she may take of it -- read only for a nearer candidate: area searches)
        local s = share_of(e, item, n)
        if s >= least then
          if s >= want and d < whole_d then
            whole, whole_d = e, d
          end
          if d < some_d then
            some, some_d = e, d
          end
        end
      end
    end
  end
  return whole or some, some, some_d
end

-- Whether a place she may take `item` from holds `want` of it, or MIN_TAKE (the upkeep asks no
-- step to fetch what no place holds: that step could only fail).
function M.held_by_place(c, item, want)
  return pick(c, item, want, {}) ~= nil
end

-- How much of `item` she may take from all places, counting each place that holds at least
-- MIN_TAKE (several promises against the places add up against this, not against one place).
function M.held_in_places(c, item)
  local out, total = unreachable_book(), 0
  for _, e in
    pairs(c.entity.surface.find_entities_filtered {
      type = SOURCE_TYPES,
      force = c.entity.force,
    })
  do
    local inv = open_place(e, item, {}, out) and source_inv(e)
    local n = inv and inv.get_item_count(item) or 0
    local share = n >= M.MIN_TAKE and share_of(e, item, n) or 0
    total = total + (share >= M.MIN_TAKE and share or 0)
  end
  return total
end

-- A take from the place `place`: the step's walks in a row past their deadline forgotten, and
-- the place's own.
local function note_take(t, place)
  t.ctx.fetch_misses, t.ctx.fetch_missed, t.ctx.fetch_walled_in = nil, nil, nil
  if storage.fetch_place_misses then
    storage.fetch_place_misses[place] = nil
  end
end

-- A walk to the fetch `f` past its deadline: counted for the step (no_path, with its item) and
-- for the place -- STORE_MISSES of them and it is left out of every step's fetch for
-- UNREACHABLE_TICKS. Returns whether it was left out now.
local function note_miss(t, f)
  t.ctx.fetch_misses = (t.ctx.fetch_misses or 0) + 1
  t.ctx.fetch_missed = t.ctx.fetch_missed or {}
  t.ctx.fetch_missed[f.item] = true
  storage.fetch_place_misses = storage.fetch_place_misses or {}
  local n = (storage.fetch_place_misses[f.place] or 0) + 1
  if n < M.STORE_MISSES then
    storage.fetch_place_misses[f.place] = n
    return false
  end
  storage.fetch_place_misses[f.place] = nil
  unreachable_book()[f.place] = game.tick + M.UNREACHABLE_TICKS
  return true
end

-- Take up to `want` of `item` out of the place `e` into her inventory (what does not
-- fit goes back); judged again first (an inserter set up meanwhile). Returns the count.
local function take(c, e, item, want)
  if not (e and e.valid) then
    return 0
  end
  local inv = source_inv(e)
  local n = inv and math.min(want, share_of(e, item, inv.get_item_count(item))) or 0
  if n <= 0 then
    return 0
  end
  local removed = inv.remove { name = item, count = n }
  if removed <= 0 then
    return 0
  end
  local put = c.entity.insert { name = item, count = removed }
  if put < removed then
    inv.insert { name = item, count = removed - put }
  end
  if put > 0 then
    inv_watch.gained(c.entity)
  end
  if item == "coal" and put > 0 then -- (the early coal wait's trace: who takes what)
    log(
      string.format(
        "[ai-companion] [COALTAKE] fetch: %d coal from %s at (%.1f,%.1f) (%d left)",
        put,
        e.name,
        e.position.x,
        e.position.y,
        inv.get_item_count(item)
      )
    )
  end
  return put
end

-- No place open for `item`: searched again after RESCAN_TICKS; after a walk that missed, whether
-- a place holding it is left out (no_path: walled in short of GIVE_UP_WALKS).
local function none_open(c, t, item, want)
  t.ctx.fetch_next_scan = { item = item, tick = game.tick + M.RESCAN_TICKS }
  if (t.ctx.fetch_misses or 0) > 0 then
    t.ctx.fetch_walled_in = holder_left_out(c, item, math.min(M.MIN_TAKE, want), unreachable_book())
  end
end

-- Give up on the place `e` for `item` for TRIED_TICKS (this step), logged with why.
local function give_up(t, e, item, why)
  t.ctx.fetch_tried[tried_key(e, item)] = game.tick + M.TRIED_TICKS
  log(string.format("[ai-companion] ensure_item: %s at %s for %s: %s -- not tried again for %d ticks",
    e.name, pos_key(e.position), item, why, M.TRIED_TICKS))
end

-- The place to take `item` from (pick's; `far_deficit`, the whole shortfall when far places may
-- be left for a craft, and a far one: "far", hand_craft_policy.is_far),
-- its distance and the waypoints of her walk there: a place beyond FETCH_REACH that no way
-- reaches clear of the seen nests and camps (walk_nest_way) given up by the step and the next
-- picked; with none left, nil and the last such refusal.
local function reachable(c, t, item, want, far_deficit)
  local refused
  while true do
    local e, some, some_d = pick(c, item, want, t.ctx.fetch_tried)
    if not e then
      return nil, nil, nil, refused
    end
    local d = u.distance(c.entity.position, e.position)
    if far_deficit and Policy.is_far(far_deficit, d) then
      -- (a nearer place holding part of it: from there rather than a craft of it all)
      if not (some and not Policy.is_far(far_deficit, some_d)) then
        return "far"
      end
      e, d = some, some_d
    end
    if d <= M.FETCH_REACH then
      return e, d, {}
    end
    local ways, why = nest_way.plan(c.entity, e.position)
    if ways then
      return e, d, ways
    end
    refused = why
    give_up(t, e, item, why)
  end
end

-- The step's shortfall of `item` (`want`): taken from a place within reach ("taken",
-- with the count), or a walk to a farther one set up in t.ctx.fetch ("fetch"), or nil
-- (no place holds it), or "barred" with the refusal (every place holding it lies beyond a seen
-- structure's keep-off: a step a fight held). far_ok: a shortfall small enough whose nearest
-- place lies far (hand_craft_policy.is_far) is not walked to -- "far" (she crafts it on the spot).
function M.start(c, t, item, want, far_ok)
  t.ctx.fetch_tried = t.ctx.fetch_tried or {}
  -- (per item: a step's ingredients are fetched one after another)
  local next_scan = t.ctx.fetch_next_scan
  if type(next_scan) == "table" and next_scan.item == item and game.tick < next_scan.tick then
    return nil
  end
  local deficit = want -- (the far rule judges the whole shortfall, not what fits)
  want = math.min(want, c.entity.get_main_inventory().get_insertable_count(item))
  if want <= 0 then
    t.ctx.fetch_noroom_logged = t.ctx.fetch_noroom_logged or {}
    if not t.ctx.fetch_noroom_logged[item] then
      t.ctx.fetch_noroom_logged[item] = true
      log("[ai-companion] ensure_item: no room in her inventory for " .. item .. " -- nothing fetched")
    end
    t.ctx.fetch_next_scan = { item = item, tick = game.tick + M.RESCAN_TICKS }
    return nil
  end
  local e, d, ways, refused = reachable(c, t, item, want, far_ok and deficit)
  if e == "far" then
    return "far"
  end
  if not e then
    none_open(c, t, item, want)
    if refused then
      return "barred", refused
    end
    return nil
  end
  t.ctx.fetch_next_scan = nil
  if d <= M.FETCH_REACH then
    local got = take(c, e, item, want)
    if got <= 0 then
      give_up(t, e, item, "nothing could be taken")
      return nil
    end
    note_take(t, pos_key(e.position))
    return "taken", got
  end
  t.ctx.fetch = {
    x = e.position.x,
    y = e.position.y,
    key = tried_key(e, item),
    place = pos_key(e.position),
    item = item,
    want = want,
    ways = ways, -- (her walk's waypoints round the seen nests and camps: begin_walk)
  }
  return "fetch"
end

-- What of `item` (up to `want`) she takes from the nearest place within her reach
-- that may give it (no walk): the count taken -- 0 when none is in reach (/fac_item_craft:
-- after automation a craft is made only of what the places at hand cannot give).
function M.take_near(c, item, want)
  want = math.min(want, c.entity.get_main_inventory().get_insertable_count(item))
  if want <= 0 then
    return 0
  end
  local pos = c.entity.position
  local near = c.entity.surface.find_entities_filtered {
    type = SOURCE_TYPES,
    position = pos,
    radius = M.FETCH_REACH,
    force = c.entity.force,
  }
  table.sort(near, function(a, b)
    return u.distance(pos, a.position) < u.distance(pos, b.position)
  end)
  local got = 0
  for _, e in ipairs(near) do
    if got >= want then
      break
    end
    local inv = e.valid and source_inv(e)
    if inv and inv.get_item_count(item) > 0 then
      got = got + take(c, e, item, want - got)
    end
  end
  return got
end

-- Start the walk to the place in t.ctx.fetch (the step's state "ensuring", kind
-- "fetch_walk", a bounded approach deadline) by the waypoints M.start planned round the seen
-- nests and camps (walk_nest_way).
function M.begin_walk(c, cid, active, t)
  local f = t.ctx.fetch
  local spot, from, ways = { x = f.x, y = f.y }, c.entity.position, f.ways or {}
  -- (her walk: dropped with the step if the task ends meanwhile -- task_pool.lua)
  walks.set(cid, nest_way.routed(ways, stand_spot.walk(spot, M.FETCH_REACH)), "pool fetch")
  active.state = "ensuring"
  active.ensuring_kind = "fetch_walk"
  active.fetch_deadline = u.approach_deadline(from, spot, nest_way.length(from, ways, spot))
end

-- The take on arrival: from the place nearest the fetch's spot (never the first match).
-- @return number how many were taken
local function take_at(c, f)
  local place = base_map.nearest(c.entity.surface, f, 0.6, SOURCE_TYPES, c.entity.force)
  return take(c, place, f.item, f.want)
end

-- Why a fetch walk ended with nothing taken, for the log: past its deadline (left out now
-- or not), nothing to take there, her walk ended at once with no spot to stop on near it
-- (`no_stand`), or it ended short of it (stopped or cancelled) -- the last two count no miss.
local function miss_text(near, timed_out, left_out, no_stand)
  if near then
    return "nothing to take there -- this step tries it again after " .. M.TRIED_TICKS .. " ticks"
  end
  local text = " -- this step tries it again after " .. M.TRIED_TICKS .. " ticks"
  if no_stand then
    return "her walk ended at once: " .. no_stand .. text
  end
  if not timed_out then
    return "her walk ended short of it, no miss counted" .. text
  end
  text = "not reached by its walk's deadline" .. text
  if left_out then
    text = text
      .. "; "
      .. M.STORE_MISSES
      .. " walks to it missed: left out of every fetch for "
      .. M.UNREACHABLE_TICKS
      .. " ticks"
  end
  return text
end

-- A fetch walk's take: the misses forgotten (note_take) and a raw material's wait for its
-- drills started anew (task_pool_ensure_item).
local function took(t, f)
  note_take(t, f.place)
  if t.ctx.raw_wait_deadline then
    t.ctx.raw_wait_deadline[f.item] = nil
  end
end

-- Whether she stands near enough the fetch `f` to take from it: within FETCH_REACH and on a spot
-- she may stop on (no belt, no rail -- stand_spot).
local function near_fetch(c, f)
  return f ~= nil and u.distance(c.entity.position, f) <= M.FETCH_REACH and stand_spot.may_stop(c.entity)
end

-- The walk's tick: true while she is still on her way; else the take is done (or the walk
-- ended with nothing taken -- that place not tried again by the step for TRIED_TICKS; only a
-- walk past its deadline counted as a miss, note_miss -- never a stop or cancel; logged) and
-- the step goes back to "acting", which judges her stock afresh; a take starts a raw
-- material's wait for its drills anew (t.ctx.raw_wait_deadline, task_pool_ensure_item.lua).
function M.poll(c, cid, active, t)
  local f = t.ctx.fetch
  local near = near_fetch(c, f)
  local no_stand = not walks.get(cid) and stand_spot.no_stand_of(cid)
  local timed_out = active.fetch_deadline and game.tick >= active.fetch_deadline + u.clearing_grace(cid)
  if walks.get(cid) and not near and not timed_out then
    return true
  end
  if walks.get(cid) then
    walks.stop(cid, c.entity)
  end
  active.state = "acting"
  t.ctx.fetch = nil
  if not f then
    return false
  end
  -- (a fetch a save of an older mod began has no place key: its position's)
  f.place = f.place or pos_key(f)
  local got = near and take_at(c, f) or 0
  if got > 0 then
    took(t, f)
    return false
  end
  t.ctx.fetch_tried = t.ctx.fetch_tried or {}
  t.ctx.fetch_tried[f.key] = game.tick + M.TRIED_TICKS
  local left_out = timed_out and not near and note_miss(t, f)
  log(
    "[ai-companion] ensure_item: "
      .. f.item
      .. " not fetched from "
      .. f.key
      .. " ("
      .. miss_text(near, timed_out, left_out, no_stand)
      .. ")"
  )
  return false
end

-- Why the step has no path to a store, or nil: its last GIVE_UP_WALKS fetch walks in a row
-- ran past their deadline, or fewer once every place holding the item is left out (fewer
-- places than that -- walled in, or they lie beyond what she can walk round): its raw
-- material's fetch gives up at once instead of trying the next store until its task's
-- deadline (task_pool_ensure_item.raw_from_stores); the reason names every item whose walk
-- missed. A take clears the count.
function M.no_path(t)
  local misses = t.ctx.fetch_misses or 0
  if misses < M.GIVE_UP_WALKS and not (misses > 0 and t.ctx.fetch_walled_in) then
    return nil
  end
  local items = {}
  for item in pairs(t.ctx.fetch_missed or {}) do
    items[#items + 1] = item
  end
  table.sort(items)
  return "no path to a store of "
    .. table.concat(items, ", ")
    .. ": "
    .. misses
    .. " walk(s) in a row missed their deadline (a place "
    .. M.STORE_MISSES
    .. " walks missed is left out of every fetch for "
    .. M.UNREACHABLE_TICKS
    .. " ticks)"
end

return M

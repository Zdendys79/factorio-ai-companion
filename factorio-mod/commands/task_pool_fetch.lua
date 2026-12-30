-- A hand craft's material fetched from places (factorio-ai docs/mod_upkeep_supply.md D;
-- game rule 34 -- Zdendys: finding the material is the mod's, queued by what she holds:
-- no walk while her inventory has enough). An ensure_item step short of an item -- a
-- smelted plate, a raw item, wood, or a hand-craftable one before it is crafted
-- (factorio-ai game rule 6: a production's store, the mall's store chests) -- takes
-- the missing amount from the nearest place holding it: a furnace's or an assembler's
-- output, a chest -- never one an inserter picks from (it feeds a line or a machine: a
-- fuel chest; a coal drill's output chest excepted, less its partner's keep --
-- upkeep_feeds.store_share --, and a line's furnace nearer than any store: item_sources.pick), or a
-- full belt's end our drills or machines of it bring it to (supply_stores.belt_ends).
-- The raw materials of a build come so too (task_pool_ensure_item.lua). Within
-- FETCH_REACH of her it is taken at once; farther she walks there (a bounded walk, planned off
-- the seen nests: walk_nest_way -- a place no way so reaches is given up like one
-- that gave nothing and the next taken; with none left a raw material's step is refused as one
-- a fight held; a place whose way leads into a wave or a group's sight is passed over for the
-- next one, and with none left it holds the step, unless the step does without it -- its walk told
-- `barred`: task_pool_ensure_item --; past the bound of that hold the place is given up, not the
-- step: refuse, refusal) and the place is judged
-- again on arrival. A place she could not reach or take from is not tried again by that step for
-- that item for TRIED_TICKS, a belt's end no longer full for REFILL_TICKS (t.ctx.fetch_tried,
-- cleared with the other fetch books when the step ends: task_pool_ledger.clear_ensure_ctx, done or a failed
-- optional step); a place whose walks ran past their deadline or found no route
-- (walk_path.no_route, the place at fault) is counted in the one book of places
-- no walk reached (item_sources.note_miss: closed to every part of hers after its misses; a walk
-- stopped from outside counts nothing), a closed place is no source (item_sources.open_place), and
-- GIVE_UP_WALKS such walks in a row -- or fewer once every place holding the item is left out --
-- tell the step it has no path (no_path: a raw material's
-- fetch gives up). Never more than fits her inventory (a full one fetches nothing -- review: she
-- walked to every holder taking 0), never from a furnace output a stock task of the
-- upkeep is about to take from (item_sources.share_there). While no place holds it, the
-- places are searched again every RESCAN_TICKS only (the step's smelt wait calls this
-- every tick). A take for a build fills her stock of the parts she lays or crafts with too (stock_along).
local u = require("commands.init")
local base_map = require("commands.base_map")
local Sources = require("commands.item_sources")
local Stores = require("commands.supply_stores")
local machine_empty = require("commands.machine_empty")
local Policy = require("commands.hand_craft_policy")
local stand_spot = require("commands.stand_spot")
local nest_way = require("commands.walk_nest_way")
local wave_guard = require("commands.wave_guard")
local walks = require("commands.walk")
local walk_path = require("commands.walk_path")
local step_cause = require("commands.step_cause")
local StockAlong = require("commands.stock_along")
local Gathered = require("commands.task_pool_ensure_gathered")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.FETCH_REACH = 8 -- tiles: within her reach (10) without a walk
M.RESCAN_TICKS = 60 -- no place held it: searched again after this
M.TRIED_TICKS = 3600 -- a place the step gave up on is tried again after this
M.REFILL_TICKS = 600 -- a belt's end that gave nothing: its drills fill it up again meanwhile
M.GIVE_UP_WALKS = 3 -- walks in a row that missed (note_miss): the step has no path (no_path)

-- Every place that may give `item`: the machines and chests of her force that hold any, and the ends of the
-- belts our drills and machines of it fill.
local function places_of(c, item)
  local places = Sources.holders(c, item)
  for _, last in ipairs(Stores.belt_ends(c, item)) do
    places[#places + 1] = last
  end
  return places
end

-- The tried-book key of a place for an item.
local function tried_key(e, item)
  return pos_key(e.position) .. "|" .. item
end

-- Whether the step gave up on that place for now: an entry is the tick it may be
-- tried again (review: a drill's chest given up on for the whole step made the raw
-- wait wait for a chest she never took from again).
local function given_up(tried, key)
  return tried[key] ~= nil and game.tick < tried[key]
end

-- Whether a place that gives at least `least` of `item` stands in the book of places no walk
-- reached: the step's walks are then walled in short of GIVE_UP_WALKS (no_path).
local function holder_left_out(c, item, least)
  for _, e in pairs(places_of(c, item)) do
    if e.valid and Sources.left_out(e) and Sources.share_there(e, item) >= least then
      return true
    end
  end
  return false
end

-- The places of `item` read once for one choice among them: pick(want, tried, barred) -> the place to
-- take `want` from and the nearest giving at least the least worth a walk (item_sources.pick: each
-- {entity, count, distance} or nil); `tried`: the places this step gave up on, no candidates; nor those
-- `barred` names by their key (nil: none). However many are barred, the base is searched once and each
-- place's contents are read once.
local function picker(c, item)
  local places, held = places_of(c, item), {}
  return function(want, tried, barred)
    return Sources.pick(places, item, want, c.entity.position, function(e)
      local place = tried_key(e, item)
      if given_up(tried, place) or (barred and barred[place]) then
        return 0
      end
      held[place] = held[place] or Sources.held(e, item)
      return held[place]
    end)
  end
end

-- The place she takes `want` of `item` from, {entity, count = what it gives, distance} (item_sources.pick),
-- or nil: none gives that much nor MIN_TAKE; `tried`: the places a step gave up on (its ctx.fetch_tried),
-- nil: none.
function M.place_of(c, item, want, tried)
  return (picker(c, item)(want, tried or {}))
end

-- Whether there is such a place (the upkeep asks no step to fetch what no place holds: that step could
-- only fail).
function M.held_by_place(c, item, want, tried)
  return M.place_of(c, item, want, tried) ~= nil
end

-- How much of `item` she may take from all places, counting each open place that gives at least
-- the least worth a walk (several promises against the places add up against this, not against
-- one place).
function M.held_in_places(c, item)
  local total = Sources.worth_there(c, item)
  for _, last in ipairs(Stores.belt_ends(c, item)) do
    total = total + Sources.worth(last, item)
  end
  return total
end

-- How much of `item` all those places hold, whether she may take it or not: never less than held_in_places,
-- and no place is judged for it -- what this many does not cover, the places do not give.
function M.held_at_most(c, item)
  local total = Sources.count_held(c, item)
  for _, last in ipairs(Stores.belt_ends(c, item)) do
    total = total + Sources.held(last, item)
  end
  return total
end

-- `got` of `item` taken from the place `place`: the step's missed walks in a row forgotten, and the
-- place's own; what she took is the step's task's (task_pool_ensure_gathered: no other task's, nor the
-- put-away's, while she walks for the next ingredient).
local function note_take(t, place, item, got)
  t.ctx.fetch_misses, t.ctx.fetch_missed, t.ctx.fetch_walled_in = nil, nil, nil
  t.ctx.fetch_refused = nil
  Sources.note_take(place)
  Gathered.add(t, item, got)
end

-- A walk to the fetch `f` past its deadline or with no route: counted for the step (no_path, with
-- its item) and, `at_fault` (missed_why), for the place (item_sources.note_miss). Returns whether the
-- place was closed now.
local function note_miss(t, f, at_fault)
  t.ctx.fetch_misses = (t.ctx.fetch_misses or 0) + 1
  t.ctx.fetch_missed = t.ctx.fetch_missed or {}
  t.ctx.fetch_missed[f.item] = true
  return at_fault and Sources.note_miss(f.place)
end

-- Take up to `want` of `item` out of the place `e` into her inventory (machine_empty.move, a belt's
-- end: from_belt); judged again first (an inserter set up meanwhile). Returns the count.
-- `t`: the task whose step takes it (nil: none): with a build's lift off a belt comes her stock's
-- (stock_along.off_belt), not counted.
local function take(c, t, e, item, want)
  if not (e and e.valid) then
    return 0
  end
  local n = math.min(want, Sources.share_there(e, item))
  if n <= 0 then
    return 0
  end
  if e.type == "transport-belt" then
    local along = t and StockAlong.off_belt(c, t, e, item, n) or 0
    return math.min(n, machine_empty.from_belt(c, e, item, n + along))
  end
  local inv = Sources.source_inv(e)
  return (machine_empty.move(c, inv, e, item, n))
end

-- No place open for `item`: searched again after RESCAN_TICKS, with whether one gives it again by
-- itself: a place holding it left out, or a belt's end filling up (waits_left_out). After a walk that
-- missed, the first tells no_path too: walled in short of GIVE_UP_WALKS.
local function none_open(c, t, item, want)
  local left_out = holder_left_out(c, item, math.min(Sources.MIN_TAKE, want))
  t.ctx.fetch_next_scan = {
    item = item,
    tick = game.tick + M.RESCAN_TICKS,
    left_out = left_out or Stores.belt_refills(c, item),
  }
  if (t.ctx.fetch_misses or 0) > 0 then
    t.ctx.fetch_walled_in = left_out
  end
end

-- Whether the step's last search found no place open for `item`, but one that gives it again by
-- itself -- left out for a time, or a belt's end filling up: the item is not short.
function M.waits_left_out(t, item)
  local scan = t.ctx.fetch_next_scan
  return scan ~= nil and scan.item == item and scan.left_out == true
end

-- Give up on the place `e` for `item` for `ticks` (this step), logged with why.
local function give_up(t, e, item, why, ticks)
  t.ctx.fetch_tried[tried_key(e, item)] = game.tick + ticks
  log(string.format("[ai-companion] ensure_item: %s at %s for %s: %s -- not tried again for %d ticks",
    e.name, pos_key(e.position), item, why, ticks))
end

-- How long the step leaves a place that gave nothing: a belt's end (`is_belt`) she stood `near` only
-- until it has filled up again.
local function left_ticks(near, is_belt)
  return near and is_belt and M.REFILL_TICKS or M.TRIED_TICKS
end

-- The waypoints of her walk to the place `e` clear of the seen nests (walk_nest_way), or nil with the
-- refusal and its cause (step_cause.lua): the step gives that place up.
local function way_to(c, t, e, item)
  local ways, why, cause = nest_way.plan(c.entity, e.position)
  if not ways then
    give_up(t, e, item, why, M.TRIED_TICKS)
  end
  return ways, why, cause
end

-- Of the places `passed` over for a wave or a group on the way, nearest first, the first her walk
-- reaches clear of the nests (reachable's answer; `refused`: the last refusal so far, {why, cause}).
local function nearest_barred(c, t, item, passed, refused)
  for _, place in ipairs(passed) do
    local ways, why, cause = way_to(c, t, place.entity, item)
    if ways then
      return place.entity, place.distance, ways, nil, true
    end
    refused = { why = why, cause = cause }
  end
  return nil, nil, nil, refused
end

-- The place to take `item` from (picker's; `far_deficit`, the whole shortfall when far places may
-- be left for a craft, and a far one: "far", hand_craft_policy.is_far),
-- its distance and the waypoints of her walk there: a place beyond FETCH_REACH that no way
-- reaches clear of the seen nests (walk_nest_way) given up by the step and the next picked; one whose
-- way a wave or a group bars now (wave_guard.bars_walk) passed over, the nearest of them taken when
-- none is free (a fifth value then, true): the walk to it is held (task_pool_walk_guard); with none left,
-- nil and the last refusal.
local function reachable(c, t, item, want, far_deficit)
  local pick, refused = picker(c, item), nil
  local barred, passed = {}, {}
  while true do
    local place, some = pick(want, t.ctx.fetch_tried, barred)
    if not place then
      return nearest_barred(c, t, item, passed, refused)
    end
    if far_deficit and Policy.is_far(far_deficit, place.distance) then
      -- (a nearer place holding part of it: from there rather than a craft of it all)
      if not (some and not Policy.is_far(far_deficit, some.distance)) then
        return "far"
      end
      place = some
    end
    local e, d = place.entity, place.distance
    if d <= M.FETCH_REACH then
      return e, d, {}
    end
    if wave_guard.bars_walk(t.cid, c.entity, e.position) then
      passed[#passed + 1] = place
      barred[tried_key(e, item)] = true
    else
      local ways, why, cause = way_to(c, t, e, item)
      if ways then
        return e, d, ways
      end
      refused = { why = why, cause = cause }
    end
  end
end

-- The step's shortfall of `item` (`want`): taken from a place within reach ("taken",
-- with the count), or a walk to a farther one set up in t.ctx.fetch ("fetch"), or nil
-- (no place holds it), or "barred" with the refusal and its cause (every place holding it lies beyond a seen
-- structure's keep-off: a step a fight held). far_ok: a shortfall small enough whose nearest
-- place lies far (hand_craft_policy.is_far) is not walked to -- "far" (she crafts it on the spot).
function M.start(c, t, item, want, far_ok)
  t.ctx.fetch_tried = t.ctx.fetch_tried or {}
  -- (per item: a step's ingredients are fetched one after another)
  local next_scan = t.ctx.fetch_next_scan
  if next_scan and next_scan.item == item and game.tick < next_scan.tick then
    return nil
  end
  local deficit = want -- (the far rule judges the whole shortfall, not what fits)
  want = math.min(want, c.entity.get_main_inventory().get_insertable_count(item))
  local e, d, ways, refused, barred = reachable(c, t, item, want, far_ok and deficit)
  if e == "far" then
    return "far"
  end
  if not e then
    none_open(c, t, item, want)
    if refused then
      return "barred", refused.why, refused.cause
    end
    return nil
  end
  t.ctx.fetch_next_scan = nil
  if d <= M.FETCH_REACH then
    local got = take(c, t, e, item, want)
    if got <= 0 then
      give_up(t, e, item, "nothing could be taken", left_ticks(true, e.type == "transport-belt"))
      return nil
    end
    note_take(t, pos_key(e.position), item, got)
    StockAlong.top_up(c, t, M.FETCH_REACH)
    return "taken", got
  end
  t.ctx.fetch = {
    x = e.position.x,
    y = e.position.y,
    key = tried_key(e, item),
    place = pos_key(e.position),
    belt = e.type == "transport-belt" or nil,
    item = item,
    want = want,
    ways = ways, -- (her walk's waypoints round the seen nests: begin_walk)
    barred = barred, -- (a wave or a group holds the walk now)
  }
  return "fetch"
end

-- Why: a step refused with its fetch's walk would lose all it can still get elsewhere, though the refusal is
-- one store's. What: the walk of the step's fetch refused by a fight past its hold's bound (`why`, `cause`:
-- step_cause.lua): that place is given up like one that gave nothing, the step goes on without it.
function M.refuse(t, why, cause)
  local f = t.ctx.fetch
  t.ctx.fetch = nil
  t.ctx.fetch_tried[f.key] = game.tick + M.TRIED_TICKS
  t.ctx.fetch_refused = { item = f.item, why = why, cause = cause }
  log(string.format("[ai-companion] ensure_item: %s not fetched from %s: %s -- not tried again for %d ticks",
    f.item, f.place, why, M.TRIED_TICKS))
end

-- The last refusal of a fetch of `item` since the step took anything (refuse), and its cause, or nil: where
-- nothing else gives the item, that is why the step fails.
function M.refusal(t, item)
  local refused = t.ctx.fetch_refused
  if refused and refused.item == item then
    return refused.why, refused.cause
  end
  return nil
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
    type = Sources.SOURCE_TYPES,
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
    local inv = e.valid and Sources.source_inv(e)
    if inv and inv.get_item_count(item) > 0 then
      got = got + take(c, nil, e, item, want - got)
    end
  end
  return got
end

-- Start the walk to the place in t.ctx.fetch (the step's state "ensuring", kind
-- "fetch_walk", a bounded approach deadline) by the waypoints M.start planned round the seen
-- nests (walk_nest_way).
function M.begin_walk(c, cid, active, t)
  local f = t.ctx.fetch
  local spot, from, ways = { x = f.x, y = f.y }, c.entity.position, f.ways or {}
  -- (her walk: dropped with the step if the task ends meanwhile -- task_pool.lua)
  walks.set(cid, nest_way.routed(ways, stand_spot.walk(spot, M.FETCH_REACH)), "pool fetch")
  active.state = "ensuring"
  active.ensuring_kind = "fetch_walk"
  active.fetch_deadline = u.approach_deadline(from, spot, walks.way_length(from, ways, spot))
end

-- The take on arrival: from the place nearest the fetch's spot (never the first match).
-- @return number how many were taken
local function take_at(c, t, f)
  local place = base_map.nearest(c.entity.surface, f, 0.6, Sources.PLACE_TYPES, c.entity.force)
  return take(c, t, place, f.item, f.want)
end

-- Why a fetch walk ended with nothing taken, for the log: missed (`missed`: past its deadline or
-- no route; left out now or not), nothing to take there, her walk ended at once with no spot to
-- stop on near it (`no_stand`), or it ended short of it (stopped or cancelled) -- the last two
-- count no miss. `ticks`: how long the step leaves the place.
local function miss_text(near, missed, left_out, no_stand, ticks)
  local text = " -- this step tries it again after " .. ticks .. " ticks"
  if near then
    return "nothing to take there" .. text
  end
  if no_stand then
    return "her walk ended at once: " .. no_stand .. text
  end
  if not missed then
    return "her walk ended short of it, no miss counted" .. text
  end
  text = missed .. text
  if left_out then
    text = text
      .. "; "
      .. Sources.STORE_MISSES
      .. " walks to it missed: closed to her for "
      .. Sources.UNREACHABLE_TICKS
      .. " ticks"
  end
  return text
end

-- A fetch walk's take of `got`: booked (note_take) and a raw material's wait for its
-- drills started anew (task_pool_ensure_item).
local function took(t, f, got)
  note_take(t, f.place, f.item, got)
  if t.ctx.raw_wait_deadline then
    t.ctx.raw_wait_deadline[f.item] = nil
  end
end

-- Whether she stands near enough the fetch `f` to take from it: within FETCH_REACH and on a spot
-- she may stop on (no belt, no rail -- stand_spot).
local function near_fetch(c, f)
  return f ~= nil and u.distance(c.entity.position, f) <= M.FETCH_REACH and stand_spot.may_stop(c.entity)
end

-- Why her fetch walk is given up (a miss: note_miss): no route leads to the place, or its deadline
-- passed; nil while it may go on. Second, whether the place is at fault: not for a waypoint of her
-- way round, nor where she is shut in herself.
local function missed_why(cid, active)
  local no_route, fault = walk_path.no_route(walks.get(cid))
  if no_route then
    return no_route, fault == step_cause.PLACE
  end
  local late = active.fetch_deadline and game.tick >= active.fetch_deadline + u.walk_grace(cid)
  return late and "not reached by its walk's deadline" or nil, true
end

-- The walk's tick: true while she is still on her way; else the take is done (or the walk
-- ended with nothing taken -- that place not tried again by the step for a time; only a
-- walk past its deadline or with no route counted as a miss, note_miss -- never a stop or cancel;
-- logged) and
-- the step goes back to "acting", which judges her stock afresh; a take starts a raw
-- material's wait for its drills anew (t.ctx.raw_wait_deadline, task_pool_ensure_item.lua).
function M.poll(c, cid, active, t)
  local f = t.ctx.fetch
  local near = near_fetch(c, f)
  local no_stand = not walks.get(cid) and stand_spot.no_stand_of(cid)
  local missed, at_fault = missed_why(cid, active)
  if walks.get(cid) and not near and not missed then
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
  local got = near and take_at(c, t, f) or 0
  if got > 0 then
    took(t, f, got)
    StockAlong.top_up(c, t, M.FETCH_REACH)
    return false
  end
  t.ctx.fetch_tried = t.ctx.fetch_tried or {}
  local ticks = left_ticks(near, f.belt)
  t.ctx.fetch_tried[f.key] = game.tick + ticks
  local left_out = missed and not near and note_miss(t, f, at_fault)
  log(
    "[ai-companion] ensure_item: "
      .. f.item
      .. " not fetched from "
      .. f.key
      .. " ("
      .. miss_text(near, missed, left_out, no_stand, ticks)
      .. ")"
  )
  return false
end

-- Why the step has no path to a store, or nil: its last GIVE_UP_WALKS fetch walks in a row
-- missed (note_miss), or fewer once every place holding the item is left out (fewer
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
    .. " walk(s) in a row did not reach it (a place "
    .. Sources.STORE_MISSES
    .. " walks missed is closed to her for "
    .. Sources.UNREACHABLE_TICKS
    .. " ticks)"
end

return M

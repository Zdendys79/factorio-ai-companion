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
-- FETCH_REACH of her it is taken at once; farther she walks there (a bounded walk) and
-- the place is judged again on arrival. A place she could not reach or take from is
-- not tried again by that step for that item for TRIED_TICKS (t.ctx.fetch_tried,
-- cleared with the other
-- fetch books when the step ends -- task_pool_ledger.clear_ensure_ctx, done or a failed
-- optional step). Never more than fits her inventory (a full one fetches nothing -- review: she
-- walked to every holder taking 0), never from a furnace output a stock task of the
-- upkeep is about to take from (upkeep_stock.claimed). While no place holds it, the
-- places are searched again every RESCAN_TICKS only (the step's smelt wait calls this
-- every tick).
local u = require("commands.init")
local F = require("commands.upkeep_feeds")
local Regs = require("commands.upkeep_feed_regs")
local Stock = require("commands.upkeep_stock")
local inv_watch = require("commands.inventory_watch")
local Policy = require("commands.hand_craft_policy")

local M = {}

M.FETCH_REACH = 8 -- tiles: within her reach (10) without a walk
M.MIN_TAKE = 10 -- a place holding less (unless the whole shortfall) is no source
M.RESCAN_TICKS = 60 -- no place held it: searched again after this
M.TRIED_TICKS = 3600 -- a place the step gave up on is tried again after this
local SOURCE_TYPES = { "furnace", "assembling-machine", "container", "logistic-container" }
local MACHINE_TYPES = { furnace = true, ["assembling-machine"] = true }

local function pos_key(e)
  return string.format("%.1f,%.1f", e.position.x, e.position.y)
end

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
    if Stock.claimed(pos_key(e), item) then
      return 0
    end
    return F.store_share(e, item)
  end
  if e.type == "furnace" and (Regs.own(e) or Stock.claimed(pos_key(e), item)) then
    return 0
  end
  return F.picked_from(e) and 0 or n
end

-- The tried-book key of a place for an item.
local function tried_key(e, item)
  return pos_key(e) .. "|" .. item
end

-- Whether the step gave up on that place for now: an entry is the tick it may be
-- tried again (review: a drill's chest given up on for the whole step made the raw
-- wait wait for a chest she never took from again; an older `true` entry counts as
-- expired).
local function given_up(tried, key)
  local v = tried[key]
  return type(v) == "number" and game.tick < v
end

-- The place to take `want` of `item` from: the nearest holding the whole of it, else
-- the nearest holding MIN_TAKE (or the whole shortfall, when less); `tried`: the places
-- this step gave up on. Returns the entity or nil, and the nearest place holding
-- MIN_TAKE (or the whole shortfall) with its distance.
local function pick(c, item, want, tried)
  local pos = c.entity.position
  local least = math.min(M.MIN_TAKE, want)
  local whole, whole_d, some, some_d = nil, math.huge, nil, math.huge
  for _, e in
    pairs(c.entity.surface.find_entities_filtered {
      type = SOURCE_TYPES,
      force = c.entity.force,
    })
  do
    local inv = e.valid and not given_up(tried, tried_key(e, item)) and source_inv(e)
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

-- The step's shortfall of `item` (`want`): taken from a place within reach ("taken",
-- with the count), or a walk to a farther one set up in t.ctx.fetch ("fetch"), or nil
-- (no place holds it). far_ok: a shortfall small enough whose nearest place lies far
-- (hand_craft_policy.is_far) is not walked to -- "far" (she crafts it on the spot).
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
  local e, some, some_d = pick(c, item, want, t.ctx.fetch_tried)
  if not e then
    t.ctx.fetch_next_scan = { item = item, tick = game.tick + M.RESCAN_TICKS }
    return nil
  end
  t.ctx.fetch_next_scan = nil
  local d = u.distance(c.entity.position, e.position)
  if far_ok and Policy.is_far(deficit, d) then
    -- (a nearer place holding part of it: from there rather than a craft of it all)
    if not (some and not Policy.is_far(deficit, some_d)) then
      return "far"
    end
    e, d = some, some_d
  end
  if d <= M.FETCH_REACH then
    local got = take(c, e, item, want)
    if got <= 0 then
      t.ctx.fetch_tried[tried_key(e, item)] = game.tick + M.TRIED_TICKS
      log(
        "[ai-companion] ensure_item: nothing of "
          .. item
          .. " could be taken from the "
          .. e.name
          .. " at "
          .. pos_key(e)
          .. " -- not tried again for "
          .. M.TRIED_TICKS
          .. " ticks"
      )
      return nil
    end
    return "taken", got
  end
  t.ctx.fetch = { x = e.position.x, y = e.position.y, key = tried_key(e, item), item = item, want = want }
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
-- "fetch_walk", a bounded approach deadline).
function M.begin_walk(c, cid, active, t)
  local f = t.ctx.fetch
  -- (her walk: dropped with the step if the task ends meanwhile -- task_pool.lua)
  storage.walking_queues[cid] = { target = { x = f.x, y = f.y } }
  active.state = "ensuring"
  active.ensuring_kind = "fetch_walk"
  active.fetch_deadline = u.approach_deadline(c.entity.position, { x = f.x, y = f.y })
end

-- The take on arrival: from the place nearest the fetch's spot (never the first match).
-- @return number how many were taken
local function take_at(c, f)
  local found = c.entity.surface.find_entities_filtered {
    type = SOURCE_TYPES,
    position = f,
    radius = 0.6,
    force = c.entity.force,
  }
  local best, bd = nil, math.huge
  for _, e in pairs(found) do
    local d = u.distance(e.position, f)
    if d < bd then
      best, bd = e, d
    end
  end
  return take(c, best, f.item, f.want)
end

-- The walk's tick: true while she is still on her way; else the take is done (or the
-- walk given up -- that place not tried again for TRIED_TICKS, logged) and the step
-- goes back to "acting", which judges her stock afresh; a take starts a raw material's
-- wait for its drills anew (t.ctx.raw_wait_deadline, task_pool_ensure_item.lua).
function M.poll(c, cid, active, t)
  local f = t.ctx.fetch
  local near = f and u.distance(c.entity.position, f) <= M.FETCH_REACH
  local timed_out = active.fetch_deadline and game.tick >= active.fetch_deadline + u.clearing_grace(cid)
  if storage.walking_queues[cid] and not near and not timed_out then
    return true
  end
  if storage.walking_queues[cid] then
    storage.walking_queues[cid] = nil
    c.entity.walking_state = { walking = false }
  end
  active.state = "acting"
  t.ctx.fetch = nil
  if not f then
    return false
  end
  local got = 0
  if near then
    got = take_at(c, f)
  end
  if got <= 0 then
    t.ctx.fetch_tried = t.ctx.fetch_tried or {}
    t.ctx.fetch_tried[f.key] = game.tick + M.TRIED_TICKS
    log(
      "[ai-companion] ensure_item: "
        .. f.item
        .. " not fetched from "
        .. f.key
        .. " ("
        .. (near and "nothing to take there" or "not reached")
        .. ") -- not tried again "
        .. "for "
        .. M.TRIED_TICKS
        .. " ticks"
    )
  elseif t.ctx.raw_wait_deadline then
    -- (a take: a raw material's wait for its drills starts anew -- task_pool_ensure_item)
    t.ctx.raw_wait_deadline[f.item] = nil
  end
  return false
end

return M

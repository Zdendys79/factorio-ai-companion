-- The gather queue's FIND state (queues_gather.lua): the nearest usable tile of the
-- resource (seen, not mined out, not built on, away from spawners, standable), and the
-- walk to it started.
local u = require("commands.init")
local seen_map = require("commands.seen_map")
local core = require("commands.queues_core")
local mine_diag = require("commands.queues_gather_diag")

local _tile_key = core.tile_key

local M = {}

-- 4-state resource-tile model (2026-07-21, Zdendys's own explicit design; WIDENED
-- 2026-07-24 per his own direct instruction "netezit suroviny pod postavenymi
-- budovami" -- don't mine resources under built buildings): a resource-bearing
-- tile is always in exactly one of: (a) available, (b) a building already
-- covers it -- ORIGINALLY checked only mining-drill (2026-07-21), now ANY
-- built building (furnace, chest, belt, inserter, assembler, pole, ... -- see
-- building_covers_tile below), (c) it carries a different resource than its
-- neighboring field (only relevant to a DRILL's own 2x2+ footprint, not to
-- hand-mining a single 1x1 entity -- the drill's anchor is chosen by Python, not
-- here), (d)
-- already mined out. (a)/(d) were already correctly handled here (amount>0);
-- state (b) closes two related gaps: the companion must not hand-mine a tile
-- an automated drill is ALREADY covering (competing with its own automation
-- for no reason), and must not attempt to hand-mine a tile ANY OTHER building
-- (chest, furnace, belt, ...) happens to sit on/over either.
--
-- Resource entities coexist at the same position as normal buildings in
-- Factorio (confirmed elsewhere in this codebase, e.g. building.lua's
-- fac_building_empty, which must explicitly exclude type=="resource" from an
-- unfiltered find_entities_filtered for the identical reason) -- so this check
-- must explicitly exclude "resource" itself, plus natural/non-built entities
-- (trees, rocks, cliffs, characters, dropped items, biters) that are NOT
-- "built buildings" and must never block hand-mining just for existing nearby.
local NON_BUILDING_TYPES = {
  resource = true,
  character = true,
  tree = true,
  ["simple-entity"] = true,
  cliff = true,
  ["item-entity"] = true,
  ["item-request-proxy"] = true,
  unit = true,
  ["unit-spawner"] = true,
}
-- (the tile's own square: an area search meets every building whose box covers part of
-- it -- a position+radius search meets an entity only by its centre, so a 3x3 drill whose
-- centre lies 1.4 tiles off still covers the tile it misses)
function M.building_covers_tile(surf, position)
  local x, y = position.x, position.y
  for _, e in
    ipairs(surf.find_entities_filtered {
      area = { { x - 0.45, y - 0.45 }, { x + 0.45, y + 0.45 } },
    })
  do
    if e.valid and not NON_BUILDING_TYPES[e.type] then
      return true
    end
  end
  return false
end

-- ticks between two looks of a search that found nothing (within its retry of 300 ticks:
-- find_retry_deadline in the "find" state)
local FIND_RETRY_GAP = 60

-- Whether the resource entity `e` is one she may gather (`blacklist`: tile keys skipped).
local function usable(surf, e, blacklist)
  -- (only what was seen: game rule 82, commands/seen_map.lua)
  return e.valid
    and (e.amount or 0) > 0
    and seen_map.is_seen(surf.index, e.position.x, e.position.y)
    and not (blacklist and blacklist[_tile_key(e.position)])
    and not M.building_covers_tile(surf, e.position)
    and surf.count_entities_filtered { type = "unit-spawner", position = e.position, radius = 20 } == 0
    and surf.find_non_colliding_position("character", e.position, 2.5, 0.5)
end

-- The count of `ores` by the first reason each is unusable (seen_map aside).
local function rejections(surf, ores, blacklist)
  local n = { depleted = 0, blacklisted = 0, built_on = 0, near_spawner = 0, no_stand_pos = 0 }
  for _, e in ipairs(ores) do
    if e.valid then
      if (e.amount or 0) <= 0 then
        n.depleted = n.depleted + 1
      elseif blacklist and blacklist[_tile_key(e.position)] then
        n.blacklisted = n.blacklisted + 1
      elseif M.building_covers_tile(surf, e.position) then
        n.built_on = n.built_on + 1
      elseif
        surf.count_entities_filtered { type = "unit-spawner", position = e.position, radius = 20 } > 0
      then
        n.near_spawner = n.near_spawner + 1
      elseif not surf.find_non_colliding_position("character", e.position, 2.5, 0.5) then
        n.no_stand_pos = n.no_stand_pos + 1
      end
    end
  end
  return n
end

-- The nearest usable `resource` entity within 400 tiles, or nil and why none is usable.
local function find_reachable_resource(surf, from, resource, blacklist)
  local ores = surf.find_entities_filtered { name = resource, position = from, radius = 400 }
  table.sort(ores, function(a, b)
    return u.distance(a.position, from) < u.distance(b.position, from)
  end)
  for _, e in ipairs(ores) do
    if usable(surf, e, blacklist) then
      return e
    end
  end
  -- Diagnostic (2026-07-08, live-caught: gather("coal",5) stalled ~42 real seconds with
  -- 0 gathered on one live run, despite an isolated repro of the identical call
  -- completing in ~2s -- no code difference found between the two paths, so the
  -- CAUSE must be map/entity-state-specific to that one run. This logs exactly WHY
  -- the search came up empty (zero candidates at all vs. every candidate rejected by
  -- a specific filter), so the next occurrence shows the real reason instead of just
  -- "gathered 0" with no further clue. Zdendys: "If something is 'unreachable' it is a
  -- bug! NEVER the map's fault!" -- this is a diagnostic-only addition, no behavior change.
  local n = rejections(surf, ores, blacklist)
  return nil,
    string.format(
      "find_reachable_resource: no usable %s within 400 tiles of (%.1f,%.1f) -- total=%d "
        .. "depleted=%d blacklisted=%d built_on=%d near_spawner=%d no_stand_pos=%d",
      resource,
      from.x,
      from.y,
      #ores,
      n.depleted,
      n.blacklisted,
      n.built_on,
      n.near_spawner,
      n.no_stand_pos
    )
end

-- Nothing usable found: looked at again within the retry, then the gather is done.
local function none_found(cid, q, why)
  -- Bounded retry (2026-07-08, live-caught: gather("coal") returned {gathered=0,
  -- done=true, blacklist=[]} on the VERY FIRST check on one fresh map -- 5
  -- follow-up trials with the same map-gen settings all found 400-600+ reachable
  -- coal patches, ruling out "genuinely no coal nearby" as the norm. A transient
  -- miss here (e.g. this companion's own position not yet settled right after
  -- spawn, or some other momentary condition) previously gave up PERMANENTLY on
  -- the very first empty result with no second look at all -- same class of fix
  -- as the collision-retry above, just for "found nothing" instead of "found
  -- something blocked".
  q.find_retry_deadline = q.find_retry_deadline or (game.tick + 300)
  if game.tick < q.find_retry_deadline then
    q.find_next_tick = game.tick + FIND_RETRY_GAP
    return
  end
  u.log_error(why, "gather_queue")
  q.run_end_tick = game.tick
  if q.walk and storage.walking_queues[cid] == q.walk then
    storage.walking_queues[cid] = nil -- (its own walk ends with it)
  end
  q.state = "done" -- no reachable patch left after retrying -> done, return what we have
end

-- (an empty search is looked at again every FIND_RETRY_GAP ticks, not on every
-- turn of the queue: each look scans 400 tiles; the reason is logged once, when the
-- retry gives up)
function M.tick(cid, q, c, surf, inv)
  if q.find_next_tick and game.tick < q.find_next_tick then
    return
  end
  local e, why = find_reachable_resource(surf, c.entity.position, q.resource, q.blacklist)
  if not e then
    none_found(cid, q, why)
    return
  end
  local mp = e.prototype.mineable_properties
  if not (mp and mp.products and mp.products[1]) then
    -- Non-standard resource (no item product, e.g. a fluid-only patch) -- blacklist this
    -- tile and retry next tick instead of crashing on a nil index.
    q.blacklist = q.blacklist or {}
    q.blacklist[_tile_key(e.position)] = true
    u.log_error(
      "gather queue: resource '"
        .. q.resource
        .. "' at ("
        .. math.floor(e.position.x)
        .. ","
        .. math.floor(e.position.y)
        .. ") has no minable item product, skipping",
      "gather_queue"
    )
    return
  end
  -- (a patch found: a later search, once it is mined out, gets its own retry)
  q.find_retry_deadline, q.find_next_tick = nil, nil
  q.entity_pos = { x = e.position.x, y = e.position.y }
  q.product = mp.products[1].name
  if not q.start_count then
    q.start_count = inv.get_item_count(q.product)
  end
  -- distance-scaled deadline: 25 ticks/tile (~3.7x the expected walk) so a legit long walk is
  -- never aborted, but a companion STUCK on an obstacle (standable != path-reachable) bails fast
  -- instead of hanging the whole 180s (the "3 min and 0 coal" bug).
  q.approach_deadline = u.approach_deadline(c.entity.position, e.position)
  -- radius=1 (not 3): walk essentially ONTO the resource tile, not just "in the
  -- neighborhood" -- see MINE_ADJACENT_RANGE comment above (native mining needs real
  -- adjacency, confirmed live 2026-07-03).
  storage.walking_queues[cid] =
    { target = surf.find_non_colliding_position("character", e.position, 1, 0.5) or e.position }
  q.walk = storage.walking_queues[cid] -- (its walk: the pathfinder's verdict on it)
  q.state = "approach"
  -- DIAGNOSTIC (2026-07-11 extension -- see MINE_DIAG_CAP/STATUS comment above):
  -- the fresh per-attempt mine_diag buffer now starts HERE, at the very beginning
  -- of the WALKING approach, instead of only once "mine" begins. The open Mode A/B
  -- investigation's own next concrete step was to observe the walking-to-mine
  -- transition boundary itself (previously entirely unrecorded, since the old
  -- reset point discarded every approach-phase tick before any sample of it could
  -- ever be taken).
  mine_diag.reset(cid)
end

return M

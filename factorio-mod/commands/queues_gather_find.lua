-- The gather queue's FIND state (queues_gather.lua): the nearest usable tile of the
-- resource (seen, not mined out, not built on, away from seen spawners, out of every seen nest's
-- danger and every group she fled from -- P4: no step walks her into a danger she met --,
-- standable), and the walk to it started.
--   /fac_ore_edge <resource> <x> <y> [margin [refused]] -> {x, y} the tile a gather from (x, y) takes (an
--   edge tile where one is near) -- with `margin`, one whose ground within that many tiles lies
--   in no danger of a new site (task_pool_hold_refusal.site_danger: a seen nest's, a camp's or a
--   group's she fled from), the tiles failing it passed over (at most SITE_TRIES), and with
--   `refused` ("x,y;x,y") the ground within the margin of each of those spots passed over too
--   (sites the caller's queue refused) --, or {why} -- read-only
--   (factorio-ai src/rl/bootstrap_site.py: a plate line started anew where the enemy is not)
local u = require("commands.init")
local seen_map = require("commands.seen_map")
local core = require("commands.queues_core")
local mine_diag = require("commands.queues_gather_diag")
local base_map = require("commands.base_map")
local stand_spot = require("commands.stand_spot")
local hold_refusal = require("commands.task_pool_hold_refusal")

local _tile_key = core.tile_key

local M = {}

-- A resource tile is in exactly one of four states (Zdendys: "netezit suroviny pod
-- postavenymi budovami" -- no hand mining under built buildings): (a) available, (b) a
-- building covers it (any building of the base, not only a drill: she neither competes with
-- a drill nor mines under a chest, a furnace or a belt), (c) it carries another resource than
-- its field (only a drill's footprint, chosen by Python), (d) mined out. (b) is read from the
-- base map (commands/base_map.lua: a building's box over the tile, not only its centre); an
-- enemy's worm or spawner on the tile (no building of the base) blocks it too.
function M.building_covers_tile(surf, position)
  if base_map.covers_tile(surf, position) then
    return true
  end
  local x, y = position.x, position.y
  return surf.count_entities_filtered {
    area = { { x - 0.45, y - 0.45 }, { x + 0.45, y + 0.45 } },
    force = "enemy",
    type = { "turret", "unit-spawner" },
  } > 0
end

-- the resource search's reach, and how much farther than the nearest usable tile an edge
-- tile is looked for
local SEARCH_RADIUS = 400
local EDGE_DETOUR = 32

-- ticks between two looks of a search that found nothing (within its retry of 300 ticks:
-- find_retry_deadline in the "find" state)
local FIND_RETRY_GAP = 60

M.SPAWNER_KEEP = 20 -- tiles a gathered tile keeps off a seen spawner

-- Whether a spawner she has seen (its chunk seen: game rule 82, P28) stands within SPAWNER_KEEP
-- of `p`.
local function near_spawner(surf, p)
  local found = surf.find_entities_filtered { type = "unit-spawner", position = p, radius = M.SPAWNER_KEEP }
  for _, s in ipairs(found) do
    if seen_map.is_seen(surf.index, s.position.x, s.position.y) then
      return true
    end
  end
  return false
end

-- Whether point `p` on surface `si` lies in a seen nest's, a camp's or a fled group's danger.
local function in_danger(si, p)
  return hold_refusal.point_danger(si, p) ~= nil
end

-- Whether the resource entity `e` is one she may gather (`blacklist`: tile keys skipped).
local function usable(surf, e, blacklist)
  -- (only what was seen: game rule 82, commands/seen_map.lua)
  return e.valid
    and (e.amount or 0) > 0
    and seen_map.is_seen(surf.index, e.position.x, e.position.y)
    and not (blacklist and blacklist[_tile_key(e.position)])
    and not M.building_covers_tile(surf, e.position)
    and not near_spawner(surf, e.position)
    and not in_danger(surf.index, e.position)
    and surf.find_non_colliding_position("character", e.position, 2.5, 0.5)
end

-- The count of `ores` by the first reason each is unusable (seen_map aside).
local function rejections(surf, ores, blacklist)
  local n = { depleted = 0, blacklisted = 0, built_on = 0, near_spawner = 0, in_danger = 0, no_stand_pos = 0 }
  for _, e in ipairs(ores) do
    if e.valid then
      if (e.amount or 0) <= 0 then
        n.depleted = n.depleted + 1
      elseif blacklist and blacklist[_tile_key(e.position)] then
        n.blacklisted = n.blacklisted + 1
      elseif M.building_covers_tile(surf, e.position) then
        n.built_on = n.built_on + 1
      elseif near_spawner(surf, e.position) then
        n.near_spawner = n.near_spawner + 1
      elseif in_danger(surf.index, e.position) then
        n.in_danger = n.in_danger + 1
      elseif not surf.find_non_colliding_position("character", e.position, 2.5, 0.5) then
        n.no_stand_pos = n.no_stand_pos + 1
      end
    end
  end
  return n
end

-- The tile keys of `ores` (the edge test's neighbours).
local function tile_set(ores)
  local set = {}
  for _, e in ipairs(ores) do
    set[_tile_key(e.position)] = true
  end
  return set
end

local NEIGHBOURS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }

-- Whether the ore `e` lies on its deposit's edge: a side neighbour carries none of its
-- resource (P3, P10: by hand she takes the edge tiles and leaves the dense ones to the
-- drills). A neighbour beyond the search's radius counts as ore (no false edge at its rim).
local function on_edge(e, tiles, from)
  for _, d in ipairs(NEIGHBOURS) do
    local p = { x = e.position.x + d[1], y = e.position.y + d[2] }
    if not tiles[_tile_key(p)] and u.distance(p, from) < SEARCH_RADIUS - 1 then
      return true
    end
  end
  return false
end

-- The usable `resource` entity within SEARCH_RADIUS to take: the nearest edge tile, else
-- the nearest usable one -- an edge tile is looked for no farther than EDGE_DETOUR beyond the
-- nearest usable tile -- or nil and why none is usable.
local function find_reachable_resource(surf, from, resource, blacklist)
  local ores = surf.find_entities_filtered { name = resource, position = from, radius = SEARCH_RADIUS }
  table.sort(ores, function(a, b)
    return u.distance(a.position, from) < u.distance(b.position, from)
  end)
  local tiles = tile_set(ores)
  local nearest_usable, bound = nil, math.huge
  for _, e in ipairs(ores) do
    local d = u.distance(e.position, from)
    if d > bound then
      break
    end
    -- (the cheap edge test first: a dense tile is judged only while no usable one is known)
    local edge = on_edge(e, tiles, from)
    if (edge or not nearest_usable) and usable(surf, e, blacklist) then
      if edge then
        return e
      end
      nearest_usable, bound = e, d + EDGE_DETOUR
    end
  end
  if nearest_usable then
    return nearest_usable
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
        .. "depleted=%d blacklisted=%d built_on=%d near_spawner=%d in_danger=%d no_stand_pos=%d",
      resource,
      from.x,
      from.y,
      #ores,
      n.depleted,
      n.blacklisted,
      n.built_on,
      n.near_spawner,
      n.in_danger,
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
  q.none_why = why -- (the step that asked for it names it in its failure)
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
  local stand = surf.find_non_colliding_position("character", e.position, 1, 0.5) or e.position
  -- (her stop within mining reach of the tile, never on a belt or a rail: stand_spot)
  storage.walking_queues[cid] = stand_spot.walk(stand, core.MINE_ADJACENT_RANGE, q.entity_pos)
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

-- the tiles a site search with a margin passes over at most (each a new search)
local SITE_TRIES = 64

-- The tiles within `margin` of each spot of `refused` ("x,y;x,y": the caller's sites refused
-- before) as a passed-over set: a site search never returns to them.
local function refused_tiles(refused, margin)
  local passed = {}
  for sx, sy in string.gmatch(refused or "", "(-?[%d.]+),(-?[%d.]+)") do
    local cx, cy = math.floor(tonumber(sx)), math.floor(tonumber(sy))
    for dx = -margin, margin do
      for dy = -margin, margin do
        passed[_tile_key({ x = cx + dx + 0.5, y = cy + dy + 0.5 })] = true
      end
    end
  end
  return passed
end

-- The edge tile of `resource` from `from` whose ground within `margin` lies in no danger, off
-- the `refused` sites' ground, or nil and why (the last tile passed over and its danger).
local function safe_site(surf, from, resource, margin, refused)
  local passed, last = refused_tiles(refused, margin), nil
  for _ = 1, SITE_TRIES do
    local e, why = find_reachable_resource(surf, from, resource, passed)
    if not e then
      return nil, last or why
    end
    local danger = hold_refusal.site_danger(surf.index, e.position, margin)
    if not danger then
      return e
    end
    passed[_tile_key(e.position)] = true
    local text = "the tile (%.1f,%.1f) within %d tiles of %s"
    last = string.format(text, e.position.x, e.position.y, margin, danger)
  end
  return nil, last
end

commands.add_command("fac_ore_edge", nil, function(cmd)
  u.safe_command(function()
    local w = u.words(cmd.parameter)
    local x, y = tonumber(w[2]), tonumber(w[3])
    if not (w[1] and prototypes.entity[w[1]] and x and y) then
      u.json_response({ error = "usage: /fac_ore_edge <resource> <x> <y>" })
      return
    end
    local surf = game.surfaces[1]
    local margin = tonumber(w[4])
    local e, why
    if margin then
      e, why = safe_site(surf, { x = x, y = y }, w[1], margin, w[5])
    else
      e, why = find_reachable_resource(surf, { x = x, y = y }, w[1], nil)
    end
    if not e then
      u.json_response({ why = why })
      return
    end
    u.json_response({ x = e.position.x, y = e.position.y })
  end)
end)

return M

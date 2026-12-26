-- The gather queue's FIND state (queues_gather.lua): the nearest usable tile of the
-- resource (seen, not mined out, not built on, out of every seen nest's and camp's danger and
-- every group she fled from -- P4: no step walks her into a danger she met --,
-- standable), and the walk to it started, planned round the seen nests and camps (walk_nest_way): a
-- tile no such way leads to is skipped with its cause and the next one tried.
local u = require("commands.init")
local faults = require("commands.faults")
local step_cause = require("commands.step_cause")
local seen_map = require("commands.seen_map")
local core = require("commands.queues_core")
local base_map = require("commands.base_map")
local stand_spot = require("commands.stand_spot")
local hold_refusal = require("commands.task_pool_hold_refusal")
local walks = require("commands.walk")
local nest_way = require("commands.walk_nest_way")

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

-- Whether point `p` on surface `si` lies in a seen nest's, a camp's or a fled group's danger.
local function in_danger(si, p)
  return hold_refusal.point_danger(si, p) ~= nil
end

-- tiles round a tile no safe way leads to that are skipped with it: the danger that bars the one
-- bars its neighbours, and a field's tiles are not planned to one by one
local BARRED_RADIUS = 16

-- Whether the tile at `position` lies by one of `barred`, the tiles no safe way leads to.
local function is_barred(barred, position)
  for _, spot in ipairs(barred or {}) do
    if u.distance(spot, position) <= BARRED_RADIUS then
      return true
    end
  end
  return false
end

-- Whether the resource entity `e` is one she may gather (`blacklist`: tile keys skipped; `barred`:
-- is_barred).
local function usable(surf, e, blacklist, barred)
  -- (only what was seen: game rule 82, commands/seen_map.lua)
  return e.valid
    and (e.amount or 0) > 0
    and seen_map.is_seen(surf.index, e.position.x, e.position.y)
    and not (blacklist and blacklist[_tile_key(e.position)])
    and not is_barred(barred, e.position)
    and not M.building_covers_tile(surf, e.position)
    and not in_danger(surf.index, e.position)
    and surf.find_non_colliding_position("character", e.position, 2.5, 0.5)
end

-- The first reason the resource entity `e` is unusable (usable's tests in its order), nil for none.
local function rejection(surf, e, blacklist, barred)
  if (e.amount or 0) <= 0 then
    return "depleted"
  elseif not seen_map.is_seen(surf.index, e.position.x, e.position.y) then
    return "unseen"
  elseif blacklist and blacklist[_tile_key(e.position)] then
    return "blacklisted"
  elseif is_barred(barred, e.position) then
    return "no_way"
  elseif M.building_covers_tile(surf, e.position) then
    return "built_on"
  elseif in_danger(surf.index, e.position) then
    return "in_danger"
  elseif not surf.find_non_colliding_position("character", e.position, 2.5, 0.5) then
    return "no_stand_pos"
  end
  return nil
end

local REASONS = { "depleted", "unseen", "blacklisted", "no_way", "built_on", "in_danger", "no_stand_pos" }

-- The count of `ores` (the nearest first) by the reason each is unusable, in words, and the cause in fields
-- (step_cause.lua) when a danger keeps her off any: the nearest such tile's -- the one thing of them all that
-- passes, so what she asked for can be had again. It bars her way to the item, never the place of the build
-- that needs it: that site stays good.
local function rejections(surf, ores, blacklist, barred)
  local n, cause = {}, nil
  for _, e in ipairs(ores) do
    local reason = e.valid and rejection(surf, e, blacklist, barred) or "gone"
    n[reason] = (n[reason] or 0) + 1
    if reason == "in_danger" and not cause then
      local _, danger = hold_refusal.point_danger(surf.index, e.position)
      cause = step_cause.danger(step_cause.ON_WAY, e.position, danger)
    end
  end
  local words = {}
  for i, reason in ipairs(REASONS) do
    words[i] = reason .. "=" .. (n[reason] or 0)
  end
  return table.concat(words, " "), cause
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
-- nearest usable tile -- or nil, why none is usable (P1: told, never a silent zero) and the danger
-- that keeps her off some (step_cause.lua), nil for none.
local function find_reachable_resource(surf, from, resource, blacklist, barred)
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
    if (edge or not nearest_usable) and usable(surf, e, blacklist, barred) then
      if edge then
        return e
      end
      nearest_usable, bound = e, d + EDGE_DETOUR
    end
  end
  if nearest_usable then
    return nearest_usable
  end
  local why, cause = rejections(surf, ores, blacklist, barred)
  local text = "find_reachable_resource: no usable %s within %d tiles of (%.1f,%.1f) -- total=%d %s"
  return nil, string.format(text, resource, SEARCH_RADIUS, from.x, from.y, #ores, why), cause
end

-- Nothing usable found (`why`, and its `cause` in fields: step_cause.lua, nil when none is known):
-- looked at again within the retry, then the gather is done -- at once for a danger, which no second look
-- ends: a usual event, what stands there is the clearing's.
local function none_found(q, why, cause)
  local held = step_cause.fight_held(cause)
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
  if not held and game.tick < q.find_retry_deadline then
    q.find_next_tick = game.tick + FIND_RETRY_GAP
    return
  end
  if held then
    faults.usual(why, "gather_in_danger")
  else
    u.log_error(why, "gather_queue")
  end
  q.none_why, q.none_cause = why, cause -- (the step that asked for it names them in its failure)
  q.run_end_tick = game.tick
  q.state = "done" -- no reachable patch left after retrying -> done, return what we have
end

-- The tile at `position`, no way round the seen dangers leads to it now (`why`, and its `cause` in
-- fields: step_cause.lua, nil when none is known): skipped for this gather with its neighbours
-- (is_barred), both kept for its end (barred_why, barred_cause), never a tile condemned; told once a
-- gather.
function M.bar(cid, q, position, why, cause)
  if not q.barred then
    q.barred = {}
    log(string.format("[ai-companion] gather: #%d skips the %s at (%.1f,%.1f): %s -- the next one tried",
      cid, q.resource, position.x, position.y, why))
  end
  q.barred[#q.barred + 1] = { x = position.x, y = position.y }
  q.barred_why, q.barred_cause = why, cause
end

-- The way of her walk to the ore tile `e` (she stands at `stand` to mine it): walk_nest_way's
-- waypoints, or nil when no safe way leads there -- the tile skipped (bar).
local function way_to(cid, q, c, e, stand)
  local ways, refused, cause = nest_way.plan(c.entity, stand)
  if ways then
    return ways
  end
  M.bar(cid, q, e.position, refused, cause)
  q._stale_ticks = 0 -- (she stands while she looks: no stall, each look ends some tiles)
  return nil
end

-- (an empty search is looked at again every FIND_RETRY_GAP ticks, not on every
-- turn of the queue: each look scans 400 tiles; the reason is logged once, when the
-- retry gives up)
function M.tick(cid, q, c, surf, inv)
  if q.find_next_tick and game.tick < q.find_next_tick then
    return
  end
  local from = c.entity.position
  local e, why, cause = find_reachable_resource(surf, from, q.resource, q.blacklist, q.barred)
  if not e then
    none_found(q, q.barred_why or why, q.barred_cause or cause)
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
  -- radius=1 (not 3): walk essentially ONTO the resource tile, not just "in the
  -- neighborhood" -- see MINE_ADJACENT_RANGE comment above (native mining needs real
  -- adjacency, confirmed live 2026-07-03).
  local stand = surf.find_non_colliding_position("character", e.position, 1, 0.5) or e.position
  local ways = way_to(cid, q, c, e, stand)
  if not ways then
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
  q.approach_deadline = u.approach_deadline(from, stand, walks.way_length(from, ways, stand))
  -- (her stop within mining reach of the tile, never on a belt or a rail: stand_spot)
  -- (kept as its own walk: the pathfinder's verdict on it)
  local walk = stand_spot.walk(stand, core.MINE_ADJACENT_RANGE, q.entity_pos)
  q.walk = walks.set(cid, nest_way.routed(ways, walk), "gather approach")
  q.state = "approach"
end

return M

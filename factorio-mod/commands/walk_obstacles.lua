-- The trees and rocks in her way on a walk (control.lua's walking queues): which
-- obstacles count as clearable, and which one of them she clears first -- the one ahead
-- of her that her inventory can take the yield of.
local u = require("commands.init")
local queues_core = require("commands.queues_core")
local clearing = require("commands.clearing")
local Room = require("commands.upkeep_room")
local R = require("commands.reservations")

local M = {}

-- Decorative rocks worth opportunistically clearing (2026-07-05, Zdendys's exhaustive
-- list: "All the rock types being searched for are: Big rock, big sandy rock: 120
-- tick / Huge rock: 180tick"). Named explicitly rather than matching the broader type='simple-entity'
-- prototype category: that type ALSO covers a lot of other-planet Space Age content
-- (Vulcanus volcanic-rock/stromatolite/demolisher-corpse, Fulgora rock/ruins,
-- lithium-iceberg, etc. -- confirmed live via prototypes.entity, 2026-07-05) that must
-- NOT be swept up by a home-planet obstacle-clearing rule if the companion ever operates
-- elsewhere. Trees, by contrast, ARE matched by the generic type='tree' prototype
-- category everywhere below -- confirmed live that this correctly covers every variant
-- Zdendys listed (tree-01/02/07/08/09 and color variants, dry-tree, dead-grey-trunk,
-- dead-tree-desert, dead-dry-hairy-tree, dry-hairy-tree), so no equivalent name list is
-- needed for trees.
local CLEARABLE_ROCK_NAMES = { "big-rock", "big-sand-rock", "huge-rock" }
-- an obstacle passed for her full inventory asks for a slot by this deadline
local WALK_ROOM_TICKS = 3600

-- Trees matched by the generic type='tree' prototype category (covers every variant,
-- confirmed live 2026-07-05 -- see CLEARABLE_ROCK_NAMES comment above for why rocks are
-- NOT matched this same broad way) + the exact named rocks worth clearing. Two separate
-- find_entities_filtered calls (Factorio's filter ANDs type/name together within one
-- call, it can't OR a type against a name list) merged into one result list.
function M.find_clearable_obstacles(surf, pos, radius)
  local trees = surf.find_entities_filtered { position = pos, radius = radius, type = "tree" }
  local rocks = surf.find_entities_filtered { position = pos, radius = radius, name = CLEARABLE_ROCK_NAMES }
  local out = {}
  for _, e in ipairs(trees) do
    out[#out + 1] = e
  end
  for _, e in ipairs(rocks) do
    out[#out + 1] = e
  end
  return out
end

-- The obstacle of `list` to clear first: the nearest to the point one tile from `from`
-- toward `toward` (her way on -- the next waypoint or the target), or to `from` itself
-- without a heading; with `within`, only one at most that far from that point (in her
-- way). (The first match cut trees beside and behind her: a solid forest walk took 70
-- ticks a tree for one tile in seven, and a path along a forest's edge stopped at every
-- tree beside it -- factorio-ai live_verify_forest_walk_2026_11_19.) `skip`: tile keys
-- of obstacles given up on for this walk (CLEAR_TARGET_MAX_TICKS). nil for none.
local function obstacle_ahead(list, from, toward, within, skip)
  local p = from
  if toward then
    local d = u.distance(from, toward)
    if d > 0 then
      p = { x = from.x + (toward.x - from.x) / d, y = from.y + (toward.y - from.y) / d }
    end
  end
  local best, bd = nil, within or math.huge
  for _, e in ipairs(list) do
    if e.valid and not (skip and skip[queues_core.tile_key(e.position)]) then
      local dd = u.distance(e.position, p)
      if dd < bd then
        best, bd = e, dd
      end
    end
  end
  return best
end

-- obstacle_ahead for her walk's clearing (q.clear_skip passed over), but only an obstacle
-- whose yield her inventory takes: with it full one never comes down (the engine keeps
-- mining it, CLEAR_TARGET_MAX_TICKS lost) -- such an obstacle is skipped for this walk at
-- once (logged), the walk goes round it, and a slot is asked for (upkeep_room.lua: her
-- surplus scan puts away what she holds most of) so the next walk clears its way.
function M.minable_ahead(e, q, list, from, toward, within)
  local inv = e.get_main_inventory()
  for _ = 1, #list do
    local o = obstacle_ahead(list, from, toward, within, q.clear_skip)
    if not o or clearing.room_for(inv, o) then
      return o
    end
    q.clear_skip = q.clear_skip or {}
    q.clear_skip[queues_core.tile_key(o.position)] = true
    Room.request_of(e, 1, WALK_ROOM_TICKS, "a walk's obstacle")
    u.log_error(
      string.format(
        "walk: %s at (%.1f,%.1f) not mined -- the inventory of companion %s takes nothing of it; passed",
        o.name,
        o.position.x,
        o.position.y,
        tostring(R.cid_of(e))
      ),
      "walk_inventory_full"
    )
  end
  return nil
end

-- Her way on for obstacle_ahead: the walk's next waypoint, else its target.
function M.walk_heading(q)
  local wp = q.path and q.path_idx and q.path[q.path_idx]
  return (wp and wp.position) or q.target
end

return M

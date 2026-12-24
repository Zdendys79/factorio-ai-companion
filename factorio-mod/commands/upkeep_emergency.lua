-- The emergency surplus chest (factorio-ai P8 and the job table of docs/architecture_roles.md:
-- her put-away is the mod's alone). A surplus of hers that no store, surplus chest or furnace
-- takes while her inventory is at its floor (inventory_watch.FLOOR empty slots or fewer) goes
-- into a chest the mod places itself, so her inventory never fills and stalls her work:
-- the nearest tile round her within SEARCH_RADIUS (at least MIN_DIST off her) where a chest
-- can stand as it is, by the building rules -- no ore under it (P11), no ground kept for a
-- later build (kept_ground.lua), inside the build area, in no seen danger (P4), no belt moving its
-- items onto it (its way out). One task of the surplus scan's own slot: the chest fetched or crafted
-- when she holds none (ensure_item), placed with the role surplus of the item at "central" (it gives
-- what it holds; factorio-ai's layout audit moves its contents to the item's chain start and removes
-- it, P9), the items put in. Bounded: a companion's next try waits RETRY_TICKS after a try that found
-- no tile or could not be submitted (logged); a failed task holds its tile off by the scan's back-off.
-- Nothing is discarded.
-- This file owns the search of such a place (spot): the scout asks it for her own chest
-- (scout_surplus.lua), Python for the emergency chest of a chest removal past its bound:
-- /fac_emergency_spot <x> <y> [<x1,y1,x2,y2> ...] -- read-only: the nearest such tile centre round
--   (x, y) that lies on none of the given rectangles (tile centres, inclusive: the rings of Python's
--   blocks, which only a chest keeps off -- a pole or a pipe may cross them, so they are in no
--   register of the mod) -> {x, y}, {} when there is none, or {error}
local u = require("commands.init")
local build_area = require("commands.build_area")
local geometry = require("commands.geometry")
local hold_refusal = require("commands.task_pool_hold_refusal")
local keep_off = require("commands.keep_off")
local kept_ground = require("commands.kept_ground")
local lane_check = require("commands.lane_check")
local ledger = require("commands.task_pool_ledger")
local BackOff = require("commands.back_off")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.CHEST = "wooden-chest"
M.CHEST_SLOTS = 16 -- the wooden chest's inventory_size (base/prototypes/entity/entities.lua)
M.SEARCH_RADIUS = 6 -- tiles round the point searched from a chest may stand on
M.MIN_DIST = 2 -- off the tile of that point and the tiles touching it
M.RETRY_TICKS = 1800 -- a companion's next try after one that placed nothing
local RETRY = { base = M.RETRY_TICKS }
-- the tiles beside a tile: a belt that moves its items onto it stands on one of them
local BESIDE = { { 0, -1 }, { 1, 0 }, { 0, 1 }, { -1, 0 } }

-- Whether a belt, a splitter or an underground's exit moves its items onto the tile centre `p`.
local function way_out(surface, p)
  for _, step in ipairs(BESIDE) do
    if lane_check.feeds(surface, { x = p.x + step[1], y = p.y + step[2] }, p) then
      return true
    end
  end
  return false
end

-- Whether the tile centre `p` takes the chest as it is: nothing in its way, no ore under it.
local function is_free(surface, force, p)
  return surface.can_place_entity { name = M.CHEST, position = { p.x, p.y }, force = force }
    and surface.count_entities_filtered {
        area = { { p.x - 0.4, p.y - 0.4 }, { p.x + 0.4, p.y + 0.4 } },
        type = "resource",
      }
      == 0
end

-- The danger test (hold_refusal.reader's `place`) of the tiles a search round `point` looks at.
local function danger_round(surface, point)
  local reach = M.SEARCH_RADIUS
  return hold_refusal.reader(surface.index, {
    x1 = point.x - reach,
    y1 = point.y - reach,
    x2 = point.x + reach,
    y2 = point.y + reach,
  }).place
end

-- The nearest tile centre round `point` where the chest may stand (module header), or nil.
-- `unbound`: outside the build area too; `refused(x, y)` (nil: nothing) leaves out more ground.
function M.spot(surface, force, point, unbound, refused)
  local ground, danger = kept_ground.look(), danger_round(surface, point)
  for _, p in ipairs(geometry.tiles_round(point, M.SEARCH_RADIUS, M.MIN_DIST)) do
    local barred = (refused and refused(p.x, p.y))
      or kept_ground.owner_at(ground, p.x, p.y)
      or (not unbound and build_area.outside(M.CHEST, p))
      or danger(p)
    if not barred and is_free(surface, force, p) and not way_out(surface, p) then
      return p
    end
  end
  return nil
end

-- The chest's place beside the companion `c` (spot): the scout's own may lie outside the build area
-- (build_area.scouts_chest); `refused` as spot's -- off the rail grid lines for hers.
function M.spot_beside(c, refused)
  local entity = c.entity
  local unbound = build_area.scouts_chest(c, M.CHEST)
  return M.spot(entity.surface, entity.force, entity.position, unbound, refused)
end

-- The task's steps: the chest (fetched or crafted when she holds none), placed with its role,
-- `count` of `item` put in.
local function steps_for(inv, at, item, count)
  local steps = {}
  if inv.get_item_count(M.CHEST) == 0 then
    steps[1] = { type = "ensure_item", item = M.CHEST, count = 1 }
  end
  steps[#steps + 1] = {
    type = "place",
    entity = M.CHEST,
    x = at.x,
    y = at.y,
    dir = 0,
    chest = { role = "surplus", item = item, at = "central" },
  }
  steps[#steps + 1] = { type = "insert", x = at.x, y = at.y, entity = M.CHEST, item = item, count = count }
  return steps
end

-- The emergency chest's task for `count` of `item` of companion `cid` (`c` her record; `book`
-- the surplus part's waits per companion, back_off; `priority` the put-away's): its task id and
-- its tile's key "x,y", or nil when it waits (logged).
function M.submit(cid, c, item, count, book, priority)
  if BackOff.held(book, cid) then
    return nil
  end
  local at = M.spot_beside(c)
  if not at then
    BackOff.hold_off(book, cid, RETRY)
    log(
      string.format(
        "[ai-companion] upkeep surplus: her inventory is tight and no tile within %d of her takes "
          .. "an emergency chest for %d %s -- tried again in %d ticks",
        M.SEARCH_RADIUS,
        count,
        item,
        M.RETRY_TICKS
      )
    )
    return nil
  end
  local fits = math.min(count, M.CHEST_SLOTS * prototypes.item[item].stack_size)
  local steps = steps_for(c.entity.get_main_inventory(), at, item, fits)
  local r = ledger.submit_task(cid, steps, "upkeep", priority)
  if not r.task_id then
    BackOff.hold_off(book, cid, RETRY)
    log("[ai-companion] upkeep surplus: the emergency chest's task not submitted: " .. tostring(r.error))
    return nil
  end
  log(
    string.format(
      "[ai-companion] upkeep surplus: her inventory is tight -- an emergency surplus chest of %s "
        .. "at (%.1f,%.1f) for %d of it",
      item,
      at.x,
      at.y,
      fits
    )
  )
  return r.task_id, pos_key(at)
end

-- The rectangles of the words from the third on ("x1,y1,x2,y2"), or nil and the word that is none.
local function rects_of(words)
  local rects = {}
  for i = 3, #words do
    local rect = {}
    for corner in words[i]:gmatch("[^,]+") do
      rect[#rect + 1] = tonumber(corner)
    end
    if #rect ~= 4 then
      return nil, words[i]
    end
    rects[#rects + 1] = rect
  end
  return rects
end

commands.add_command("fac_emergency_spot", nil, function(cmd)
  u.safe_command(function()
    local words = u.words(cmd.parameter)
    local x, y = tonumber(words[1]), tonumber(words[2])
    if not (x and y) then
      u.json_response({ error = "usage: /fac_emergency_spot <x> <y> [<x1,y1,x2,y2> ...]" })
      return
    end
    local rings, wrong = rects_of(words)
    if not rings then
      u.json_response({ error = "not a rectangle: " .. wrong })
      return
    end
    local at = M.spot(game.surfaces[1], game.forces.player, { x = x, y = y }, false, function(tile_x, tile_y)
      return keep_off.covers(tile_x, tile_y, rings)
    end)
    u.json_response(at or {})
  end)
end)

return M

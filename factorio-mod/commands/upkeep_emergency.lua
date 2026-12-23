-- The emergency surplus chest (factorio-ai P8 and the job table of docs/architecture_roles.md:
-- her put-away is the mod's alone). A surplus of hers that no store, surplus chest or furnace
-- takes while her inventory is at its floor (inventory_watch.FLOOR empty slots or fewer) goes
-- into a chest the mod places itself, so her inventory never fills and stalls her work:
-- the nearest tile round her within SEARCH_RADIUS (at least MIN_DIST off her) where a chest
-- can stand as it is, by the building rules -- no ore under it (P11), no keep-off rectangle and
-- no reserved tile (the ground later builds wait for), no belt moving its items onto it (its
-- way out). One task of the surplus scan's own slot: the chest fetched or crafted when she holds
-- none (ensure_item), placed with the role surplus of the item at "central" (it gives what it
-- holds; factorio-ai's layout audit moves its contents to the item's chain start and removes it,
-- P9), the items put in. Bounded: a companion's next try waits RETRY_TICKS after a try that
-- found no tile or could not be submitted (logged); a failed task holds its tile off by the
-- scan's back-off. Nothing is discarded.
local base_map = require("commands.base_map")
local keep_off = require("commands.keep_off")
local reserved_tiles = require("commands.reserved_tiles")
local ledger = require("commands.task_pool_ledger")
local BackOff = require("commands.back_off")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.CHEST = "wooden-chest"
M.CHEST_SLOTS = 16 -- the wooden chest's inventory_size (base/prototypes/entity/entities.lua)
M.SEARCH_RADIUS = 6 -- tiles round her a chest may stand on
M.MIN_DIST = 2 -- off her own tile and the tiles touching it
M.RETRY_TICKS = 1800 -- a companion's next try after one that placed nothing
local RETRY = { base = M.RETRY_TICKS }
local BELT_TYPES = { "transport-belt", "underground-belt", "splitter" }
-- a belt's direction (of 16) -> the step its items move by
local MOVES = { [0] = { 0, -1 }, [4] = { 1, 0 }, [8] = { 0, 1 }, [12] = { -1, 0 } }

-- The tile centres round `pos`, nearest first, MIN_DIST to SEARCH_RADIUS away.
local function candidates(pos)
  local cx, cy = math.floor(pos.x), math.floor(pos.y)
  local out = {}
  for dx = -M.SEARCH_RADIUS, M.SEARCH_RADIUS do
    for dy = -M.SEARCH_RADIUS, M.SEARCH_RADIUS do
      local x, y = cx + dx + 0.5, cy + dy + 0.5
      local d = math.sqrt((x - pos.x) ^ 2 + (y - pos.y) ^ 2)
      if d >= M.MIN_DIST and d <= M.SEARCH_RADIUS then
        out[#out + 1] = { x = x, y = y, d = d }
      end
    end
  end
  table.sort(out, function(a, b)
    return a.d < b.d
  end)
  return out
end

-- Whether the tile centre `p` lies in a keep-off rectangle (tile centres, inclusive) or on a
-- reserved tile.
local function kept_off(p, rects)
  if reserved_tiles.reserved_at(p.x, p.y) then
    return true
  end
  for _, r in ipairs(rects) do
    if p.x >= r[1] - 0.5 and p.x <= r[3] + 0.5 and p.y >= r[2] - 0.5 and p.y <= r[4] + 0.5 then
      return true
    end
  end
  return false
end

-- Whether a belt of the map moves its items onto the tile centre `p` (a belt's or a splitter's
-- front, an underground belt's exit).
local function way_out(surface, p)
  for _, b in ipairs(base_map.find { surface = surface, position = p, radius = 1.6, type = BELT_TYPES }) do
    local move = MOVES[b.direction]
    if move and (b.type ~= "underground-belt" or b.belt_to_ground_type == "output") then
      local ax, ay = p.x - b.position.x - move[1], p.y - b.position.y - move[2]
      local along, across = ax, ay
      if move[1] == 0 then
        along, across = ay, ax
      end
      local width = b.type == "splitter" and 1.1 or 0.6
      if math.abs(along) < 0.6 and math.abs(across) < width then
        return true
      end
    end
  end
  return false
end

-- The nearest tile centre round the character `entity` where the emergency chest may stand
-- (module header), or nil.
function M.spot(entity)
  local surface = entity.surface
  local rects = keep_off.rects()
  for _, p in ipairs(candidates(entity.position)) do
    if
      not kept_off(p, rects)
      and surface.can_place_entity { name = M.CHEST, position = { p.x, p.y }, force = entity.force }
      and surface.count_entities_filtered {
          area = { { p.x - 0.4, p.y - 0.4 }, { p.x + 0.4, p.y + 0.4 } },
          type = "resource",
        }
        == 0
      and not way_out(surface, p)
    then
      return { x = p.x, y = p.y }
    end
  end
  return nil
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
  local entity = c.entity
  local at = M.spot(entity)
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
  local steps = steps_for(entity.get_main_inventory(), at, item, fits)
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

return M

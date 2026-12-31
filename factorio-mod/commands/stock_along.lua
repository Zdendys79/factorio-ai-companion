-- Her stock of the parts she lays or makes those of, filled while she stands at the stores for a build
-- (factorio-ai docs/game_principles.md P8, P25).
--
-- Why: her stock of parts is topped up by an errand of its own only while no build waits for her
-- (upkeep_carry), and with a full queue one always does: every build began with a walk to the stores for its
-- few belts, inserters and poles, and every hand craft with one for its few gears or cables.
-- What: she takes on what her free stock lacks to its keep (part_stock) of such a part, and of what the
-- build she goes on with takes (`along` of the task: factorio-ai begun_row), no more than half
-- of what a place gives (the rest stays for the others' builds). No walk is made for it, and none of it is
-- the task's.
-- - top_up(c, t, reach): a build `t` of hers took an item from a place: of every such part that the stores
--   and machines within her reach give;
-- - off_belt(c, t, e, item, want): how many of `item` more than its `want` the build `t` lifts for her stock
--   from the full belt end `e`: with the same lift, as a lane she took from moves and is no longer hers.
local Free = require("commands.free_stock")
local Sources = require("commands.item_sources")
local machine_empty = require("commands.machine_empty")
local pos_key = require("commands.map_keys").pos_key
local PartStock = require("commands.part_stock")
local priority = require("commands.priority")

local M = {}

-- the empty stacks her task keeps for what it still gathers
local ROOM_STACKS = 20

-- What her free stock lacks of `item` to its keep, or to what the task `t` has her take along.
local function lacks(c, t, item)
  local keep = math.max(PartStock.keep(item), (t.along or {})[item] or 0)
  return keep > 0 and keep - math.max(0, Free.free(t.cid, c, item)) or 0
end

-- How many of `item` the place `e` can spare for her stock once `taken` of it are the task `t`'s own: half
-- of what it gives, and never so many that too few stay for another's walk there (item_sources.MIN_TAKE).
-- What stays is kept with the task (t.along_stays) and only rises, with what the place gives: she takes
-- several times on one stop, and each would halve the rest again.
local function to_give(t, e, item, taken)
  local share = Sources.share_there(e, item) - taken
  local key = pos_key(e.position) .. ":" .. item
  t.along_stays = t.along_stays or {}
  t.along_stays[key] = math.max(t.along_stays[key] or Sources.MIN_TAKE, math.ceil(share / 2))
  return math.max(0, share - t.along_stays[key])
end

-- What she takes on of `item` from the place `e` for the task `t`, `taken` of it the task's own.
local function count_from(c, t, e, item, taken)
  local short = lacks(c, t, item)
  return short > 0 and math.min(short, to_give(t, e, item, taken)) or 0
end

local function has_room(c)
  return c.entity.get_main_inventory().count_empty_stacks() > ROOM_STACKS
end

local function is_build(t)
  return (t.kind or priority.DEFAULT_KIND) == priority.DEFAULT_KIND
end

-- Take from the place `e` what her stock lacks of the parts it gives; what she took is added to `got`.
local function take_from(c, t, e, got)
  local inv = Sources.source_inv(e)
  for _, stack in ipairs(inv and inv.get_contents() or {}) do
    local count = count_from(c, t, e, stack.name, 0)
    local taken = count > 0 and machine_empty.move(c, inv, e, stack.name, count) or 0
    if taken > 0 then
      got[#got + 1] = taken .. " " .. stack.name
    end
  end
end

function M.off_belt(c, t, e, item, want)
  return is_build(t) and has_room(c) and count_from(c, t, e, item, want) or 0
end

-- `reach`: how far from her she takes from a place.
function M.top_up(c, t, reach)
  if not is_build(t) then
    return
  end
  local got = {}
  local near = c.entity.surface.find_entities_filtered({
    type = Sources.SOURCE_TYPES,
    position = c.entity.position,
    radius = reach,
    force = c.entity.force,
  })
  for _, e in ipairs(near) do
    if not has_room(c) then
      break
    end
    take_from(c, t, e, got)
  end
  if #got > 0 then
    local parts = table.concat(got, ", ")
    log(string.format("[ai-companion] stock along: #%s took %s for her builds to come", t.cid, parts))
  end
end

return M

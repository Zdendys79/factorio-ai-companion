-- Her stock of the parts she lays, filled while she stands at the stores for a build (factorio-ai
-- docs/game_principles.md P8, P25).
--
-- Why: her stock of parts is topped up by an errand of its own only while no build waits for her
-- (upkeep_carry), and with a full queue one always does: every build began with a walk to the stores for its
-- few belts, inserters and poles.
-- What: top_up(c, t, reach): a build `t` of hers took something from a place; of every part she
-- lays that the stores and machines within her reach give, she takes on what her free stock lacks to its
-- keep (part_stock), no more than half of what a place gives (the rest stays for the others' builds). No
-- walk is made for it, and none of it is the task's.
local Free = require("commands.free_stock")
local Sources = require("commands.item_sources")
local machine_empty = require("commands.machine_empty")
local PartStock = require("commands.part_stock")
local priority = require("commands.priority")

local M = {}

-- the empty stacks her task keeps for what it still gathers
local ROOM_STACKS = 20

-- What her free stock lacks of `item` to its keep.
local function lacks(c, cid, item)
  local keep = PartStock.laid_keep(item)
  return keep > 0 and keep - math.max(0, Free.free(cid, c, item)) or 0
end

-- How many of `item` the place `e` can spare for her stock: half of what it gives, and never so many that too
-- few stay for another's walk there (item_sources.MIN_TAKE).
local function to_give(e, item)
  local share = Sources.share_there(e, item)
  return math.max(0, math.min(math.floor(share / 2), share - Sources.MIN_TAKE))
end

-- Take from the place `e` what her stock lacks of the parts it gives; what she took is added to `got`.
local function take_from(c, cid, e, got)
  local inv = Sources.source_inv(e)
  for _, stack in ipairs(inv and inv.get_contents() or {}) do
    local short = lacks(c, cid, stack.name)
    local count = short > 0 and math.min(short, to_give(e, stack.name)) or 0
    local taken = count > 0 and machine_empty.move(c, inv, e, stack.name, count) or 0
    if taken > 0 then
      got[#got + 1] = taken .. " " .. stack.name
    end
  end
end

-- `reach`: how far from her she takes from a place.
function M.top_up(c, t, reach)
  if (t.kind or priority.DEFAULT_KIND) ~= priority.DEFAULT_KIND then
    return
  end
  local main = c.entity.get_main_inventory()
  local got = {}
  local near = c.entity.surface.find_entities_filtered({
    type = Sources.SOURCE_TYPES,
    position = c.entity.position,
    radius = reach,
    force = c.entity.force,
  })
  for _, e in ipairs(near) do
    if main.count_empty_stacks() <= ROOM_STACKS then
      break
    end
    take_from(c, t.cid, e, got)
  end
  if #got > 0 then
    local parts = table.concat(got, ", ")
    log(string.format("[ai-companion] stock along: #%s took %s for her builds to come", t.cid, parts))
  end
end

return M

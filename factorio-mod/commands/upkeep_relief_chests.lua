-- The smelting units' output chests she empties (factorio-ai docs/game_principles.md P9: every
-- drill-and-furnace pair has an output chest from the very start, so a full furnace never jams
-- the production; P8: a surplus is put away into the store or the surplus chest of its material).
--
-- Why: a unit's output chest is the store of its plates, and only her own stock band (half a
-- stack to 70 % of one) takes from it -- a unit whose chest fills stops for good while the base
-- waits for its plates. Her relief (upkeep_relief.lua) empties such a chest, as it empties a
-- furnace's full output.
-- What:
-- - is_buffer(chest): whether a chest is a production's output buffer -- a role chest whose kind
--   is "buffer" (chest_roles.kind_of: a store no belt fills) that an inserter fills from a
--   furnace; never a target of the relief either (one unit's plates into another's chest only
--   moves the stop);
-- - full_chests(c, off): the buffers of her force on her surface holding FILL_SHARE of what they
--   may hold or more, that no inserter takes from (a chest emptied onto a belt or into a machine
--   feeds that consumer -- its plates are never taken), not the controller's own and not held off
--   in `off`, open to her (item_sources) -- [{e, item, n, d}], nearest to her first;
-- - take_bound(item): what one trip takes from such a chest at most (TAKE_STACKS stacks).
local u = require("commands.init")
local roles = require("commands.chest_roles")
local F = require("commands.upkeep_feeds")
local Regs = require("commands.upkeep_feed_regs")
local Sources = require("commands.item_sources")
local BackOff = require("commands.back_off")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.FILL_SHARE = 0.75 -- a buffer this full (of what its bar lets it hold) is emptied
M.TAKE_STACKS = 8 -- what one trip takes from a buffer at most, in stacks of its item

-- Whether an inserter of the map round `chest` drops into it what it picks from a furnace.
local function furnace_fills(chest)
  local sources, box = F.sources_around(chest)
  for _, ins in pairs(sources) do
    if ins.type == "inserter" and F.drops_into(ins, box) then
      local from = F.pickup_source(ins)
      if from and from.valid and from.type == "furnace" then
        return true
      end
    end
  end
  return false
end

-- Whether the role entry `r` is of the buffer kind (the cheap half of is_buffer: no area search).
local function buffer_kind(r)
  return r ~= nil and roles.kind_of(r) == "buffer"
end

-- Whether `chest` is a production's output buffer (module header).
function M.is_buffer(chest)
  return buffer_kind(roles.get(chest)) and furnace_fills(chest)
end

-- The share of what `chest` may hold of `item` (its bar's slots at the item's stack size) that
-- it holds: count / capacity, and the count.
local function fill_of(chest, item)
  local inv = chest.get_inventory(defines.inventory.chest)
  if not inv then
    return 0, 0
  end
  local n = inv.get_item_count(item)
  local slots = math.min(#inv, inv.get_bar() - 1)
  local capacity = slots * prototypes.item[item].stack_size
  return capacity > 0 and n / capacity or 0, n
end

-- Whether the buffer entry `r` is one she may empty now (module header); its count when so.
local function emptiable(r, off)
  local chest = r.entity
  local share, n = fill_of(chest, r.item)
  if share < M.FILL_SHARE or Regs.own(chest) then
    return nil
  end
  if BackOff.held(off, pos_key(chest.position) .. "|" .. r.item) then
    return nil
  end
  if not buffer_kind(r) or not Sources.open_place(chest) then
    return nil
  end
  if F.picked_from(chest) or not furnace_fills(chest) then
    return nil
  end
  return n
end

-- The full buffers she may empty (module header), nearest first: [{e, item, n, d}]. `off`: the
-- relief's back-off book, by "x,y|item" (back_off).
function M.full_chests(c, off)
  local pos = c.entity.position
  local out = {}
  for _, r in ipairs(roles.entries(c.entity.surface, c.entity.force)) do
    local n = prototypes.item[r.item] and emptiable(r, off)
    if n then
      out[#out + 1] = { e = r.entity, item = r.item, n = n, d = u.distance(pos, r.entity.position) }
    end
  end
  table.sort(out, function(a, b)
    return a.d < b.d
  end)
  return out
end

-- What one trip takes of `item` from a buffer at most (module header).
function M.take_bound(item)
  return M.TAKE_STACKS * prototypes.item[item].stack_size
end

return M

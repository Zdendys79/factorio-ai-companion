-- Where her surplus can go: the chest search of the surplus put-away (upkeep_surplus.lua).
--
-- Why: the put-away (upkeep_surplus) and the relief of her full inventory or a full furnace
-- (clearing.lua, upkeep_relief.lua through upkeep_surplus.relief_chest) look for the same
-- targets; the search itself holds no state.
-- What: RADIUS; pos_key(e) (a chest's key in the back-off books); store_for(c, item, off,
-- near) the best chest of `item` by role within RADIUS (chest_roles.target_rank: its store,
-- else a surplus chest of it at a consumer or a belt's start, else a central one; the
-- nearest within a rank; not the controller's own, not held off in `off`), store_anywhere
-- the same on the whole surface; ore_furnace(c, item, near) the nearest furnace smelting the
-- ore with room in its input.
local u = require("commands.init")
local Regs = require("commands.upkeep_feed_regs")
local roles = require("commands.chest_roles")
local OreFurnace = require("commands.ore_furnace")

local M = {}

M.RADIUS = 300 -- the stores looked for first within this many tiles of her (then anywhere)

-- A chest's key in the back-off books ("x,y" of its centre, one decimal).
function M.pos_key(e)
  return string.format("%.1f,%.1f", e.position.x, e.position.y)
end

-- The chests with a role for `item` (chest_roles.chests_of: the role book, cheap enough for
-- every call) on her surface, within `radius` tiles of `pos` or anywhere (radius nil).
local function role_chests(c, item, pos, radius)
  local out = {}
  for _, e in ipairs(roles.chests_of(c.entity.surface, c.entity.force, item)) do
    if not radius or u.distance(pos, e.position) <= radius then
      out[#out + 1] = e
    end
  end
  return out
end

-- The best of `chests` for her surplus of `item`: a store or a surplus chest of it by role
-- (chest_roles.target_rank) with room for some, not the controller's own and not held off
-- (`off`); the best rank, the nearest to `pos` within it -- or nil.
local function best_chest(chests, item, off, pos)
  -- (by role, docs/stores_and_buffers.md stage 2: the item's store, else a surplus chest
  -- of it at a consumer or a belt's start, else a central one -- a chest without a role is
  -- none of Zdendys's two kinds: no target)
  local best, best_d, best_rank = nil, math.huge, math.huge
  for _, e in pairs(chests) do
    local inv = e.get_inventory(defines.inventory.chest)
    local held_off = off[M.pos_key(e) .. "|" .. item]
    if
      inv
      and inv.get_insertable_count(item) > 0
      and not (held_off and game.tick < held_off)
      and not Regs.own(e)
    then
      local rank = roles.target_rank(e, item)
      if rank then
        local d = u.distance(pos, e.position)
        if rank < best_rank or (rank == best_rank and d < best_d) then
          best, best_d, best_rank = e, d, rank
        end
      end
    end
  end
  return best
end

-- The chest for her surplus of `item` within RADIUS (best_chest) -- or nil. `near`: the
-- point the radius and the distances are taken from (the furnace being emptied), default her.
function M.store_for(c, item, off, near)
  local pos = near or c.entity.position
  return best_chest(role_chests(c, item, pos, M.RADIUS), item, off, pos)
end

-- The same on the whole surface: whether a chest has room does not depend on where she
-- stands (factorio-ai docs/game_principles.md P8, P9) -- Python is asked for a further
-- chest only when none anywhere has room.
function M.store_anywhere(c, item, off, near)
  local pos = near or c.entity.position
  return best_chest(role_chests(c, item, pos, nil), item, off, pos)
end

-- The nearest furnace within RADIUS of `near` (default her) smelting the ore `item` with
-- room in its input (ore_furnace.lua, P16) -- nil when none.
function M.ore_furnace(c, item, near)
  return OreFurnace.nearest(c, item, near or c.entity.position, M.RADIUS, function()
    return false
  end)
end

return M

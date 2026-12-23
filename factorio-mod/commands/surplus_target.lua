-- Where her surplus can go: the chest search of the surplus put-away (upkeep_surplus.lua).
--
-- Why: the put-away (upkeep_surplus) and the relief of her full inventory or a full furnace
-- (clearing.lua, upkeep_relief.lua through upkeep_surplus.relief_chest) look for the same
-- targets; the search itself holds no state.
-- What: RADIUS; store_for(c, item, off, near) the best chest of `item` by role within RADIUS
-- (chest_roles.target_rank: its store, else a surplus chest of it at a consumer or a belt's
-- start, else a central one; the nearest within a rank; not the controller's own, not held off
-- in `off`, not closed to her -- item_sources.open_place --, never a unit's output chest), or nil
-- and why one with room is closed to her: that surplus waits, no further chest is wanted for it;
-- store_anywhere the same on the whole surface;
-- relief_for(c, item, near) the same for what her relief takes out of a full output, by
-- relief_rank (a chest the builds fetch from first); ore_furnace(c, item, near, off) the nearest
-- furnace smelting the ore with room in its input, open to her and not held off. Her wood
-- (Zdendys's answer B, P8) goes by wood_rank: the small pole cell's wood chest (side_feed_book)
-- first, then any surplus chest of fuel -- wood's own, or coal's at a belt's start or at a boiler
-- (wood burns there as coal does) --, then wood's store, then a central one.
local u = require("commands.init")
local Regs = require("commands.upkeep_feed_regs")
local roles = require("commands.chest_roles")
local OreFurnace = require("commands.ore_furnace")
local Book = require("commands.side_feed_book")
local UnitChests = require("commands.upkeep_relief_chests")
local BackOff = require("commands.back_off")
local Sources = require("commands.item_sources")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.RADIUS = 300 -- the stores looked for first within this many tiles of her (then anywhere)
local WOOD = Book.WOOD
-- wood's rank by chest_roles.target_rank of a chest of wood: a surplus chest of it (a boiler's
-- or any other) is a fuel chest (1), its store next (2), a central one last (3)
local WOOD_BY_ROLE_RANK = { [0] = 1, [1] = 2, [2] = 1, [3] = 3 }

-- The rank of `chest` for her wood (module header), or nil: no target for it.
function M.wood_rank(chest)
  if Book.feeds(chest, WOOD) then
    return 0
  end
  local r = roles.get(chest)
  if not r then
    return nil
  end
  if r.item == WOOD then
    return WOOD_BY_ROLE_RANK[roles.target_rank(chest, WOOD)]
  end
  local fuel = r.item == "coal"
    and r.role == "surplus"
    and (r.at == "belt" or (r.at == "consumer" and roles.feeds_boiler(chest)))
  return fuel and 1 or nil
end

-- The rank of `chest` as a target of her surplus of `item` (chest_roles.target_rank; wood by
-- wood_rank), or nil.
local function rank_for(chest, item)
  if item == WOOD then
    return M.wood_rank(chest)
  end
  return roles.target_rank(chest, item)
end

-- The candidate chests of `item`: those with a role for it (chest_roles.chests_of: the role book,
-- cheap enough for every call); for wood also the pole cell's wood chest and the coal chests.
local function candidates(c, item)
  local surface, force = c.entity.surface, c.entity.force
  local out = roles.chests_of(surface, force, item)
  if item ~= WOOD then
    return out
  end
  local more_of = { Book.chests_of(surface, WOOD), roles.chests_of(surface, force, "coal") }
  for _, more in ipairs(more_of) do
    for _, e in ipairs(more) do
      out[#out + 1] = e
    end
  end
  return out
end

-- The candidate chests of `item` on her surface, within `radius` tiles of `pos` or anywhere
-- (radius nil).
local function role_chests(c, item, pos, radius)
  local out = {}
  for _, e in ipairs(candidates(c, item)) do
    if not radius or u.distance(pos, e.position) <= radius then
      out[#out + 1] = e
    end
  end
  return out
end

-- The rank of `chest` as a target of what her relief takes out of a full output of `item`
-- (relief_for), or nil: a chest that gives what it holds -- a store, a supply chest, a central
-- surplus chest, where the builds fetch from -- first, beside a consumer's or a belt's surplus
-- chest that is short (under one stack: its consumer draws on it); any other consumer's or
-- belt's surplus chest only when none of those has room (what is parked there is given out to
-- that consumer alone); the plant's side fuel chest before all (chest_roles.target_rank 0);
-- wood by wood_rank.
function M.relief_rank(chest, item)
  if item == WOOD then
    return M.wood_rank(chest)
  end
  local rank = roles.target_rank(chest, item)
  if rank == nil or rank == 0 then
    return rank
  end
  if roles.store(chest, item) then
    return 1
  end
  return chest.get_item_count(item) < prototypes.item[item].stack_size and 1 or 2
end

-- Whether `chest` has room for some of `item`, is not the controller's own and not held off (`off`).
local function takes(chest, item, off)
  local inv = chest.get_inventory(defines.inventory.chest)
  return inv
    and inv.get_insertable_count(item) > 0
    and not BackOff.held(off, pos_key(chest.position) .. "|" .. item)
    and not Regs.own(chest)
end

-- The best of `chests` for `item`: a chest of it ranked by `rank_of(chest, item)` (nil: no
-- target) with room for some, not the controller's own, not held off (`off`) and never a
-- unit's output chest (upkeep_relief_chests.is_buffer: that only moves its production's stop,
-- and her relief empties it again); the best rank, the nearest to `pos` within it -- or nil, and
-- why one that would have been is closed to her (P4: she waits; nil: none is).
local function best_chest(chests, item, off, pos, rank_of)
  -- (by role, docs/stores_and_buffers.md stage 2: the item's store, else a surplus chest
  -- of it at a consumer or a belt's start, else a central one -- a chest without a role is
  -- none of Zdendys's two kinds: no target)
  local best, best_d, best_rank, closed = nil, math.huge, math.huge, nil
  for _, e in pairs(chests) do
    if takes(e, item, off) then
      local rank = rank_of(e, item)
      local d = rank and u.distance(pos, e.position)
      -- (the buffer's test last, only for a chest that would win: it searches the area)
      local better = rank and (rank < best_rank or (rank == best_rank and d < best_d))
      if better and not UnitChests.is_buffer(e) then
        local open, why = Sources.open_place(e)
        if open then
          best, best_d, best_rank = e, d, rank
        end
        closed = closed or why
      end
    end
  end
  return best, not best and closed or nil
end

-- The chest for her surplus of `item` within RADIUS (best_chest by rank_for) -- or nil. `near`:
-- the point the radius and the distances are taken from, default her.
function M.store_for(c, item, off, near)
  local pos = near or c.entity.position
  return best_chest(role_chests(c, item, pos, M.RADIUS), item, off, pos, rank_for)
end

-- The same on the whole surface: whether a chest has room does not depend on where she
-- stands (factorio-ai docs/game_principles.md P8, P9) -- Python is asked for a further
-- chest only when none anywhere has room.
function M.store_anywhere(c, item, off, near)
  local pos = near or c.entity.position
  return best_chest(role_chests(c, item, pos, nil), item, off, pos, rank_for)
end

-- The chest for what her relief takes out of a full output of `item` at `near` (or what her
-- full inventory sheds, near her): best_chest by relief_rank within RADIUS; a chest of a better
-- rank anywhere before a nearer one of a worse rank (a store far off before a consumer's chest
-- that is not short); else anywhere -- or nil, and why one with room is closed to her.
function M.relief_for(c, item, near)
  local pos = near or c.entity.position
  local close = best_chest(role_chests(c, item, pos, M.RADIUS), item, {}, pos, M.relief_rank)
  local close_rank = close and M.relief_rank(close, item)
  if close_rank and close_rank <= 1 then
    return close
  end
  local far, closed = best_chest(role_chests(c, item, pos, nil), item, {}, pos, M.relief_rank)
  if far and (not close or M.relief_rank(far, item) < close_rank) then
    return far
  end
  return close, closed
end

-- The nearest furnace within RADIUS of `near` (default her) smelting the ore `item` with
-- room in its input (ore_furnace.lua, P16), open to her and not held off in `off` -- nil when
-- none.
function M.ore_furnace(c, item, near, off)
  return OreFurnace.nearest(c, item, near or c.entity.position, M.RADIUS, function(e)
    return BackOff.held(off, pos_key(e.position) .. "|" .. item) ~= nil or not Sources.open_place(e)
  end)
end

return M

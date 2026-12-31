-- Where her surplus can go: the chest search of the surplus put-away (upkeep_surplus.lua).
--
-- Why: the put-away (upkeep_surplus, a clearing's too) and the relief of a full output
-- (upkeep_relief.lua through upkeep_surplus.relief_chest) look for the same
-- targets; the search itself holds no state.
-- What: RADIUS; store_for(c, item, off, near) the best chest of `item` by role within RADIUS
-- (chest_roles.target_rank: its store, else a surplus chest of it at a consumer or a belt's
-- start, else a central one -- none of a material with a site of its own (OWN_SITE) --; the nearest
-- within a rank; with room worth the walk (worth); not held off in `off`, not closed to her
-- -- item_sources.open_place --, never a unit's output chest), or nil and why one with room is
-- closed to her: that surplus waits, no further chest is wanted for it;
-- store_anywhere the same on the whole surface; central_for the nearest central chest of any item,
-- for an inventory at its floor alone (before an emergency chest is set up);
-- relief_for(c, item, near, least) the same for what her relief takes out of a full output, by
-- relief_rank (a chest the builds fetch from first); ore_furnace(c, item, near, off, least) the nearest
-- furnace smelting the ore with room worth the walk in its input, open to her and not held off. Her wood
-- (Zdendys's answer B, P8) goes by wood_rank: the small pole cell's wood chest (a side feed: chest_roles)
-- first, then any surplus chest of fuel -- wood's own, or coal's at a belt's start or at a boiler
-- (wood burns there as coal does) --, then wood's store;
-- put_away_rank(chest, item) a chest's place in that order, nil when nothing may go in now; a central
-- one last, whatever its item: Python empties a chest it removes by it, into the central store too
-- (factorio-ai chest_removal.py; P9).
--
-- chest_for_taken(c, item, count, chest, barred): where what a take-down took out of a chest goes, her
-- walk to `chest` just beginning: that one while it takes the whole of it, else the best other that does.
--
-- /fac_chests -- {count, chests = [{x, y, role, kind, item, at, name, count, slots, stack, room,
--   rank, also}]}: the chest register (chest_roles.rows); `room` counts what still fits, `rank` is
--   put_away_rank of the chest's own item, `also` = {item, rank, room} the same of her wood where the
--   put-away brings it into a coal chest
local u = require("commands.init")
local roles = require("commands.chest_roles")
local OreFurnace = require("commands.ore_furnace")
local UnitChests = require("commands.upkeep_relief_chests")
local BackOff = require("commands.back_off")
local Sources = require("commands.item_sources")
local pos_key = require("commands.map_keys").pos_key

local M = {}

M.RADIUS = 300 -- the stores looked for first within this many tiles of her (then anywhere)
local WOOD = "wood"
local WALK_SHARE = 0.3 -- of a stack (worth)
-- The materials whose surplus chests have a site of their own (P9: at their chain's start, an ore's at
-- its station), so the central store, which is only for materials no production consumes, takes none of
-- hers. The one answer is factorio-ai's central_store_ops.has_surplus_site; its tests hold this list to it.
local OWN_SITE = {
  ["iron-ore"] = true,
  ["copper-ore"] = true,
  ["iron-plate"] = true,
  ["copper-plate"] = true,
  ["steel-plate"] = true,
  ["stone"] = true,
  ["stone-brick"] = true,
  ["iron-gear-wheel"] = true,
  ["copper-cable"] = true,
  ["electronic-circuit"] = true,
  ["automation-science-pack"] = true,
  ["logistic-science-pack"] = true,
  ["military-science-pack"] = true,
  ["chemical-science-pack"] = true,
  ["coal"] = true,
  ["wood"] = true,
}
-- wood's rank by chest_roles.target_rank of a chest of wood: a surplus chest of it (a boiler's
-- or any other) is a fuel chest (1), its store next (2), a central one last (3)
local WOOD_BY_ROLE_RANK = { [0] = 1, [1] = 2, [2] = 1, [3] = 3 }

-- The rank of `chest` for her wood (module header), or nil: no target for it.
function M.wood_rank(chest)
  local r = roles.get(chest)
  if not r then
    return nil
  end
  if r.item == WOOD and r.fed then
    return 0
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

-- Whether `chest` is a central surplus chest.
local function is_central(chest)
  local r = roles.get(chest)
  return r ~= nil and r.role == "surplus" and r.at == "central"
end

-- rank_for of what she puts away herself: none in the central store of a material with a site of its own.
local function own_rank(chest, item)
  if OWN_SITE[item] and is_central(chest) then
    return nil
  end
  return rank_for(chest, item)
end

-- The candidate chests of `item`: those with a role for it (chest_roles.chests_of: the role book,
-- cheap enough for every call); for wood also the coal chests.
local function candidates(c, item)
  local surface, force = c.entity.surface, c.entity.force
  local out = roles.chests_of(surface, force, item)
  if item ~= WOOD then
    return out
  end
  for _, e in ipairs(roles.chests_of(surface, force, "coal")) do
    out[#out + 1] = e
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
-- surplus chest of a material without a site of its own, where the builds fetch from -- first, beside
-- a consumer's or a belt's surplus chest that is short (under one stack: its consumer draws on it); any
-- other consumer's or
-- belt's surplus chest only when none of those has room (what is parked there is given out to
-- that consumer alone); the plant's side fuel chest before all (chest_roles.target_rank 0);
-- wood by its own order.
function M.relief_rank(chest, item)
  if item == WOOD then
    return own_rank(chest, item)
  end
  local rank = own_rank(chest, item)
  if rank == nil or rank == 0 then
    return rank
  end
  if roles.store(chest, item) then
    return 1
  end
  return chest.get_item_count(item) < prototypes.item[item].stack_size and 1 or 2
end

-- The room that makes a chest worth her walk with `item`: WALK_SHARE of a stack, or all she holds of it where
-- that is less -- a full chest a burner takes piece by piece from has room for one or two at every look.
local function worth(c, item)
  local held = c.entity.get_main_inventory().get_item_count(item)
  return math.max(1, math.min(held, math.floor(WALK_SHARE * prototypes.item[item].stack_size)))
end

-- Whether `chest` has room for `least` of `item` and is not held off (`off`).
local function takes(chest, item, off, least)
  local inv = chest.get_inventory(defines.inventory.chest)
  return inv
    and inv.get_insertable_count(item) >= least
    and not BackOff.held(off, pos_key(chest.position) .. "|" .. item)
end

-- Whether nothing of hers goes into `chest` whatever its rank: a unit's output chest
-- (upkeep_relief_chests.is_buffer: that only moves its production's stop, and her relief empties it
-- again) or a place closed to her -- then why, as words (P4: she waits).
local function left_out(chest)
  if UnitChests.is_buffer(chest) then
    return true
  end
  local open, why = Sources.open_place(chest)
  return not open, why
end

function M.put_away_rank(chest, item)
  local rank = rank_for(chest, item)
  if rank == nil or left_out(chest) then
    return nil
  end
  return rank
end

-- The best of `chests` for `item`: a chest of it ranked by `rank_of(chest, item)` (nil: no
-- target) with room for `least`, not held off (`off`) and not left_out; the best rank, the nearest to
-- `pos` within it -- or nil, and why one that would have been is closed to her (nil: none is).
local function best_chest(chests, item, off, pos, rank_of, least)
  -- (by role, docs/stores_and_buffers.md stage 2: the item's store, else a surplus chest
  -- of it at a consumer or a belt's start, else a central one -- a chest without a role is
  -- none of Zdendys's two kinds: no target)
  local best, best_d, best_rank, closed = nil, math.huge, math.huge, nil
  for _, e in pairs(chests) do
    if takes(e, item, off, least) then
      local rank = rank_of(e, item)
      local d = rank and u.distance(pos, e.position)
      -- (left_out last, only for a chest that would win: it searches the area)
      local better = rank and (rank < best_rank or (rank == best_rank and d < best_d))
      if better then
        local out, why = left_out(e)
        if not out then
          best, best_d, best_rank = e, d, rank
        end
        closed = closed or why
      end
    end
  end
  return best, not best and closed or nil
end

-- The chest for her surplus of `item` within RADIUS (best_chest by own_rank) -- or nil. `near`:
-- the point the radius and the distances are taken from, default her.
function M.store_for(c, item, off, near)
  local pos = near or c.entity.position
  return best_chest(role_chests(c, item, pos, M.RADIUS), item, off, pos, own_rank, worth(c, item))
end

-- The same on the whole surface: whether a chest has room does not depend on where she
-- stands (factorio-ai docs/game_principles.md P8, P9) -- Python is asked for a further
-- chest only when none anywhere has room.
function M.store_anywhere(c, item, off, near)
  local pos = near or c.entity.position
  return best_chest(role_chests(c, item, pos, nil), item, off, pos, own_rank, worth(c, item))
end

-- The nearest central chest of `item` with room, whatever the item: at her inventory's floor what stands
-- is filled before the mod sets up a further chest (upkeep_emergency.lua); the layout audit moves it on.
function M.central_for(c, item, off)
  local pos = c.entity.position
  return best_chest(role_chests(c, item, pos, nil), item, off, pos, function(chest)
    return is_central(chest) and 1 or nil
  end, 1)
end

-- Whether the chest `chest` is among the `barred` ones (chest_for_taken).
local function is_barred(chest, barred)
  local r = roles.get(chest)
  return barred[pos_key(chest.position)] or (r and (barred[r.role] or barred[r.at])) or false
end

-- How many of `count` of `item` go into `chest` now (nil: 0).
local function part_in(chest, item, count)
  local inv = chest and chest.get_inventory(defines.inventory.chest)
  return inv and math.min(inv.get_insertable_count(item), count) or 0
end

-- The chest for `count` of the `item` she carries out of a chest that is emptied, meant for `chest` (nil:
-- gone): `chest` itself while it takes all of them she holds, else the best other one that does by
-- put_away_rank's order -- the central store too (P9) --; where none does, the one that takes the most
-- (another than `chest` only with room worth the walk); nil when none takes any. None of the `barred`
-- ({<pos_key, a role or a surplus chest's `at`> = true}): the places the items came from, and what their
-- removal may not fill.
-- Why: the chest was chosen when the task was asked for; its belt or its limit may have filled it since.
function M.chest_for_taken(c, item, count, chest, barred)
  local wanted = math.min(count, c.entity.get_main_inventory().get_item_count(item))
  local here = part_in(chest, item, wanted)
  if wanted <= 0 or here >= wanted then
    return chest
  end
  local pos = c.entity.position
  local chests = role_chests(c, item, pos, nil)
  local function rank_of(other, of_item)
    return not is_barred(other, barred) and rank_for(other, of_item) or nil
  end
  local whole = best_chest(chests, item, nil, pos, rank_of, wanted)
  if whole then
    return whole
  end
  local least = math.min(wanted, worth(c, item))
  local best = here > 0 and chest or nil
  local more = best_chest(chests, item, nil, pos, rank_of, math.max(here + 1, least))
  while more do
    best = more
    more = best_chest(chests, item, nil, pos, rank_of, part_in(best, item, wanted) + 1)
  end
  return best
end

-- The chest for what her relief takes out of a full output of `item` at `near`: best_chest by
-- relief_rank within RADIUS; a chest of a better rank anywhere before a nearer one of a worse rank (a
-- store far off before a consumer's chest that is not short); else anywhere; with room for
-- `least` -- or nil, and why one with room is closed to her.
function M.relief_for(c, item, near, least)
  local pos = near or c.entity.position
  local close = best_chest(role_chests(c, item, pos, M.RADIUS), item, {}, pos, M.relief_rank, least)
  local close_rank = close and M.relief_rank(close, item)
  if close_rank and close_rank <= 1 then
    return close
  end
  local far, closed = best_chest(role_chests(c, item, pos, nil), item, {}, pos, M.relief_rank, least)
  if far and (not close or M.relief_rank(far, item) < close_rank) then
    return far
  end
  return close, closed
end

-- The nearest furnace within RADIUS of `near` (default her) smelting the ore `item` with room for
-- `least` (default: what is worth her walk) in its input (ore_furnace.lua, P16), open to her and not
-- held off in `off` -- nil when none.
function M.ore_furnace(c, item, near, off, least)
  local pos = near or c.entity.position
  return OreFurnace.nearest(c, item, pos, M.RADIUS, least or worth(c, item), function(e)
    return BackOff.held(off, pos_key(e.position) .. "|" .. item) ~= nil or not Sources.open_place(e)
  end)
end

commands.add_command("fac_chests", nil, function(_cmd)
  u.safe_command(function()
    local rows = roles.rows(M.put_away_rank, WOOD)
    -- (count too: an empty list encodes as {})
    u.json_response({ count = #rows, chests = rows })
  end)
end)

return M

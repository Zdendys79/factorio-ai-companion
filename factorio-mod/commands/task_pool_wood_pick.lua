-- The tree a wood need of an ensure_item step chops (commands/task_pool_ensure_item.lua ensure_wood).
--   nearest_tree(c, t) -- the nearest seen, untried tree, or nil
--   tree_wood(tree)    -- the wood one tree of its kind gives (its prototype's products), at least 1
local u = require("commands.init")
local seen_map = require("commands.seen_map")

local M = {}

-- The nearest seen tree she has not tried yet (t.ctx.wood_tried), by radii widening only while
-- none nearer has one: the walk stays short where trees are near.
-- @return LuaEntity|nil
function M.nearest_tree(c, t)
  local WOOD_SEARCH_RADII = { 20, 50, 100, 200 }
  local best, best_d = nil, math.huge
  for _, radius in ipairs(WOOD_SEARCH_RADII) do
    local trees = c.entity.surface.find_entities_filtered {
      type = "tree",
      position = c.entity.position,
      radius = radius,
    }
    for _, tr in ipairs(trees) do
      local key = math.floor(tr.position.x) .. "," .. math.floor(tr.position.y)
      -- (only what was seen: game rule 82, commands/seen_map.lua)
      if
        tr.valid
        and not t.ctx.wood_tried[key]
        and seen_map.is_seen(c.entity.surface.index, tr.position.x, tr.position.y)
      then
        local d = u.distance(c.entity.position, tr.position)
        if d < best_d then
          best, best_d = tr, d
        end
      end
    end
    if best then
      break
    end
  end
  return best
end

-- The wood one tree of `tree`'s kind gives (its prototype's mineable products; an amount
-- range by its mean), at least 1.
function M.tree_wood(tree)
  local wood = 0
  for _, product in ipairs(tree.prototype.mineable_properties.products or {}) do
    if product.name == "wood" then
      wood = wood + (product.amount or (product.amount_min + product.amount_max) / 2)
    end
  end
  return math.max(1, wood)
end

return M

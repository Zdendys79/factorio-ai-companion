-- The tree a wood need of an ensure_item step chops (commands/task_pool_ensure_item.lua ensure_wood).
--   nearest_tree(c, t) -- the nearest seen, untried tree out of every danger, or nil and why
--   tree_within(surface, pos, radius) -- whether such a tree stands within `radius` of `pos`
--   tree_wood(tree)    -- the wood one tree of its kind gives (its prototype's products), at least 1
local hold_refusal = require("commands.task_pool_hold_refusal")
local nearest = require("commands.nearest")

local M = {}

local NO_TREE = "no reachable tree found for wood"

-- Why: a tree in a seen nest's or a camp's danger is no wood in her reach (P4: no step walks her
-- into a danger). What: the danger of a tree within `reach` of `from` on `surface`, as words, or nil.
local function danger_reader(surface, from, reach)
  local danger = hold_refusal.reader(surface.index, {
    x1 = from.x - reach, y1 = from.y - reach, x2 = from.x + reach, y2 = from.y + reach,
  })
  return function(tree)
    return danger.point(tree.position)
  end
end

-- The nearest seen tree out of every danger she has not tried yet (t.ctx.wood_tried); or nil and
-- why no tree is left.
-- @return LuaEntity|nil tree, string|nil why
function M.nearest_tree(c, t)
  local surface, from = c.entity.surface, c.entity.position
  local danger_of = danger_reader(surface, from, nearest.MAX_HALF)
  local met
  local tree = nearest.nearest_entity(surface, from, { type = "tree" }, function(e)
    if t.ctx.wood_tried[math.floor(e.position.x) .. "," .. math.floor(e.position.y)] then
      return false
    end
    local why = danger_of(e)
    met = met or why
    return why == nil
  end)
  if tree then
    return tree
  end
  return nil, NO_TREE .. (met and (": the trees left lie in " .. met) or "")
end

-- Why: wood counts as to be had near a place only where nearest_tree takes a tree. What: whether a
-- seen tree out of every danger stands within `radius` of `pos`.
function M.tree_within(surface, pos, radius)
  local danger_of = danger_reader(surface, pos, radius)
  return nearest.within(surface, pos, { type = "tree" }, radius, function(tree)
    return danger_of(tree) == nil
  end) ~= nil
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

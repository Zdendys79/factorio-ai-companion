-- Landfill under a build (factorio-ai game rule 98 (e)): which tiles the landfill item
-- may fill -- by the item's own placement rule, as a player's cursor would place it
-- (LuaItemPrototype.place_as_tile_result: the tile it makes, the collision layers the
-- ground must not have, the tiles it may go on).
local M = {}

M.ITEM = "landfill"

-- The landfill item's place_as_tile_result, or nil when the game has no such item tile.
function M.result()
  local item = prototypes.item[M.ITEM]
  return item and item.place_as_tile_result or nil
end

-- Whether the `force` may make landfill (its recipe is researched).
function M.open(force)
  local recipe = force.recipes[M.ITEM]
  return recipe ~= nil and recipe.enabled
end

-- Whether the tile `tile` (a LuaTile) is water the landfill may fill: it collides with
-- the water layer, with none of the placement condition's layers (with `invert`: with
-- one of them), and it is one of the tiles the condition lists when it lists any.
function M.fillable(tile, result)
  if not result or not tile.collides_with("water_tile") then
    return false
  end
  local cond = result.condition
  if cond and cond.layers then
    local hit = false
    for layer in pairs(cond.layers) do
      if tile.collides_with(layer) then
        hit = true
        break
      end
    end
    if hit ~= (result.invert == true) then
      return false
    end
  end
  local allowed = result.tile_condition
  if allowed and #allowed > 0 then
    for _, t in pairs(allowed) do
      if t.name == tile.name then
        return true
      end
    end
    return false
  end
  return true
end

return M
